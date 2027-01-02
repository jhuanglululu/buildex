//! Keep unsupported blocks placed by editing tools when a neighbor changes.

use simc::blocks::{BlockBehavior, Env};
use simc::data::BlockPos;
use simc::rand_core::OsRng;
use simc::world::Layer;

use crate::block::Block;

/// Whether a block has no support where it is, so that vanilla would break it with the next change
/// beside it.
pub fn is_loose(rules: &BlockBehavior, blocks: &impl Layer<Block = Block>, pos: BlockPos) -> bool {
    let Some(state) = blocks.peek(pos).map(|block| block.state) else {
        return false;
    };
    let (mut random, mut ticks) = (OsRng, Vec::new());
    rules.breaks(blocks, state, pos, &mut Env::new(&mut random, &mut ticks))
}
