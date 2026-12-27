//! The building commands of WorldEdit's shape. Each is made at once, and taken back with `//undo`.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::{Duration, Instant};

use simc::data::{BlockPos, Direction, SectionPos};
use simc::world::{BlockBounds, Patch, PatchCell, PatchSection, Section, SectionReader};
use uuid::Uuid;

use crate::axiom::Drawn;
use crate::block::Block;
use crate::error::Error;
use crate::turn::Turn;
use crate::undo::{Edits, Repeats};
use crate::world::{Way, World};

/// The most blocks one command writes or copies.
const MOST: u64 = 2_000_000;
/// A client that holds a mouse button clicks again after 4 or 5 ticks.
const HELD: Duration = Duration::from_millis(400);

#[derive(Clone)]
pub enum Command {
    Corner {
        second: bool,
        at: Option<BlockPos>,
    },
    /// Whether the axe extends the selection from now on, or sets its two corners.
    Select {
        extends: bool,
    },
    Deselect,
    Set(Block),
    Replace(Mask, Block),
    Stack {
        count: i32,
        direction: Option<Direction>,
    },
    /// Moves the selected blocks, and leaves air. The selection stays.
    Move {
        count: i32,
        direction: Option<Direction>,
    },
    Copy,
    Cut,
    Paste {
        skips_air: bool,
    },
    /// Quarters clockwise.
    Rotate(i32),
    Flip(Option<Direction>),
    Undo(i32),
    /// Writes the edit with Axiom that was held back.
    ApplyHeld,
    Redo(i32),
    /// Whether the clipboard is shown where a paste would put it.
    TogglePreview,
    /// Whether what the player places and breaks leaves the blocks beside it as they are.
    ToggleFreeze,
    /// Whether the player places blocks where they have no support.
    ToggleForce,
}

impl Command {
    /// What it is called where it is written down.
    pub fn name(&self) -> &'static str {
        match self {
            Command::Corner { .. } | Command::Select { .. } | Command::Deselect => "//sel",
            Command::Set(_) => "//set",
            Command::Replace(..) => "//replace",
            Command::Stack { .. } => "//stack",
            Command::Move { .. } => "//move",
            Command::Copy => "//copy",
            Command::Cut => "//cut",
            Command::Paste { .. } => "//paste",
            Command::Rotate(_) => "//rotate",
            Command::Flip(_) => "//flip",
            Command::Undo(_) => "//undo",
            Command::ApplyHeld => "/axiom apply",
            Command::Redo(_) => "//redo",
            Command::TogglePreview => "//preview",
            Command::ToggleFreeze => "//freeze",
            Command::ToggleForce => "//force",
        }
    }
}

/// What `//replace` takes out: a state, or every state of a block when no property was named.
#[derive(Clone)]
pub enum Mask {
    State(Block),
    Kind(Block),
}

impl Mask {
    fn matches(&self, block: &Block) -> bool {
        match self {
            Mask::State(wanted) => (block.state, block.custom) == (wanted.state, wanted.custom),
            Mask::Kind(wanted) => block.is_same_kind(wanted),
        }
    }
}

/// What was copied, around the player who copied it.
pub struct Clipboard {
    pub blocks: Patch<Block>,
    count: usize,
}

impl Clipboard {
    fn new(blocks: Patch<Block>) -> Clipboard {
        let count = blocks.blocks().count();
        Clipboard { blocks, count }
    }
}

/// The blocks a player chose.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Selection {
    /// Whether another block makes the box larger, instead of being a corner.
    pub extends: bool,
    pub corners: [Option<BlockPos>; 2],
}

impl Selection {
    pub fn bounds(&self) -> Option<BlockBounds> {
        let [first, second] = self.corners;
        Some(BlockBounds::new(first?, second?))
    }

    fn choose(&mut self, second: bool, at: BlockPos) {
        if !self.extends {
            self.corners[usize::from(second)] = Some(at);
            return;
        }
        self.corners = match self.bounds() {
            Some(bounds) if second => {
                let (low, high) = (bounds.min(), bounds.max());
                let low = BlockPos::new(low.x.min(at.x), low.y.min(at.y), low.z.min(at.z));
                let high = BlockPos::new(high.x.max(at.x), high.y.max(at.y), high.z.max(at.z));
                [Some(low), Some(high)]
            }
            _ => [Some(at); 2],
        };
    }
}

