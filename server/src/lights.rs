//! The light of what players see: vanilla's sky and block light, for each branch that somebody views.
//!
//! A client computes the light of a small edit by itself, but takes that of a whole chunk from the
//! server. So the light here is brought up to date after the edits of a tick and before a chunk is
//! sent. A large edit is lit on all cores, a small one only around the blocks that changed.

use std::collections::{HashMap, HashSet};

use rayon::prelude::*;
use simc::data::ChunkPos;
use simc::light::{ChunkLight, LightEngine};
use simc::proto::codec::BitSet;
use simc::sync::{ChunkEncoder, ChunkLightChange, LightChanges, PlayerView};
use simc::world::{ChangeLog, ChunkStore};

use crate::world::{MAIN, World};

pub type Encoder = ChunkEncoder<LightEngine>;

/// From this many changed blocks on for each chunk they may light, lighting the chunks from nothing on
/// all cores is faster than following the changes on one.
const BLOCKS_PER_CHUNK: usize = 128;
/// With fewer changed blocks than this, a thread isn't worth waking.
const LARGE: usize = 4096;
/// The side of the squares of chunks that are lit together, by one thread.
const SQUARE: i32 = 4;

pub struct Lights {
    /// An encoder without the light of any chunk.
    dark: Encoder,
    /// The light of `main`, and of the worktrees that somebody sees.
    branches: HashMap<String, Encoder>,
}

impl Lights {
    pub fn new(dark: Encoder) -> Lights {
        Lights {
            branches: HashMap::from([(MAIN.to_owned(), dark.clone())]),
            dark,
        }
    }

    /// The branches with light that is kept up to date.
    pub fn branches(&self) -> impl Iterator<Item = &String> {
        self.branches.keys()
    }

    /// What encodes the chunks of a branch. It has to be [`main`](MAIN) or one that was
    /// [entered](Self::enter).
    pub fn encoder(&self, branch: &str) -> &Encoder {
        &self.branches[branch]
    }

    /// Brings the light of a branch up to date with the blocks that changed in what it shows, and
    /// returns where it changed. It wants every change.
    pub fn relight(&mut self, world: &World, branch: &str, changes: &ChangeLog) -> LightChanges {
        let Some(engine) = self.branches.get_mut(branch).map(Encoder::light_mut) else {
            return LightChanges::default();
        };
        let Ok(view) = world.view(branch) else {
            return LightChanges::default();
        };
        let blocks: usize = (changes.iter())
            .map(|section| match section.is_whole() {
                true => 4096,
                false => section.block_count(),
            })
            .sum();
        if blocks < LARGE {
            return engine.relight(&view, changes);
        }
        // This takes in the chunks that were lit when they were sent, as they were then.
        let mut relit = engine.relight(&view, &ChangeLog::new());
        let near: Vec<ChunkPos> = (around(changes).into_iter())
            .filter(|chunk| engine.chunk(*chunk).is_some())
            .collect();
        let changed = if blocks < near.len() * BLOCKS_PER_CHUNK {
            engine.relight(&view, changes)
        } else {
            for (chunk, light) in light(engine, world, branch, near) {
                engine.insert(chunk, light);
            }
            engine.relight(&view, &ChangeLog::new())
        };
        relit.chunks.extend(changed.chunks);
        relit
    }

    /// Prepares the light of a branch for a player who saw another one, and holds `chunks`, which its
    /// client has. `differs` is where the two branches show other blocks. Returns the light to send
    /// for it.
    pub fn enter(
        &mut self,
        world: &World,
        (from, to): (&str, &str),
        differs: &ChangeLog,
        chunks: impl Iterator<Item = ChunkPos>,
    ) -> LightChanges {
        let near = around(differs);
        let held = self.branches.get(to).map(ChunkEncoder::light);
        let missing: Vec<ChunkPos> = chunks
            .filter(|chunk| held.is_none_or(|held| held.chunk(*chunk).is_none()))
            .collect();
        // Where the blocks are the same, so is the light.
        let from = self.branches.get(from).map(ChunkEncoder::light);
        let same = |chunk: &ChunkPos| {
            let light = from.filter(|_| !near.contains(chunk))?.chunk(*chunk)?;
            Some((*chunk, light.clone()))
        };
        let (known, other): (Vec<_>, Vec<_>) =
            (missing.into_iter()).partition(|chunk| same(chunk).is_some());
        let known: Vec<_> = known.iter().filter_map(same).collect();

        let encoder = (self.branches.entry(to.to_owned())).or_insert_with(|| self.dark.clone());
        let engine = encoder.light_mut();
        let lit = light(engine, world, to, other);
        for (chunk, light) in known.into_iter().chain(lit) {
            engine.insert(chunk, light);
        }
        let mut every = BitSet::new();
        for section in 0..world.main.height().section_count() + 2 {
            every.set(section, true);
        }
        let chunks = near.into_iter().map(|chunk| ChunkLightChange {
            chunk,
            sky: every.clone(),
            block: every.clone(),
        });
        LightChanges {
            chunks: chunks.collect(),
        }
    }

    /// Forgets the light of a worktree that is gone.
    pub fn forget(&mut self, branch: &str) {
        self.branches.remove(branch);
    }

    /// Lets go of the branches that nobody sees.
    pub fn retain(&mut self, is_seen: impl Fn(&str) -> bool) {
        (self.branches).retain(|branch, _| branch == MAIN || is_seen(branch));
    }

    /// Lets go of the chunks of a branch that no view has.
    pub fn unload_outside<'a>(
        &mut self,
        branch: &str,
        views: impl IntoIterator<Item = &'a PlayerView>,
    ) {
        if let Some(encoder) = self.branches.get_mut(branch) {
            encoder.light_mut().unload_outside(views);
        }
    }
}

/// The chunks whose light the changes can reach.
fn around(changes: &ChangeLog) -> HashSet<ChunkPos> {
    let changed: HashSet<ChunkPos> = changes
        .iter()
        .map(|section| section.pos().chunk())
        .collect();
    let near = |chunk: &ChunkPos| {
        let (x, z) = (chunk.x, chunk.z);
        (-1..=1).flat_map(move |dx| (-1..=1).map(move |dz| ChunkPos::new(x + dx, z + dz)))
    };
    changed.iter().flat_map(near).collect()
}

/// The light of chunks of a branch, from nothing, on all cores.
fn light(
    engine: &LightEngine,
    world: &World,
    branch: &str,
    chunks: Vec<ChunkPos>,
) -> Vec<(ChunkPos, ChunkLight)> {
    let mut squares: HashMap<(i32, i32), Vec<ChunkPos>> = HashMap::new();
    for chunk in chunks {
        let square = (chunk.x.div_euclid(SQUARE), chunk.z.div_euclid(SQUARE));
        squares.entry(square).or_default().push(chunk);
    }
    let squares: Vec<Vec<ChunkPos>> = squares.into_values().collect();
    (squares.into_par_iter())
        .flat_map_iter(|square| {
            let view = world.view(branch).ok();
            view.map_or_else(Vec::new, |view| engine.light_chunks(&view, square))
        })
        .collect()
}
