//! The preview of a paste: the clipboard as display entities that go along with the player, who
//! alone sees them. They ride one another, so a step of the player moves all of them with one packet
//! for each [`GROUP`].

use std::collections::HashMap;
use std::sync::Arc;

use simc::data::{Block as Kind, BlockPos, BlockState, Direction, Vec3};
use simc::entity::{Display, EntityIds, Pass, Transform};
use simc::world::{Patch, SectionReader};
use uuid::Uuid;

use crate::block::Block;
use crate::drawing::FULL_BRIGHT;
use crate::edit::Clipboard;

/// The most blocks that are drawn. Every one is an entity, which the client draws alone.
const MOST: usize = 8_000;
/// How many displays come together. A client takes 4096 packets at once, and each is two.
const GROUP: usize = 1_900;
/// How much smaller than a block it is drawn, on each side, so that it doesn't flicker with a block
/// in the same place.
const GAP: f32 = 0.004;

/// What one player is shown.
struct Ghost {
    clipboard: Arc<Clipboard>,
    at: BlockPos,
    /// The first of each group carries the others.
    groups: Vec<Vec<Display>>,
    /// The box of a clipboard with more blocks to draw than [`MOST`], around 0, 0, 0.
    bounds: Option<[i32; 6]>,
}

#[derive(Default)]
pub struct Ghosts(HashMap<Uuid, Ghost>);

impl Ghosts {
    /// Brings what a player is shown to a clipboard, or to none, at a block.
    pub fn show(
        &mut self,
        player: Uuid,
        clipboard: Option<&Arc<Clipboard>>,
        at: BlockPos,
        ids: &EntityIds,
    ) {
        let Some(clipboard) = clipboard else {
            self.0.remove(&player);
            return;
        };
        match self.0.get_mut(&player) {
            Some(ghost) if Arc::ptr_eq(&ghost.clipboard, clipboard) => ghost.go(at),
            _ => {
                let ghost = Ghost::new(clipboard.clone(), at, ids);
                self.0.insert(player, ghost);
            }
        }
    }

    /// Forgets the players that `stays` says no of.
    pub fn retain(&mut self, stays: impl Fn(&Uuid) -> bool) {
        self.0.retain(|player, _| stays(player));
    }

    /// The box to draw for a player whose clipboard is too large to show.
    pub fn bounds(&self, player: &Uuid) -> Option<[i32; 6]> {
        let ghost = self.0.get(player)?;
        let [x1, y1, z1, x2, y2, z2] = ghost.bounds?;
        let BlockPos { x, y, z } = ghost.at;
        Some([x1 + x, y1 + y, z1 + z, x2 + x, y2 + y, z2 + z])
    }

    /// Feeds the entities to a pass of every tick.
    pub fn feed(&mut self, pass: &mut Pass<'_, '_, Uuid>) {
        for (player, ghost) in &mut self.0 {
            for group in &mut ghost.groups {
                if let Some((carrier, others)) = group.split_first_mut() {
                    pass.group(carrier, others, |viewer, _| viewer == player);
                }
            }
        }
    }
}

impl Ghost {
    fn new(clipboard: Arc<Clipboard>, at: BlockPos, ids: &EntityIds) -> Ghost {
        let seen = visible(&clipboard.blocks);
        let (mut groups, mut bounds) = (Vec::new(), None);
        if seen.len() > MOST {
            bounds = crate::world::bounds(seen.iter().map(|(pos, _)| *pos));
        } else {
            for blocks in seen.chunks(GROUP) {
                let mut group: Vec<Display> = (blocks.iter())
                    .map(|&(offset, state)| display(offset, state, at, ids))
                    .collect();
                if let Some((carrier, others)) = group.split_first_mut() {
                    let riders = others.iter_mut().map(|other| {
                        other.body_mut().set_riding(true);
                        other.body().id()
                    });
                    let riders = riders.collect();
                    carrier.body_mut().set_passengers(riders);
                }
                groups.push(group);
            }
        }
        Ghost {
            clipboard,
            at,
            groups,
            bounds,
        }
    }

    fn go(&mut self, at: BlockPos) {
        if self.at == at {
            return;
        }
        self.at = at;
        for display in self.groups.iter_mut().flatten() {
            display.move_to(corner(at), 0);
        }
    }
}

fn corner(at: BlockPos) -> Vec3 {
    Vec3::new(f64::from(at.x), f64::from(at.y), f64::from(at.z))
}

fn display(offset: BlockPos, state: BlockState, at: BlockPos, ids: &EntityIds) -> Display {
    let mut display = Display::block(ids.next(), corner(at), state);
    let transform = Transform {
        translation: [offset.x, offset.y, offset.z].map(|side| side as f32 + GAP),
        scale: [1.0 - 2.0 * GAP; 3],
        ..Transform::IDENTITY
    };
    display.set_transform(transform, 0);
    // Otherwise all have the light of the block that the player stands in.
    display.set_brightness(Some(FULL_BRIGHT));
    display
}

/// The blocks that can be seen from outside: those that a display draws and that have a side which
/// no solid block covers.
fn visible(blocks: &Patch<Block>) -> Vec<(BlockPos, BlockState)> {
    let mut reader = SectionReader::new(blocks);
    let mut is_covered = |pos: BlockPos| {
        let sides = [
            Direction::Down,
            Direction::Up,
            Direction::North,
            Direction::South,
            Direction::West,
            Direction::East,
        ];
        sides.into_iter().all(|side| {
            let beside = reader.peek(pos.relative(side));
            beside.is_some_and(|block| block.state.is_solid_render())
        })
    };
    let drawn = blocks.blocks().filter(|(_, block)| {
        let nothing = [
            Kind::WATER,
            Kind::LAVA,
            Kind::BARRIER,
            Kind::LIGHT,
            Kind::STRUCTURE_VOID,
        ];
        !block.state.is_air() && !nothing.contains(&block.state.block())
    });
    drawn
        .filter(|(pos, _)| !is_covered(*pos))
        .map(|(pos, block)| (pos, block.state))
        .collect()
}