/// An edit with Axiom that wasn't written, as it looks like its undo of something else.
struct Held {
    branch: String,
    operation: Uuid,
    patches: Vec<Patch<Block>>,
}

/// What became of a part of an edit with Axiom.
pub enum Drew {
    /// Whether it changed anything.
    Written(bool),
    /// It wasn't written. With its first part, a line that says why.
    Held(Option<String>),
}

/// What the commands of one player remember in one world. It stays while the player is away.
#[derive(Default)]
pub struct Session {
    pub selection: Selection,
    /// When the axe filled a box between two corners and let go of it, or clicked last since then, and
    /// whether that was a click for the second corner.
    filled: Option<(bool, Instant)>,
    clipboard: Option<Arc<Clipboard>>,
    previews: bool,
    pub freezes: bool,
    pub forces: bool,
    edits: HashMap<String, Edits>,
    /// The edits from before a scratch was opened, by its branch.
    before_scratch: HashMap<String, Edits>,
    held: Option<Held>,
}

type Outcome = Result<String, String>;

fn blocks(count: usize) -> String {
    crate::error::count(count, "block", "blocks")
}

/// Where a command comes from.
pub struct From {
    pub at: BlockPos,
    pub facing: Direction,
}

/// The branch a player is on, to read and to change.
pub struct Place<'a> {
    pub world: &'a mut World,
    pub branch: &'a str,
}

impl Session {
    /// Takes over what a player brings along from another world: the clipboard, and what it switched on.
    pub fn bring(&mut self, from: &mut Session) {
        self.clipboard = from.clipboard.take();
        (self.previews, self.freezes, self.forces) = (from.previews, from.freezes, from.forces);
    }

    /// What is shown where a paste would put it.
    pub fn preview(&self) -> Option<&Arc<Clipboard>> {
        self.clipboard.as_ref().filter(|_| self.previews)
    }

    /// Takes a block into the selection. Says nothing if it was in it like this already.
    pub fn choose(&mut self, second: bool, at: BlockPos, world: &World) -> Option<Outcome> {
        let height = simc::world::ChunkStore::height(&world.main);
        let is_inside = (height.min_y()..=height.max_y()).contains(&at.y)
            && crate::flat::chunks().contains(at.chunk());
        if !is_inside {
            return Some(Err("That is outside the world".into()));
        }
        let before = self.selection;
        self.selection.choose(second, at);
        if self.selection == before {
            return None;
        }
        let size = self.selection.bounds().map_or_else(String::new, |bounds| {
            format!(" ({})", blocks(volume(bounds) as usize))
        });
        let which = match (self.selection.extends, second) {
            (false, false) => "First corner",
            (false, true) => "Second corner",
            (true, false) => "Selection from",
            (true, true) => "Selection to",
        };
        Some(Ok(format!("{which} {} {} {}{size}", at.x, at.y, at.z)))
    }

    /// Takes a block into the selection as [`choose`](Self::choose), and fills the box with `block` once
    /// it has both corners, or each time it gets larger. A box between two corners is let go of then.
    pub fn choose_to_fill(
        &mut self,
        second: bool,
        at: BlockPos,
        block: &Block,
        place: Place,
    ) -> Option<Outcome> {
        // The button that made the last corner can be down still. It starts no new box.
        if let Some((side, last)) = &mut self.filled
            && *side == second
            && last.elapsed() < HELD
        {
            *last = Instant::now();
            return None;
        }
        self.filled = None;
        let before = self.selection;
        let had_box = before.bounds().is_some();
        if had_box && !before.extends {
            // That box was not chosen to be filled.
            self.selection.corners = [None; 2];
        }
        let chosen = self.choose(second, at, place.world)?;
        if chosen.is_err() {
            self.selection = before;
            return Some(chosen);
        }
        let fills = if before.extends {
            second && had_box
        } else {
            self.selection.bounds().is_some()
        };
        if !fills {
            return Some(chosen);
        }
        let bounds = match self.selected() {
            Ok(bounds) => bounds,
            Err(problem) => return Some(Err(problem)),
        };
        if !before.extends {
            self.selection.corners = [None; 2];
            self.filled = Some((second, Instant::now()));
        }
        Some(self.write(filled(bounds, block), place))
    }

