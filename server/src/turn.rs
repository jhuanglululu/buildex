//! Blocks turned and mirrored together with a building.

use std::collections::HashMap;

use simc::data::{BlockPos, BlockState, Direction};
use simc::world::Patch;

use crate::block::Block;
use crate::custom::CustomState;

/// A way to turn a building around a block, or to mirror it there.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Turn {
    /// A quarter clockwise, seen from above.
    Quarter,
    /// West becomes east.
    FlipX,
    /// Down becomes up.
    FlipY,
    /// North becomes south.
    FlipZ,
}

impl Turn {
    /// The mirror that swaps `direction` with its opposite.
    pub fn flip(direction: Direction) -> Turn {
        match direction {
            Direction::West | Direction::East => Turn::FlipX,
            Direction::Down | Direction::Up => Turn::FlipY,
            Direction::North | Direction::South => Turn::FlipZ,
        }
    }

    fn position(self, BlockPos { x, y, z }: BlockPos) -> BlockPos {
        match self {
            Turn::Quarter => BlockPos::new(-z, y, x),
            Turn::FlipX => BlockPos::new(-x, y, z),
            Turn::FlipY => BlockPos::new(x, -y, z),
            Turn::FlipZ => BlockPos::new(x, y, -z),
        }
    }

    fn direction(self, direction: Direction) -> Direction {
        let is_level = !matches!(direction, Direction::Down | Direction::Up);
        if self == Turn::Quarter {
            return if is_level {
                direction.clockwise()
            } else {
                direction
            };
        }
        if Turn::flip(direction) == self {
            direction.opposite()
        } else {
            direction
        }
    }

    /// Turns the blocks of a patch around 0, 0, 0.
    pub fn patch(self, patch: &Patch<Block>) -> Patch<Block> {
        let mut turned = Patch::new();
        let mut known: HashMap<(BlockState, Option<CustomState>), Block> = HashMap::new();
        for (pos, block) in patch.blocks() {
            let state = known.entry((block.state, block.custom));
            let state = state.or_insert_with(|| self.block(block));
            let block = Block {
                data: block.data.clone(),
                ..state.clone()
            };
            turned.set(self.position(pos), block);
        }
        turned
    }

    /// The turned state of a block, without data. A custom block becomes the state of its own that looks
    /// like its look turned, and stays as it is without one.
    pub fn block(self, block: &Block) -> Block {
        let look = self.state(block.state);
        match block.custom {
            Some(custom) => custom.looking_like(look).unwrap_or(custom).into(),
            None => look.into(),
        }
    }

    /// The state that looks like `state` turned. What the block has no state for stays as it is: a
    /// hopper can't point up.
    pub fn state(self, state: BlockState) -> BlockState {
        let name = state.block().name();
        let old: Vec<(&str, &str)> = state.properties().collect();
        let mut new = old.clone();
        for (property, value) in &old {
            let (to, value) = self.property(name, property, value);
            if let Some(place) = new.iter().position(|(name, _)| *name == to) {
                let before = std::mem::replace(&mut new[place].1, value);
                // The sides of a block are its own values each. Another property changes alone.
                if to == *property && BlockState::from_name(name, &new).is_none() {
                    new[place].1 = before;
                }
            }
        }
        BlockState::from_name(name, &new).unwrap_or(state)
    }

    /// The property that takes a value over, and the value there.
    fn property<'a>(self, block: &str, property: &'a str, value: &'a str) -> (&'a str, &'a str) {
        let mirrors = matches!(self, Turn::FlipX | Turn::FlipZ);
        let swap = |one, other| match value {
            _ if value == one => other,
            _ if value == other => one,
            _ => value,
        };
        let turned = match property {
            "facing" => self.named(value),
            "axis" if self == Turn::Quarter => swap("x", "z"),
            "rotation" => self.rotation(value),
            "orientation" => return (property, self.orientation(value)),
            "shape" if block.ends_with("rail") => self.rail(value),
            "shape" if mirrors => match value {
                "inner_left" => "inner_right",
                "inner_right" => "inner_left",
                "outer_left" => "outer_right",
                "outer_right" => "outer_left",
                _ => value,
            },
            "hinge" | "side_chain" if mirrors => swap("left", "right"),
            "type" if mirrors => swap("left", "right"),
            "type" | "half" if self == Turn::FlipY => match value {
                "upper" => "lower",
                "lower" => "upper",
                _ => swap("top", "bottom"),
            },
            "face" | "attachment" if self == Turn::FlipY => swap("floor", "ceiling"),
            "vertical_direction" if self == Turn::FlipY => swap("up", "down"),
            "hanging" if self == Turn::FlipY && block.ends_with("lantern") => swap("true", "false"),
            _ => match Direction::from_name(property) {
                // A block without a lower side, such as a wall with a post, keeps its upper one.
                Some(Direction::Up | Direction::Down) if !has_both_ends(block) => value,
                Some(side) => return (self.direction(side).name(), value),
                None => value,
            },
        };
        (property, turned)
    }

    fn named(self, direction: &str) -> &str {
        Direction::from_name(direction).map_or(direction, |way| self.direction(way).name())
    }

    /// The sixteenths of a sign's or a head's turn: 0 is south, 4 west.
    fn rotation(self, value: &str) -> &str {
        const ALL: [&str; 16] = [
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15",
        ];
        let Some(old) = ALL.iter().position(|each| *each == value) else {
            return value;
        };
        ALL[match self {
            Turn::Quarter => old + 4,
            Turn::FlipX => 16 - old,
            Turn::FlipZ => 24 - old,
            Turn::FlipY => old,
        } % 16]
    }

    /// Where the front and the top of a crafter or a jigsaw block point: `down_east`.
    fn orientation(self, value: &str) -> &str {
        const ALL: [&str; 12] = [
            "down_east",
            "down_north",
            "down_south",
            "down_west",
            "up_east",
            "up_north",
            "up_south",
            "up_west",
            "west_up",
            "east_up",
            "north_up",
            "south_up",
        ];
        let turned = value
            .split_once('_')
            .map(|(front, top)| format!("{}_{}", self.named(front), self.named(top)));
        let known = ALL
            .into_iter()
            .find(|each| Some(*each) == turned.as_deref());
        known.unwrap_or(value)
    }

    fn rail(self, value: &str) -> &str {
        const ALL: [&str; 10] = [
            "north_south",
            "east_west",
            "ascending_east",
            "ascending_west",
            "ascending_north",
            "ascending_south",
            "south_east",
            "south_west",
            "north_west",
            "north_east",
        ];
        let Some((one, other)) = value.split_once('_') else {
            return value;
        };
        let (one, other) = (self.named(one), self.named(other));
        let names = [format!("{one}_{other}"), format!("{other}_{one}")];
        let known = ALL
            .into_iter()
            .find(|each| names.iter().any(|name| name == each));
        known.unwrap_or(value)
    }
}

/// Whether a block has a state for its upper and its lower side.
fn has_both_ends(block: &str) -> bool {
    BlockState::from_name(block, &[("up", "true"), ("down", "true")]).is_some()
}
