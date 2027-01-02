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
use crate::selection::{Adjust, corners};
use crate::turn::Turn;
use crate::undo::{AxiomHistory, Change, Edits};
use crate::world::World;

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
    SelectChanged,
    Set(Block),
    Replace(Mask, Block, Option<Vec<String>>),
    Adjust(Adjust, String),
    Encapsulate(Mask),
    Stack {
        count: i32,
        direction: Option<Direction>,
    },
    /// Moves the selected blocks, and leaves air.
    Move {
        select: bool,
        count: i32,
        direction: Option<Direction>,
    },
    Copy(Option<Mask>),
    Cut,
    Paste {
        select: bool,
        mask: Option<Mask>,
    },
    /// Quarters clockwise.
    Rotate(i32),
    Flip(Option<Direction>),
    Undo(i32),
    /// Writes the edit with Axiom that was held back.
    ApplyHeld(String),
    Redo(i32),
    /// Whether the clipboard is shown where a paste would put it.
    TogglePreview,
}

impl Command {
    /// What it is called where it is written down.
    pub fn name(&self) -> &'static str {
        match self {
            Command::Corner { .. }
            | Command::Select { .. }
            | Command::SelectChanged
            | Command::Deselect => "//sel",
            Command::Adjust(op, _) => op.name(),
            Command::Encapsulate(_) => "//enc",
            Command::Set(_) => "//set",
            Command::Replace(..) => "//replace",
            Command::Stack { .. } => "//stack",
            Command::Move { .. } => "//move",
            Command::Copy(_) => "//copy",
            Command::Cut => "//cut",
            Command::Paste { .. } => "//paste",
            Command::Rotate(_) => "//rotate",
            Command::Flip(_) => "//flip",
            Command::Undo(_) => "//undo",
            Command::ApplyHeld(_) => "/axiom apply",
            Command::Redo(_) => "//redo",
            Command::TogglePreview => "//preview",
        }
    }
}

/// A bare name matches any state. Unspecified properties are wildcards.
#[derive(Clone)]
pub enum Mask {
    Any(Vec<Mask>),
    Existing,
    Block(Block, Vec<String>),
}

pub fn property_names(text: &str) -> Vec<String> {
    let text = if text.contains(':') {
        crate::block_argument::legacy(text).unwrap_or(text)
    } else {
        text
    };
    text.split_once('[')
        .into_iter()
        .flat_map(|(_, tail)| tail.split(','))
        .filter_map(|prop| prop.split_once('=').map(|(key, _)| key.to_owned()))
        .collect()
}

impl Mask {
    /// Split between blocks, never between properties of the same block.
    pub fn parse(text: &str) -> Result<Self, String> {
        let mut inside = false;
        let mut masks = Vec::new();
        for name in text.split(|c| {
            match c {
                '[' => inside = true,
                ']' => inside = false,
                _ => {}
            }
            c == ',' && !inside
        }) {
            let name = name.trim();
            if name == "#existing" {
                masks.push(Self::Existing);
                continue;
            }
            let state = crate::block_argument::legacy(name).unwrap_or(name);
            let full = if state.contains(':') {
                state.to_owned()
            } else {
                format!("minecraft:{state}")
            };
            let block =
                Block::parse(&full).ok_or_else(|| format!("Unknown mask block '{name}'"))?;
            masks.push(Self::Block(block, property_names(name)));
        }
        Ok(Self::Any(masks))
    }

    fn matches(&self, block: &Block) -> bool {
        match self {
            Mask::Any(masks) => masks.iter().any(|m| m.matches(block)),
            Mask::Existing => !block.is_air(),
            Mask::Block(wanted, keys) => {
                block.is_same_kind(wanted)
                    && keys.iter().all(|key| match (block.custom, wanted.custom) {
                        (Some(a), Some(b)) => {
                            let value = |state: crate::custom::CustomState| {
                                state
                                    .properties()
                                    .find(|p| p.split_once('=').is_some_and(|(k, _)| k == key))
                            };
                            value(a) == value(b)
                        }
                        _ => block.state.get(key) == wanted.state.get(key),
                    })
            }
        }
    }
}

fn replaced(old: &Block, target: &Block, explicit: Option<&[String]>) -> Block {
    let Some(keys) = explicit else {
        return target.clone();
    };
    let mut block = target.clone();
    if old.custom.is_none() && target.custom.is_none() {
        for (k, v) in old.state.properties() {
            if !keys.iter().any(|key| key == k)
                && let Some(state) = block.state.with(k, v)
            {
                block.state = state;
            }
        }
        if old.data_kind() == block.data_kind() {
            block.data.clone_from(&old.data);
        }
    }
    block
}

/// What was copied, around the player who copied it.
pub struct Clipboard {
    /// Original box relative to the player. Masked-out cells still count for //paste -s.
    bounds: BlockBounds,
    pub blocks: Patch<Block>,
    count: usize,
}