    pub fn run(&mut self, command: Command, from: &From, place: Place) -> Outcome {
        match command {
            Command::Corner { second, at } => {
                let chosen = self.choose(second, at.unwrap_or(from.at), place.world);
                chosen.unwrap_or_else(|| Ok("That corner is there already".into()))
            }
            Command::Select { extends } => {
                self.selection = Selection {
                    extends,
                    ..Selection::default()
                };
                Ok(if extends {
                    "Axe: left starts, right extends".into()
                } else {
                    "Axe: left is pos1, right is pos2".into()
                })
            }
            Command::Deselect => {
                self.selection.corners = [None; 2];
                Ok("Nothing is selected".into())
            }
            Command::Set(block) => {
                let bounds = self.selected()?;
                self.write(filled(bounds, &block), place)
            }
            Command::Replace(mask, block) => {
                let bounds = self.selected()?;
                let view = place.world.view(place.branch).map_err(told)?;
                let mut reader = SectionReader::new(&view);
                let mut patch = Patch::new();
                for position in bounds.positions() {
                    let found = reader.peek(position);
                    if found.is_some_and(|found| mask.matches(found)) {
                        patch.set(position, block.clone());
                    }
                }
                self.write(patch, place)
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
                let one = copy(&place, bounds, BlockPos::new(0, 0, 0))?;
                let mut patch = Patch::new();
                for i in 1..=count {
                    patch = patch.then(one.clone().offset(x * i, y * i, z * i));
                }
                self.write(patch, place)
            }
            Command::Move { count, direction } => {
                let bounds = self.selected()?;
                let [dx, dy, dz] = step(direction.unwrap_or(from.facing));
                let blocks = copy(&place, bounds, BlockPos::new(0, 0, 0))?;
                let moved = blocks.offset(dx * count, dy * count, dz * count);
                self.write(filled(bounds, &Block::AIR).then(moved), place)
            }
            Command::Copy => {
                let copied = Clipboard::new(copy(&place, self.selected()?, from.at)?);
                let count = copied.count;
                self.clipboard = Some(Arc::new(copied));
                Ok(format!("Copied {}", blocks(count)))
            }
            Command::Cut => {
                let bounds = self.selected()?;
                let copied = Clipboard::new(copy(&place, bounds, from.at)?);
                let count = copied.count;
                self.write(filled(bounds, &Block::AIR), place)?;
                self.clipboard = Some(Arc::new(copied));
                Ok(format!("Cut {}", blocks(count)))
            }
            Command::Paste { skips_air } => {
                let copied = &self.copied()?.blocks;
                let patch = if skips_air {
                    let mut solid = Patch::new();
                    for (position, block) in copied.blocks() {
                        if !block.is_air() {
                            solid.set(position, block.clone());
                        }
                    }
                    solid
                } else {
                    copied.clone()
                };
                self.write(patch.offset(from.at.x, from.at.y, from.at.z), place)
            }
            Command::Rotate(quarters) => {
                let mut turned = None;
                for _ in 0..quarters.rem_euclid(4) {
                    let blocks = turned.as_ref().unwrap_or(&self.copied()?.blocks);
                    turned = Some(Turn::Quarter.patch(blocks));
                }
                self.turned(turned, "Turned the clipboard")
            }
            Command::Flip(direction) => {
                let turn = Turn::flip(direction.unwrap_or(from.facing));
                let turned = turn.patch(&self.copied()?.blocks);
                self.turned(Some(turned), "Flipped the clipboard")
            }
            Command::Undo(count) => self.travel(count, place, true),
            Command::ApplyHeld => self.write_held(place),
            Command::Redo(count) => self.travel(count, place, false),
            Command::TogglePreview => {
                self.previews = !self.previews;
                Ok(match (self.previews, &self.clipboard) {
                    (false, _) => "Preview is off".into(),
                    (true, None) => "Preview is on; //copy something".into(),
                    (true, Some(_)) => "Preview is on".into(),
                })
            }
            Command::ToggleFreeze => {
                self.freezes = !self.freezes;
                Ok(if self.freezes {
                    "Freeze is on, neighbors stay".into()
                } else {
                    "Freeze is off".into()
                })
            }
            Command::ToggleForce => {
                self.forces = !self.forces;
                Ok(if self.forces {
                    "Force is on, no support needed".into()
                } else {
                    "Force is off".into()
                })
            }
        }
    }

