//! The building commands of WorldEdit's shape. A command makes a patch. It is shown to its player
//! first, over the world, and only `//apply` writes it.

use std::sync::Arc;

use simc::data::{Block as Kind, BlockPos, Direction};
use simc::world::{BlockBounds, ChunkStore, ChunkStoreMut, Patch, SectionReader};

use crate::block::Block;
use crate::world::Main;

/// The most blocks one command writes or copies.
const MOST: u64 = 2_000_000;
/// The most blocks of a paste that is shown wherever its player goes. A larger one stays where it
/// was when the command came.
const FOLLOWS: usize = 50_000;
const KEPT_UNDOS: usize = 50;

#[derive(Clone)]
pub enum Command {
    Corner {
        second: bool,
        at: Option<BlockPos>,
    },
    Set(Block),
    Replace(Mask, Block),
    Stack {
        count: i32,
        direction: Option<Direction>,
    },
    Copy,
    Paste,
    Undo,
    Redo,
    /// Whether to show edits first from now on.
    TogglePreview,
    Apply,
    Cancel,
}

/// What `//replace` takes out: a state, or every state of a block when no property was named.
#[derive(Clone)]
pub enum Mask {
    State(Block),
    Kind(Kind),
}

impl Mask {
    fn matches(&self, block: &Block) -> bool {
        match self {
            Mask::State(wanted) => block.state == wanted.state,
            Mask::Kind(kind) => block.state.block() == *kind,
        }
    }
}

/// What was copied, around the player who copied it.
struct Clipboard {
    blocks: Patch<Block>,
    count: usize,
}

/// An edit that is shown and not made yet.
#[derive(Clone)]
struct Pending {
    patch: Arc<Patch<Block>>,
    /// Of a paste that goes along with its player: where the player was.
    follows: Option<BlockPos>,
}

pub struct Session {
    corners: [Option<BlockPos>; 2],
    clipboard: Option<Clipboard>,
    undo: Vec<Patch<Block>>,
    redo: Vec<Patch<Block>>,
    previews: bool,
    pending: Option<Pending>,
}

/// What to tell the player.
pub struct Said {
    pub done: bool,
    pub line: String,
    /// Whether the line offers to apply or cancel the edit that is shown.
    pub asks: bool,
}

type Outcome = Result<Said, String>;

fn said(line: impl Into<String>) -> Outcome {
    Ok(Said {
        done: true,
        line: line.into(),
        asks: false,
    })
}

fn blocks(count: usize) -> String {
    crate::error::count(count, "block", "blocks")
}

/// Where a command comes from.
pub struct From {
    pub at: BlockPos,
    pub facing: Direction,
}

impl Default for Session {
    fn default() -> Self {
        Session {
            corners: [None; 2],
            clipboard: None,
            undo: Vec::new(),
            redo: Vec::new(),
            previews: true,
            pending: None,
        }
    }
}

impl Session {
    /// The box between the two corners.
    pub fn selection(&self) -> Option<BlockBounds> {
        let [first, second] = self.corners;
        Some(BlockBounds::new(first?, second?))
    }

    /// The edit that is shown over the world.
    pub fn shown(&self) -> Option<&Arc<Patch<Block>>> {
        self.pending.as_ref().map(|pending| &pending.patch)
    }

    /// Moves a paste that is shown along with its player.
    pub fn follow(&mut self, at: BlockPos) {
        if let Some(pending) = &mut self.pending
            && let Some(before) = pending.follows
            && before != at
            && let Some(clipboard) = &self.clipboard
        {
            pending.patch = Arc::new(clipboard.blocks.clone().offset(at.x, at.y, at.z));
            pending.follows = Some(at);
        }
    }

    pub fn cancel(&mut self) {
        self.pending = None;
    }

