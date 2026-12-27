//! The blocks of `main`: flat ground without an end, and the chunks that something was built in.

use std::borrow::Cow;
use std::collections::HashSet;

use simc::data::{BiomeId, BlockPos, BlockState, ChunkPos, SectionPos};
use simc::world::{
    Applied, Cell, Chunk, ChunkBounds, ChunkStore, ChunkStoreMut, Layer, Patch, Rejected, Section,
    SectionRef, SparseStore, WorldHeight,
};

use crate::block::Block;
use crate::world::apply_on_all_cores;

/// The layers of the ground, from the lowest block of the world up.
const LAYERS: [BlockState; 4] = [
    BlockState::BEDROCK,
    BlockState::DIRT,
    BlockState::DIRT,
    BlockState::GRASS_BLOCK,
];

/// The chunks there can be: those with a block inside the world border of vanilla.
pub fn chunks() -> ChunkBounds {
    ChunkBounds::new(
        ChunkPos::new(-1_874_999, -1_874_999),
        ChunkPos::new(1_874_999, 1_874_999),
    )
}

/// A store that shows the ground in every chunk it doesn't hold, and holds a chunk from the first
/// write that changes it.
#[derive(Clone, Debug)]
pub struct FlatStore {
    held: SparseStore<Block>,
    ground: Chunk<Block>,
}

impl FlatStore {
    pub fn new(height: WorldHeight) -> FlatStore {
        let mut ground = Chunk::new(height, Section::new(Block::AIR, BiomeId::PLAINS));
        let lowest = &mut ground.sections_mut()[0];
        for (y, state) in LAYERS.into_iter().enumerate() {
            for (x, z) in (0..16).flat_map(|x| (0..16).map(move |z| (x, z))) {
                lowest.set(x, y, z, Block::from(state));
            }
        }
        FlatStore {
            held: SparseStore::new(height),
            ground,
        }
    }

    /// The chunks that are held, which are the ones to save.
    pub fn held(&self) -> &SparseStore<Block> {
        &self.held
    }

    /// Holds the chunk at `at` from now on. `None` outside the world.
    pub fn hold(&mut self, at: ChunkPos) -> Option<&mut Chunk<Block>> {
        if !chunks().contains(at) {
            return None;
        }
        if self.held.chunk(at).is_none() {
            self.held.insert(at, self.ground.clone());
        }
        self.held.chunk_mut(at)
    }

    /// The store to write to at a section, or `None` outside the world.
    fn writable(&mut self, at: SectionPos) -> Option<&mut SparseStore<Block>> {
        self.height().section_index(at.y)?;
        self.hold(at.chunk())?;
        Some(&mut self.held)
    }
}

impl ChunkStore for FlatStore {
    fn height(&self) -> WorldHeight {
        self.held.height()
    }
}

impl Layer for FlatStore {
    type Block = Block;

    fn get_section(&self, at: SectionPos) -> Option<SectionRef<'_, Section<Cell<Block>>>> {
        let index = self.height().section_index(at.y)?;
        let chunk = match self.held.chunk(at.chunk()) {
            Some(chunk) => chunk,
            None if chunks().contains(at.chunk()) => &self.ground,
            None => return None,
        };
        chunk.sections().get(index).map(SectionRef::Borrowed)
    }

    fn peek_section(&self, at: SectionPos) -> Option<SectionRef<'_, Section<Cell<Block>>>> {
        self.get_section(at)
    }

    fn peek(&self, pos: BlockPos) -> Option<Cow<'_, Block>> {
        self.get(pos)
    }
}

impl ChunkStoreMut for FlatStore {
    fn set(&mut self, pos: BlockPos, block: Block) -> Option<Cell<Block>> {
        // What is there already needs no chunk of its own.
        if self.get(pos).is_some_and(|before| *before == block) {
            return Some(Cell::Block(block));
        }
        self.writable(pos.section())?.set(pos, block)
    }

    fn set_biome(&mut self, pos: BlockPos, biome: BiomeId) -> Option<Option<BiomeId>> {
        self.writable(pos.section())?.set_biome(pos, biome)
    }

    fn unset(&mut self, pos: BlockPos) -> Option<Cell<Block>> {
        self.writable(pos.section())?.unset(pos)
    }

    fn unset_biome(&mut self, pos: BlockPos) -> Option<Option<BiomeId>> {
        self.writable(pos.section())?.unset_biome(pos)
    }

    fn set_section(
        &mut self,
        at: SectionPos,
        section: Section<Cell<Block>>,
    ) -> Option<Section<Cell<Block>>> {
        self.writable(at)?.set_section(at, section)
    }

    fn apply(&mut self, patch: Patch<Block>) -> Rejected<Block> {
        self.apply_with_undo(patch).rejected
    }

    fn apply_with_undo(&mut self, patch: Patch<Block>) -> Applied<Block> {
        let mut new: Vec<ChunkPos> = patch.chunks().collect();
        new.retain(|chunk| self.held.chunk(*chunk).is_none() && self.hold(*chunk).is_some());
        let applied = apply_on_all_cores(&mut self.held, patch);
        // What is there already needs no chunk of its own.
        let changed: HashSet<ChunkPos> = applied.undo.chunks().collect();
        for chunk in new.into_iter().filter(|chunk| !changed.contains(chunk)) {
            self.held.remove(chunk);
        }
        applied
    }
}