    fn copied(&self) -> Result<&Arc<Clipboard>, String> {
        (self.clipboard.as_ref()).ok_or_else(|| "Copy something first".to_owned())
    }

    fn turned(&mut self, blocks: Option<Patch<Block>>, line: &str) -> Outcome {
        let count = self.copied()?.count;
        if let Some(blocks) = blocks {
            self.clipboard = Some(Arc::new(Clipboard { blocks, count }));
        }
        Ok(line.to_owned())
    }

    fn selected(&self) -> Result<BlockBounds, String> {
        let bounds = self.selection.bounds();
        let bounds = bounds.ok_or("Select a box first, with a wooden axe")?;
        if volume(bounds) > MOST {
            return Err(format!("At most {MOST} blocks at once"));
        }
        Ok(bounds)
    }

    fn write(&mut self, patch: Patch<Block>, Place { world, branch }: Place) -> Outcome {
        let (way, outside) = world.change(branch, patch).map_err(told)?;
        let count = way.shown.blocks().count();
        let outside = if outside {
            "; the rest is outside the world"
        } else {
            ""
        };
        if count == 0 {
            return Err(format!("Nothing changed{outside}"));
        }
        let edits = self.edits.entry(branch.to_owned()).or_default();
        edits.add(way, None);
        Ok(format!("Changed {}{outside}", blocks(count)))
    }

    /// Writes a part of an edit with Axiom, which is undone as a whole. Axiom's own undo of the last edit
    /// is an undo here too.
    pub fn draw(
        &mut self,
        patch: Patch<Block>,
        drawn: &Drawn,
        Place { world, branch }: Place,
    ) -> Result<Drew, String> {
        if let Some(held) = &mut self.held
            && held.operation == drawn.operation
            && held.branch == branch
        {
            held.patches.push(patch);
            return Ok(Drew::Held(None));
        }
        let view = world.view(branch).map_err(told)?;
        let recognized = |(on, edits): (&String, &Edits)| {
            let of = world.view(on).ok()?;
            Some((on.clone(), edits.recognize(drawn, &of)?))
        };
        let here = self.edits.get_key_value(branch).and_then(recognized);
        let found = here.or_else(|| {
            let others = self.edits.iter().filter(|(on, _)| *on != branch);
            // Who undid an edit there may well make it again here.
            let mut undone = (others.filter_map(recognized)).filter(|(_, is)| *is != Repeats::Redo);
            undone.next()
        });
        if let Some((on, repeats @ (Repeats::Undo | Repeats::Redo))) = &found
            && on == branch
        {
            let edits = self.edits.entry(branch.to_owned()).or_default();
            let undoes = *repeats == Repeats::Undo;
            let changed = edits.follow(drawn, world, branch, undoes).map_err(told)?;
            return Ok(Drew::Written(changed));
        }
        let mut reader = SectionReader::new(&view);
        let changes = |patch: &Patch<Block>| {
            let mut blocks = patch.blocks();
            blocks.any(|(at, block)| reader.peek(at).is_some_and(|there| there != block))
        };
        if let Some((on, _)) = found
            && Some(&patch).is_some_and(changes)
        {
            self.held = Some(Held {
                branch: branch.to_owned(),
                operation: drawn.operation,
                patches: vec![patch],
            });
            return Ok(Drew::Held(Some(if on == branch {
                "Axiom's undo is of an edit that //undo took back already. Nothing was written"
                    .to_owned()
            } else {
                format!("Axiom's undo is of an edit in {on}. Nothing was written here")
            })));
        }
        self.held = None;
        let (way, _) = world.change(branch, patch).map_err(told)?;
        let changed = way.shown.blocks().next().is_some();
        if changed {
            let edits = self.edits.entry(branch.to_owned()).or_default();
            edits.add(way, Some(drawn.operation));
        }
        Ok(Drew::Written(changed))
    }

    /// Writes the edit with Axiom that was held back.
    fn write_held(&mut self, place: Place) -> Outcome {
        let held = self.held.take_if(|held| held.branch == place.branch);
        let held = held.ok_or("No edit with Axiom was held back here")?;
        let patches = held.patches.into_iter();
        self.write(patches.fold(Patch::new(), Patch::then), place)
    }

