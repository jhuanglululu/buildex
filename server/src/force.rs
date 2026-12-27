//! Placing a block where vanilla wouldn't: a torch on a slab, a lantern in the air.

use simc::blocks::{BlockBehavior, Env, PlaceContext, PlaceRefused, Placed};
use simc::data::props::{BED_PART, DOUBLE_BLOCK_HALF};
use simc::data::{BlockPos, BlockState, Direction, Item};
use simc::physics::is_unobstructed;
use simc::proto::ItemStack;
use simc::rand_core::OsRng;
use simc::world::{Layer, Patch};

use crate::block::Block;
use crate::world::World;

/// What is thought to be where a block has no support: it holds everything, cocoa too.
const SUPPORT: BlockState = BlockState::JUNGLE_LOG;

/// Places the block of a click that vanilla refuses for want of support, in the state it would have if
/// the clicked block held it. `None` if vanilla places it itself, or if there is no room for it.
pub fn place(
    rules: &BlockBehavior,
    world: &World,
    branch: &str,
    context: &PlaceContext,
    env: &mut Env,
) -> Option<Placed> {
    let view = world.view(branch).ok()?;
    let found = rules.placement_candidates(&view, context, env);
    let pos = match &found {
        Ok(found) if !found.must_survive => return None,
        Ok(found) => found.pos,
        // It has no state without support. It would go where a stone goes.
        Err(PlaceRefused::NoState) => {
            let mut stone = context.clone();
            stone.stack = ItemStack::new(Item::STONE, 1);
            rules.placement_candidates(&view, &stone, env).ok()?.pos
        }
        Err(_) => return None,
    };
    let mut supported = |at: &[BlockPos]| {
        let mut supports = Patch::new();
        for &at in at {
            supports.set(at, SUPPORT.into());
        }
        let view = world.view(branch).ok()?.with(&supports);
        let found = rules.placement_candidates(&view, context, env).ok()?;
        (found.pos == pos).then_some(found.states)
    };
    let clicked = context.placement.pos;
    let support = if pos == clicked {
        pos.relative(Direction::Down)
    } else {
        clicked
    };
    let around = pos.neighbors().map(|side| side.pos);
    let held = supported(&[support]).or_else(|| supported(&around));
    let state = match (&found, held) {
        // Only an item with a standing and a wall form has more than one.
        (Ok(_), Some(held)) if held.len() > 1 => held[0],
        (Ok(found), _) => found.states[0],
        (Err(_), Some(held)) => held[0],
        (Err(_), None) => {
            let state = context.stack.item().block()?.default_state();
            // There is no room for the other half.
            if state.get(DOUBLE_BLOCK_HALF).is_some() || state.get(BED_PART).is_some() {
                return None;
            }
            state
        }
    };
    if found.is_ok() && rules.can_survive(&view, state, pos, env) {
        return None;
    }
    let collision = found.map_or(context.collision, |found| found.collision);
    let is_there = view.peek(pos).is_some_and(|block| block.state == state);
    if is_there || !is_unobstructed(&view, state, pos, &collision, context.entities) {
        return None;
    }
    let writes = rules.placement_writes(&view, context, state, pos, env);
    Some(Placed::new(pos, writes, &context.stack))
}

/// Whether a block has no support where it is, so that vanilla would break it with the next change
/// beside it.
pub fn is_loose(rules: &BlockBehavior, blocks: &impl Layer<Block = Block>, pos: BlockPos) -> bool {
    let Some(state) = blocks.peek(pos).map(|block| block.state) else {
        return false;
    };
    let (mut random, mut ticks) = (OsRng, Vec::new());
    rules.breaks(blocks, state, pos, &mut Env::new(&mut random, &mut ticks))
}