    pub fn run(&mut self, command: Command, from: &From, world: &mut Main) -> Outcome {
        match command {
            Command::Corner { second, at } => {
                let at = at.unwrap_or(from.at);
                let height = world.height();
                if at.y < height.min_y()
                    || at.y > height.max_y()
                    || world.chunk(at.chunk()).is_none()
                {
                    return Err("That is outside the world".into());
                }
                self.corners[usize::from(second)] = Some(at);
                let size = self.selection().map_or_else(String::new, |bounds| {
                    format!(" ({} blocks)", volume(bounds))
                });
                let which = if second { "Second" } else { "First" };
                said(format!("{which} corner {} {} {}{size}", at.x, at.y, at.z))
            }
            Command::Set(block) => {
                let bounds = self.selected()?;
                let mut patch = Patch::new();
                for position in bounds.positions() {
                    patch.set(position, block.clone());
                }
                self.edit(patch, world)
            }
            Command::Replace(mask, block) => {
                let bounds = self.selected()?;
                let mut patch = Patch::new();
                let mut reader = SectionReader::new(&*world);
                for position in bounds.positions() {
                    if reader
                        .peek(position)
                        .is_some_and(|found| mask.matches(found))
                    {
                        patch.set(position, block.clone());
                    }
                }
                self.edit(patch, world)
            }
            Command::Stack { count, direction } => {
                let bounds = self.selected()?;
                if volume(bounds).saturating_mul(u64::from(count.unsigned_abs())) > MOST {
                    return Err(format!("At most {MOST} blocks at once"));
                }
                let direction = direction.unwrap_or(from.facing);
                let (low, high) = (bounds.min(), bounds.max());
                let [dx, dy, dz] = step(direction);
                let (x, y, z) = (
                    dx * (high.x - low.x + 1),
                    dy * (high.y - low.y + 1),
                    dz * (high.z - low.z + 1),
                );
                let one = copy(world, bounds, BlockPos::new(0, 0, 0));
                let mut patch = Patch::new();
                for i in 1..=count {
                    patch = patch.then(one.clone().offset(x * i, y * i, z * i));
                }
                self.edit(patch, world)
            }
            Command::Copy => {
                let bounds = self.selected()?;
                let blocks = copy(world, bounds, from.at);
                let count = volume(bounds) as usize;
                self.clipboard = Some(Clipboard { blocks, count });
                said(format!("Copied {}", self::blocks(count)))
            }
            Command::Paste => {
                let clipboard = self.clipboard.as_ref().ok_or("Copy something first")?;
                let count = clipboard.count;
                let patch = clipboard
                    .blocks
                    .clone()
                    .offset(from.at.x, from.at.y, from.at.z);
                let follows = count <= FOLLOWS;
                if !self.previews {
                    return self.edit(patch, world);
                }
                self.pending = Some(Pending {
                    patch: Arc::new(patch),
                    follows: follows.then_some(from.at),
                });
                let moves = if follows { "; it moves with you" } else { "" };
                Ok(Said {
                    done: false,
                    line: format!("Showing {}{moves}", self::blocks(count)),
                    asks: true,
                })
            }
            Command::Undo => {
                let patch = self.undo.pop().ok_or("Nothing to undo")?;
                let applied = world.apply_with_undo(patch);
                let count = applied.undo.blocks().count();
                self.redo.push(applied.undo);
                said(format!("Undid {}", blocks(count)))
            }
            Command::Redo => {
                let patch = self.redo.pop().ok_or("Nothing to redo")?;
                let applied = world.apply_with_undo(patch);
                let count = applied.undo.blocks().count();
                self.undo.push(applied.undo);
                said(format!("Redid {}", blocks(count)))
            }
            Command::TogglePreview => {
                self.previews = !self.previews;
                said(if self.previews {
                    "Edits are shown first"
                } else {
                    "Edits are made at once"
                })
            }
            Command::Apply => {
                let pending = self.pending.take().ok_or("No edit is shown")?;
                self.write(Arc::unwrap_or_clone(pending.patch), world)
            }
            Command::Cancel => {
                self.pending.take().ok_or("No edit is shown")?;
                said("Canceled")
            }
        }
    }

    fn selected(&self) -> Result<BlockBounds, String> {
        let bounds = self
            .selection()
            .ok_or("Set two corners first: //pos1 and //pos2")?;
        if volume(bounds) > MOST {
            return Err(format!("At most {MOST} blocks at once"));
        }
        Ok(bounds)
    }

    /// Shows an edit, or makes it.
    fn edit(&mut self, patch: Patch<Block>, world: &mut Main) -> Outcome {
        let count = patch.changes(&*world).count();
        if count == 0 {
            return Err("Nothing would change".into());
        }
        if !self.previews {
            return self.write(patch, world);
        }
        self.pending = Some(Pending {
            patch: Arc::new(patch),
            follows: None,
        });
        Ok(Said {
            done: false,
            line: format!("Showing {}", blocks(count)),
            asks: true,
        })
    }

    fn write(&mut self, patch: Patch<Block>, world: &mut Main) -> Outcome {
        let applied = world.apply_with_undo(patch);
        let count = applied.undo.blocks().count();
        self.undo.push(applied.undo);
        self.redo.clear();
        if self.undo.len() > KEPT_UNDOS {
            self.undo.remove(0);
        }
        let outside = if applied.rejected.is_empty() {
            ""
        } else {
            "; the rest is outside the world"
        };
        said(format!("Changed {}{outside}", blocks(count)))
    }
}

/// The blocks of a box, moved so that `origin` is at 0, 0, 0.
fn copy(world: &Main, bounds: BlockBounds, origin: BlockPos) -> Patch<Block> {
    let mut patch = Patch::new();
    let mut reader = SectionReader::new(world);
    for position in bounds.positions() {
        if let Some(block) = reader.peek(position) {
            patch.set(position, block.clone());
        }
    }
    patch.offset(-origin.x, -origin.y, -origin.z)
}

fn volume(bounds: BlockBounds) -> u64 {
    bounds.size().into_iter().fold(1, u64::saturating_mul)
}

fn step(direction: Direction) -> [i32; 3] {
    match direction {
        Direction::Down => [0, -1, 0],
        Direction::Up => [0, 1, 0],
        Direction::North => [0, 0, -1],
        Direction::South => [0, 0, 1],
        Direction::West => [-1, 0, 0],
        Direction::East => [1, 0, 0],
    }
}