impl Clipboard {
    fn new(blocks: Patch<Block>, bounds: BlockBounds, origin: BlockPos) -> Clipboard {
        let bounds = bounds.offset(-origin.x, -origin.y, -origin.z);
        let count = blocks.blocks().count();
        Clipboard {
            blocks,
            count,
            bounds,
        }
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

/// What became of a part of an edit with Axiom.
pub enum Drew {
    /// Whether it changed anything.
    Written(bool),
    /// Wait for more sections or offer a one-use confirmation in chat.
    Held(Option<(String, Uuid)>),
    Refused(String),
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
    edits: HashMap<String, Edits>,
    axiom: AxiomHistory,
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
        self.previews = from.previews;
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
            Command::SelectChanged => {
                let bounds = place
                    .world
                    .differences(place.branch, crate::review::Scan::All, |_, _, _| {})
                    .map_err(told)?
                    .ok_or("No changes")?;
                self.selection.select(bounds);
                Ok("Selected changed blocks".into())
            }
            Command::Deselect => {
                self.selection.corners = [None; 2];
                Ok("Nothing is selected".into())
            }
            Command::Set(block) => {
                let bounds = self.selected()?;
                self.write(filled(bounds, &block), place)
            }
            Command::Adjust(op, args) => {
                self.selection.adjust(op, &args, from.facing, place.world)?;
                Ok("Selection adjusted".into())
            }
            Command::Encapsulate(mask) => {
                let bounds = self.selected()?;
                let view = place.world.view(place.branch).map_err(told)?;
                let mut reader = SectionReader::new(&view);
                let matching = bounds
                    .positions()
                    .filter(|p| reader.peek(*p).is_some_and(|b| mask.matches(b)));
                self.selection
                    .select(crate::world::bounds(matching).ok_or("No matching blocks")?);
                Ok("Selection fitted to blocks".into())
            }
            Command::Replace(mask, block, explicit) => {
                let bounds = self.selected()?;
                let view = place.world.view(place.branch).map_err(told)?;
                let mut reader = SectionReader::new(&view);
                let mut patch = Patch::new();
                for position in bounds.positions() {
                    let found = reader.peek(position);
                    if let Some(found) = found.filter(|b| mask.matches(b)) {
                        patch.set(position, replaced(found, &block, explicit.as_deref()));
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
                let step = BlockPos::default().relative(direction);
                let (x, y, z) = (
                    step.x * (high.x - low.x + 1),
                    step.y * (high.y - low.y + 1),
                    step.z * (high.z - low.z + 1),
                );
                let one = copy(&place, bounds, BlockPos::new(0, 0, 0), None)?;
                let mut patch = Patch::new();
                for i in 1..=count {
                    patch = patch.then(one.clone().offset(x * i, y * i, z * i));
                }
                self.write(patch, place)
            }
            Command::Move {
                count,
                direction,
                select,
            } => {
                let bounds = self.selected()?;
                let direction = direction.unwrap_or(from.facing);
                let by = BlockPos::default().relative_by(direction, count);
                let mut moved_selection = self.selection;
                if select {
                    moved_selection.adjust(
                        Adjust::Shift,
                        &count.to_string(),
                        direction,
                        place.world,
                    )?;
                }
                let blocks = copy(&place, bounds, BlockPos::new(0, 0, 0), None)?;
                let moved = blocks.offset(by.x, by.y, by.z);
                let result = self.write(filled(bounds, &Block::AIR).then(moved), place)?;
                self.selection = moved_selection;
                Ok(result)
            }
            Command::Copy(mask) => {
                let bounds = self.selected()?;
                let copied = Clipboard::new(
                    copy(&place, bounds, from.at, mask.as_ref())?,
                    bounds,
                    from.at,
                );
                if copied.count == 0 {
                    return Err("No matching blocks".into());
                }
                let count = copied.count;
                self.clipboard = Some(Arc::new(copied));
                Ok(format!("Copied {}", blocks(count)))
            }
            Command::Cut => {
                let bounds = self.selected()?;
                let copied = Clipboard::new(copy(&place, bounds, from.at, None)?, bounds, from.at);
                let count = copied.count;
                self.write(filled(bounds, &Block::AIR), place)?;
                self.clipboard = Some(Arc::new(copied));
                Ok(format!("Cut {}", blocks(count)))
            }
            Command::Paste { mask, select } => {
                let clipboard = self.copied()?;
                let copied = &clipboard.blocks;
                let target = if select {
                    let at = from.at;
                    let bounds = clipboard.bounds.offset(at.x, at.y, at.z);
                    let height = simc::world::ChunkStore::height(&place.world.main);
                    if ![bounds.min(), bounds.max()].iter().all(|p| {
                        crate::flat::chunks().contains(p.chunk())
                            && (height.min_y()..=height.max_y()).contains(&p.y)
                    }) {
                        return Err("Paste selection would be outside the world".into());
                    }
                    Some(bounds)
                } else {
                    None
                };
                let patch = if let Some(mask) = mask {
                    let mut solid = Patch::new();
                    for (position, block) in copied.blocks() {
                        if mask.matches(block) {
                            solid.set(position, block.clone());
                        }
                    }
                    solid
                } else {
                    copied.clone()
                };
                let result =
                    self.write_inner(patch.offset(from.at.x, from.at.y, from.at.z), place, select)?;
                if let Some(bounds) = target {
                    self.selection.extends = false;
                    self.selection.select(corners(bounds));
                }
                Ok(result)
            }
            Command::Rotate(quarters) => self.turn(Turn::rotate(quarters), "Turned the clipboard"),
            Command::Flip(direction) => self.turn(
                Turn::flip(direction.unwrap_or(from.facing)),
                "Flipped the clipboard",
            ),
            Command::Undo(count) => self.travel(count, place, true),
            Command::ApplyHeld(token) => self.axiom.confirm(place.world, place.branch, &token),
            Command::Redo(count) => self.travel(count, place, false),
            Command::TogglePreview => {
                self.previews = !self.previews;
                Ok(match (self.previews, &self.clipboard) {
                    (false, _) => "Preview is off".into(),
                    (true, None) => "Preview is on; //copy something".into(),
                    (true, Some(_)) => "Preview is on".into(),
                })
            }
        }
    }

    fn copied(&self) -> Result<&Arc<Clipboard>, String> {
        (self.clipboard.as_ref()).ok_or_else(|| "Copy something first".to_owned())
    }

    fn turn(&mut self, turn: Turn, line: &str) -> Outcome {
        let copied = self.copied()?;
        self.clipboard = Some(Arc::new(Clipboard {
            bounds: turn.bounds(copied.bounds),
            blocks: turn.patch(&copied.blocks),
            count: copied.count,
        }));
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

    fn write(&mut self, patch: Patch<Block>, place: Place) -> Outcome {
        self.write_inner(patch, place, false)
    }

    fn write_inner(
        &mut self,
        patch: Patch<Block>,
        Place { world, branch }: Place,
        select: bool,
    ) -> Outcome {
        let (change, outside) = Change::write(world, branch, patch).map_err(told)?;
        let count = change.count();
        let outside = if outside {
            "; the rest is outside the world"
        } else {
            ""
        };
        if count == 0 {
            if select {
                return Ok("Selected the pasted area. No blocks changed".into());
            }
            return Err(format!("Nothing changed{outside}"));
        }
        let edits = self.edits.entry(branch.to_owned()).or_default();
        edits.add(change);
        Ok(format!("Changed {}{outside}", blocks(count)))
    }

    /// Axiom keeps a single client history across worktree switches.
    pub fn draw(
        &mut self,
        patch: Patch<Block>,
        drawn: &Drawn,
        Place { world, branch }: Place,
    ) -> Result<Drew, String> {
        self.axiom.draw(world, branch, drawn, patch).map_err(told)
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

    /// Apply the scratch as one command on its source. Its own history stays on the scratch.
    pub fn apply_scratch(&mut self, world: &mut World, name: &str) -> crate::error::Result<usize> {
        let (parent, patch) = world.scratch_patch(name)?;
        let (change, _) = Change::write(world, &parent, patch)?;
        let count = change.count();
        if count > 0 {
            self.edits.entry(parent).or_default().add(change);
        }
        world.remove_worktree(name, true)?;
        Ok(count)
    }

    /// Forgets the edits of a worktree that is gone.
    pub fn branch_removed(&mut self, branch: &str) {
        self.axiom.removed(branch);
        self.edits.remove(branch);
    }

    /// All patches held by this player.
    pub fn patches(&self) -> impl Iterator<Item = &Patch<Block>> {
        let patches = self.edits.values().flat_map(Edits::patches);
        patches
            .chain(self.axiom.patches())
            .chain(self.clipboard.iter().map(|clipboard| &clipboard.blocks))
    }
}

/// An error of the world as a line for a player.
fn told(error: Error) -> String {
    error.message
}

/// The blocks of a box, moved so that `origin` is at 0, 0, 0.
fn copy(
    place: &Place,
    bounds: BlockBounds,
    origin: BlockPos,
    mask: Option<&Mask>,
) -> Result<Patch<Block>, String> {
    let view = place.world.view(place.branch).map_err(told)?;
    let mut patch = Patch::new();
    let mut reader = SectionReader::new(&view);
    for position in bounds.positions() {
        if let Some(block) = reader
            .peek(position)
            .filter(|b| mask.is_none_or(|m| m.matches(b)))
        {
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

pub(crate) fn volume(bounds: BlockBounds) -> u64 {
    bounds.size().into_iter().fold(1, u64::saturating_mul)
}
