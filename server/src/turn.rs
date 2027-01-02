//! Blocks turned and mirrored together with a building.

use simc::data::{Block as Kind, BlockPos, BlockState, Direction, Mirror, Turn as Rotation, props};
use simc::world::{BlockBounds, Patch, TurnBlock};

use crate::block::Block;

/// A way to turn a building around a block, or to mirror it there.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Turn {
    Rotate(Rotation),
    Mirror(Mirror),
    /// Down becomes up.
    FlipY,
}

impl Turn {
    /// Quarter turns clockwise, applied in one step even if a custom block lacks an intermediate look.
    pub fn rotate(quarters: i32) -> Turn {
        use Rotation::*;
        Self::Rotate([None, Clockwise, Half, CounterClockwise][quarters.rem_euclid(4) as usize])
    }

    /// The mirror that swaps `direction` with its opposite.
    pub fn flip(direction: Direction) -> Turn {
        match direction {
            Direction::West | Direction::East => Turn::Mirror(Mirror::FrontBack),
            Direction::Down | Direction::Up => Turn::FlipY,
            Direction::North | Direction::South => Turn::Mirror(Mirror::LeftRight),
        }
    }

    /// simc turns about a corner. Offset the result to keep the player's block at (0, 0, 0).
    pub fn patch(self, patch: &Patch<Block>) -> Patch<Block> {
        match self {
            Self::Rotate(turn) => {
                let origin = BlockPos::default().turn(turn);
                patch.clone().turn(turn).offset(-origin.x, 0, -origin.z)
            }
            Self::Mirror(by) => {
                let origin = BlockPos::default().mirror(by);
                patch.clone().mirror(by).offset(-origin.x, 0, -origin.z)
            }
            Self::FlipY => {
                let blocks = patch.clone().map(|block| self.block(block));
                let mut flipped = Patch::new();
                for (pos, block) in blocks.blocks() {
                    flipped.set(BlockPos::new(pos.x, -pos.y, pos.z), block.clone());
                }
                flipped
            }
        }
    }

    /// Apply the same origin correction as for a patch, including empty margins.
    pub fn bounds(self, bounds: BlockBounds) -> BlockBounds {
        match self {
            Self::Rotate(turn) => {
                let origin = BlockPos::default().turn(turn);
                bounds.turn(turn).offset(-origin.x, 0, -origin.z)
            }
            Self::Mirror(by) => {
                let origin = BlockPos::default().mirror(by);
                bounds.mirror(by).offset(-origin.x, 0, -origin.z)
            }
            Self::FlipY => {
                let flip = |p: BlockPos| BlockPos::new(p.x, -p.y, p.z);
                BlockBounds::new(flip(bounds.min()), flip(bounds.max()))
            }
        }
    }

    pub fn block(self, block: Block) -> Block {
        let state = self.state(block.state);
        // Keep hidden custom properties. If no state has the right look, keep the original.
        match block.custom {
            Some(custom) => custom.looking_like(state).unwrap_or(custom).into(),
            None => Block { state, ..block },
        }
    }

    pub fn state(self, state: BlockState) -> BlockState {
        match self {
            Self::Rotate(turn) => rotate(state, turn),
            Self::Mirror(by) => mirror(state, by),
            Self::FlipY => upside_down(state),
        }
    }
}

impl TurnBlock for Block {
    fn turn(self, turn: Rotation) -> Self {
        Turn::Rotate(turn).block(self)
    }

    fn mirror(self, by: Mirror) -> Self {
        Turn::Mirror(by).block(self)
    }
}

/// Vanilla leaves fire and chorus connections to neighbor updates. Pasting runs no updates.
fn sides(state: BlockState, transform: impl Fn(Direction) -> Direction) -> BlockState {
    let mut result = state;
    for from in Direction::HORIZONTAL {
        let value = state.get(from.name()).unwrap();
        result = result.with(transform(from).name(), value).unwrap();
    }
    result
}

fn rotate(state: BlockState, turn: Rotation) -> BlockState {
    match state.block() {
        Kind::FIRE | Kind::CHORUS_PLANT => sides(state, |side| side.turn(turn)),
        _ => state.turn(turn),
    }
}

/// A clipboard mirrors the whole shape, including paired blocks and both kinds of stair corner.
fn mirror(state: BlockState, by: Mirror) -> BlockState {
    if by == Mirror::None {
        return state;
    }
    match state.block() {
        Kind::FIRE | Kind::CHORUS_PLANT => return sides(state, |side| side.mirror(by)),
        Kind::ANVIL | Kind::CHIPPED_ANVIL | Kind::DAMAGED_ANVIL => {
            let facing = state.get(props::HORIZONTAL_FACING).unwrap();
            return state
                .with(props::HORIZONTAL_FACING, facing.mirror(by))
                .unwrap();
        }
        _ => {}
    }
    let result = state.mirror(by);
    for (key, value) in state.properties() {
        let other = match (key, value) {
            ("type" | "side_chain", "left") => "right",
            ("type" | "side_chain", "right") => "left",
            ("shape", "inner_left") => "inner_right",
            ("shape", "inner_right") => "inner_left",
            ("shape", "outer_left") => "outer_right",
            ("shape", "outer_right") => "outer_left",
            _ => continue,
        };
        return result.with(key, other).unwrap();
    }
    result
}

/// simc only mirrors horizontally. Leave a property alone if its opposite doesn't exist.
fn upside_down(state: BlockState) -> BlockState {
    let mut result = state;
    for (key, value) in state.properties() {
        let other = match (key, value) {
            ("half", "upper") => "lower",
            ("half", "lower") => "upper",
            ("type" | "half", "top") => "bottom",
            ("type" | "half", "bottom") => "top",
            ("face" | "attachment", "floor") => "ceiling",
            ("face" | "attachment", "ceiling") => "floor",
            ("vertical_direction" | "facing", "up") => "down",
            ("vertical_direction" | "facing", "down") => "up",
            ("hanging", "true") if state.block().name().ends_with("lantern") => "false",
            ("hanging", "false") if state.block().name().ends_with("lantern") => "true",
            ("orientation", _) => {
                let Some((front, top)) = value.split_once('_') else {
                    continue;
                };
                let front = match front {
                    "up" => "down",
                    "down" => "up",
                    _ => continue,
                };
                result = result
                    .with(key, &format!("{front}_{top}"))
                    .unwrap_or(result);
                continue;
            }
            ("up", _) => state.get("down").unwrap_or(value),
            ("down", _) => state.get("up").unwrap_or(value),
            _ => continue,
        };
        result = result.with(key, other).unwrap_or(result);
    }
    result
}