    /// Takes edits back, or makes them again.
    fn travel(&mut self, count: i32, Place { world, branch }: Place, undoes: bool) -> Outcome {
        let history = self.edits.entry(branch.to_owned()).or_default();
        let (mut edits, mut changed) = (0, 0);
        while edits < count
            && let Some(blocks) = history.travel(world, branch, undoes).map_err(told)?
        {
            changed += blocks;
            edits += 1;
        }
        let done = if undoes { "Undid" } else { "Redid" };
        match edits {
            0 if undoes => Err("Nothing to undo".into()),
            0 => Err("Nothing to redo".into()),
            1 => Ok(format!("{done} {}", blocks(changed))),
            _ => Ok(format!("{done} {edits} edits, {}", blocks(changed))),
        }
    }

    /// Remembers what can be undone now, for when the scratch that opens on the branch is closed.
    pub fn open_scratch(&mut self, branch: &str) {
        let edits = self.edits.get(branch).cloned().unwrap_or_default();
        self.before_scratch.insert(branch.to_owned(), edits);
    }

    /// Forgets the edits made since the scratch on the branch was opened: they are taken back. The
    /// player who closed it can undo that, by `way`.
    pub fn close_scratch(&mut self, branch: &str, way: Option<Way>) {
        let mut edits = self.before_scratch.remove(branch).unwrap_or_default();
        if let Some(way) = way {
            edits.add(way, None);
        }
        self.edits.insert(branch.to_owned(), edits);
    }

    /// Keeps the edits made since the scratch on the branch was opened, which can be undone still.
    pub fn apply_scratch(&mut self, branch: &str) {
        self.before_scratch.remove(branch);
    }

    /// Forgets the edits of a worktree that is gone.
    pub fn branch_removed(&mut self, branch: &str) {
        self.edits.remove(branch);
        self.before_scratch.remove(branch);
    }

    /// The patches this holds, but for those that only an open scratch still needs.
    pub fn patches(&self) -> impl Iterator<Item = &Patch<Block>> {
        let patches = self.edits.values().flat_map(Edits::patches);
        let held = self.held.iter().flat_map(|held| &held.patches);
        patches
            .chain(held)
            .chain(self.clipboard.iter().map(|clipboard| &clipboard.blocks))
    }
}

/// An error of the world as a line for a player.
fn told(error: Error) -> String {
    error.message
}

/// The blocks of a box, moved so that `origin` is at 0, 0, 0.
fn copy(place: &Place, bounds: BlockBounds, origin: BlockPos) -> Result<Patch<Block>, String> {
    let view = place.world.view(place.branch).map_err(told)?;
    let mut patch = Patch::new();
    let mut reader = SectionReader::new(&view);
    for position in bounds.positions() {
        if let Some(block) = reader.peek(position) {
            patch.set(position, block.clone());
        }
    }
    Ok(patch.offset(-origin.x, -origin.y, -origin.z))
}

/// A box of one block.
fn filled(bounds: BlockBounds, block: &Block) -> Patch<Block> {
    let (low, high) = (bounds.min(), bounds.max());
    let mut whole = Section::<PatchCell<Block>>::empty();
    whole.fill(PatchCell::Block(block.clone()));
    let along = |low: i32, high: i32| (low >> 4)..=(high >> 4);
    let part = |section: i32, low: i32, high: i32| {
        let from = low.max(section * 16) & 15;
        from as usize..=(high.min(section * 16 + 15) & 15) as usize
    };
    let mut sections = Vec::new();
    for x in along(low.x, high.x) {
        for (y, z) in along(low.y, high.y).flat_map(|y| along(low.z, high.z).map(move |z| (y, z))) {
            let (xs, ys, zs) = (
                part(x, low.x, high.x),
                part(y, low.y, high.y),
                part(z, low.z, high.z),
            );
            let section = if [&xs, &ys, &zs].iter().all(|side| **side == (0..=15)) {
                whole.clone()
            } else {
                let mut section = Section::empty();
                for y in ys {
                    for z in zs.clone() {
                        for x in xs.clone() {
                            section.set(x, y, z, PatchCell::Block(block.clone()));
                        }
                    }
                }
                section
            };
            sections.push((SectionPos::new(x, y, z), PatchSection::Masked(section)));
        }
    }
    Patch::from_sections(sections)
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
