//! The world and its worktrees.
//!
//! `main` is a store. A worktree is a layer of its own over it: a store that is all holes, but for
//! the cells the worktree changed. So a worktree shows what `main` holds now wherever it changed
//! nothing itself. What `main` held under each of those cells when the worktree first wrote it is a
//! patch, the base, and the cells where `main` moved on since are the changes that patch would make.

use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::SystemTime;

use simc::data::{BiomeId, BlockPos, ChunkPos};
use simc::proto::Registries;
use simc::world::{
    BlockBounds, Cell, Chunk, ChunkBounds, ChunkStore, ChunkStoreMut, GridStore, Layer, Patch,
    PatchBiome, PatchCell, PatchSection, Section, SectionReader, SparseStore, Tracked, WorldHeight,
};

use crate::block::{Block, blocks};
use crate::error::{Error, Result, count, existing};
use crate::history::{CellStep, Checkpoint, Edit, History, Record, Step, cells};

pub const MAIN: &str = "main";
/// The one world there is, as the protocol names it.
pub const WORLD: &str = "world";
/// The world's chunks: 512 x 512 blocks around the origin.
pub fn chunks() -> ChunkBounds {
    ChunkBounds::new(ChunkPos::new(-16, -16), ChunkPos::new(15, 15))
}

pub type Main = Tracked<GridStore<Block>>;
pub type Worlds<'a> = simc::world::World<'a, Block>;

pub struct World {
    pub registries: Arc<Registries>,
    pub main: Main,
    pub history: History,
    pub worktrees: BTreeMap<String, Worktree>,
    /// Worktrees that are gone, until the game loop took their viewers back to `main`.
    pub removed: Vec<(String, Worktree)>,
    /// The number of the last checkpoint made. They are shared by all branches.
    pub last_checkpoint: u64,
}

pub struct Worktree {
    /// The worktree's own cells, and holes.
    pub layer: Tracked<SparseStore<Block>>,
    /// What `main` held at each of those cells when the worktree took it.
    pub base: Patch<Block>,
    pub history: History,
    /// The checkpoint on `main` that merged the worktree as it is now.
    pub merged_at: Option<String>,
    /// The merge that was undone, and makes the worktree merged again if it is redone.
    pub undone_merge: Option<String>,
}

/// An edit to make, already checked for everything that needs no world.
pub struct Commit {
    pub branch: String,
    pub request_id: String,
    pub kind: String,
    pub label: String,
    pub origin: [i32; 3],
    pub patch: Patch<Block>,
    /// Blocks the script read, which must still be there.
    pub reads: Vec<(BlockPos, simc::data::BlockState)>,
}

/// A cell where two branches disagree.
pub struct Conflict {
    pub pos: BlockPos,
    pub a: Block,
    pub b: Block,
    /// What `main` held when the worktree took the cell, if one of the branches is `main`.
    pub base: Option<Block>,
}

/// What an undo or redo did.
#[derive(Default)]
pub struct Restored {
    pub checkpoints: Vec<String>,
    /// The cells written, each once.
    pub cells: Patch<Block>,
    pub overridden: Vec<(BlockPos, Block)>,
    /// With the block that was expected and the one found.
    pub skipped: Vec<(BlockPos, Block, Block)>,
}

impl Worktree {
    pub fn new(height: WorldHeight) -> Worktree {
        Worktree {
            layer: Tracked::new(SparseStore::new(height)),
            base: Patch::new(),
            history: History::default(),
            merged_at: None,
            undone_merge: None,
        }
    }

    /// The worktree's cells as an edit of `main`.
    pub fn as_patch(&self) -> Patch<Block> {
        let sections = self
            .layer
            .inner()
            .sections()
            .filter(|(_, section)| !section.is_empty());
        Patch::from_sections(sections.map(|(at, section)| {
            let written = section.blocks().try_map(|_, cell| {
                Ok::<_, std::convert::Infallible>(match cell {
                    Cell::Hole => PatchCell::Keep,
                    Cell::Block(block) => PatchCell::Block(block.clone()),
                })
            });
            let Ok(written) = written;
            let biomes = Section::<PatchCell<Block>>::empty().biomes().clone();
            debug_assert!(biomes.palette() == [PatchBiome::Keep]);
            (
                at,
                PatchSection::Masked(Section::from_parts(written, biomes)),
            )
        }))
    }

    pub fn size(&self) -> usize {
        let sections = self.layer.inner().sections();
        sections
            .map(|(_, section)| 4096 - section.hole_count())
            .sum()
    }

    pub fn bounds(&self) -> Option<[i32; 6]> {
        bounds(self.base.blocks().map(|(pos, _)| pos))
    }

    /// Takes the cells of a worktree that was saved.
    pub fn fill(&mut self, cells: Patch<Block>) {
        self.apply(cells);
    }

    fn apply(&mut self, patch: Patch<Block>) -> Patch<Block> {
        let height = self.layer.height();
        for chunk in patch.chunks() {
            // Holes over `main` change nothing that anyone sees.
            self.layer_mut(chunk, height);
        }
        self.layer.apply_with_undo(patch).undo
    }

    fn layer_mut(&mut self, chunk: ChunkPos, height: WorldHeight) {
        if self.layer.chunk(chunk).is_none() {
            let layer = std::mem::replace(&mut self.layer, Tracked::new(SparseStore::new(height)));
            let (mut store, log) = layer.into_parts();
            store.insert(chunk, Chunk::new(height, Section::empty()));
            self.layer = Tracked::new(store);
            self.layer.pending_mut().append(log);
        }
    }

    /// Writes the cells of `patch` into the base, or takes them out of it, and returns the way back.
    fn rebase(&mut self, patch: &Patch<Block>) -> Patch<Block> {
        let mut undo = Patch::new();
        for (pos, block) in cells(patch) {
            match self.base.get(pos) {
                Some(before) => undo.set(pos, before.into_owned()),
                None => undo.unset(pos),
            }
            match block {
                Some(block) => self.base.set(pos, block.clone()),
                None => self.base.revert(pos),
            }
        }
        undo
    }

    /// Makes both edits, and returns them with their ways back.
    fn step(&mut self, layer: Patch<Block>, base: Patch<Block>) -> CellStep {
        let undo_layer = self.apply(layer.clone());
        let undo_base = self.rebase(&base);
        CellStep {
            layer: Step {
                undo: undo_layer,
                redo: layer,
            },
            base: Step {
                undo: undo_base,
                redo: base,
            },
        }
    }

    /// The worktree is another than the one that was merged.
    fn changed(&mut self) {
        self.merged_at = None;
        self.undone_merge = None;
    }
}

impl World {
    /// `main` under the worktree named `branch`, or alone.
    pub fn view(&self, branch: &str) -> Result<Worlds<'_>> {
        let view = Worlds::new(Block::AIR, BiomeId::PLAINS).with(&self.main);
        if branch == MAIN {
            return Ok(view);
        }
        Ok(view.with(&self.worktree(branch)?.layer))
    }

    pub fn worktree(&self, name: &str) -> Result<&Worktree> {
        self.worktrees
            .get(name)
            .ok_or_else(|| self.no_worktree(name))
    }

    pub fn worktree_mut(&mut self, name: &str) -> Result<&mut Worktree> {
        if !self.worktrees.contains_key(name) {
            return Err(self.no_worktree(name));
        }
        Ok(self.worktrees.get_mut(name).expect("it is there"))
    }

    fn no_worktree(&self, name: &str) -> Error {
        let existing = existing("worktrees", self.worktrees.keys().map(String::as_str));
        Error::new(
            "worktree_not_found",
            format!(
                "Worktree \"{name}\" not found in world {WORLD}; {existing}. The world itself is \
                 the branch \"main\"."
            ),
        )
    }

    pub fn history(&self, branch: &str) -> Result<&History> {
        if branch == MAIN {
            return Ok(&self.history);
        }
        Ok(&self.worktree(branch)?.history)
    }

    /// Makes a commit's edit and records it, or returns the checkpoint it already made. `None`
    /// when every block is there already.
    pub fn commit(&mut self, commit: Commit) -> Result<Option<Checkpoint>> {
        if let Some(made) = self.history(&commit.branch)?.by_request(&commit.request_id) {
            return Ok(Some(made.clone()));
        }
        check_inside(commit.patch.chunks(), &commit.patch)?;
        self.check_reads(&commit)?;
        let Commit {
            branch,
            request_id,
            kind,
            label,
            origin,
            patch,
            ..
        } = commit;
        let edit = if branch == MAIN {
            let undo = self.main.apply_with_undo(patch.clone()).undo;
            Edit::of_main(undo, patch)
        } else {
            self.edit_worktree(&branch, &patch)?
        };
        if edit.shown.undo.is_empty() {
            return Ok(None);
        }
        if branch != MAIN {
            self.worktree_mut(&branch)?.changed();
        }
        self.record(&branch, request_id, &kind, label, Some(origin), edit)
            .map(Some)
    }

    fn check_reads(&self, commit: &Commit) -> Result<()> {
        let view = self.view(&commit.branch)?;
        let mut reader = SectionReader::new(&view);
        for &(pos, state) in &commit.reads {
            if reader
                .peek(pos)
                .map_or(Block::AIR.state, |block| block.state)
                != state
            {
                return Err(Error::new(
                    "world_changed",
                    format!(
                        "The world changed at {} since the script read it; nothing was changed, \
                         run the script again.",
                        position(pos)
                    ),
                ));
            }
        }
        Ok(())
    }

    /// Writes into the worktree the cells of `patch` that differ from what it shows.
    fn edit_worktree(&mut self, name: &str, patch: &Patch<Block>) -> Result<Edit> {
        let worktree = self.worktree(name)?;
        let mut shown = Step::default();
        let mut base = Patch::new();
        let mut main = SectionReader::new(&self.main);
        let mut layer = SectionReader::new(&worktree.layer);
        for (pos, block) in patch.blocks() {
            let own = layer.peek(pos);
            let is_new = own.is_none();
            let before = match own {
                Some(own) => own.clone(),
                None => main.peek(pos).cloned().unwrap_or(Block::AIR),
            };
            if before == *block {
                continue;
            }
            if is_new {
                base.set(pos, before.clone());
            }
            shown.undo.set(pos, before);
            shown.redo.set(pos, block.clone());
        }
        let cells = self.worktree_mut(name)?.step(shown.redo.clone(), base);
        Ok(Edit::of_worktree(shown, cells))
    }

    /// Adds a checkpoint for an edit that was made. Without an origin it is the lowest corner.
    fn record(
        &mut self,
        branch: &str,
        request_id: String,
        kind: &str,
        label: String,
        origin: Option<[i32; 3]>,
        edit: Edit,
    ) -> Result<Checkpoint> {
        let mut palette = BTreeMap::new();
        let (mut placed, mut replaced) = (0, 0);
        let mut by_block = vec![0usize; blocks().count()];
        for (pos, before) in edit.shown.undo.blocks() {
            placed += 1;
            replaced += usize::from(!before.state.is_air());
            let after = edit
                .shown
                .redo
                .get(pos)
                .expect("what is undone was written");
            by_block[usize::from(after.state.block().id())] += 1;
        }
        for (block, count) in blocks().zip(by_block).filter(|(_, count)| *count > 0) {
            palette.insert(block.name().to_owned(), count);
        }
        let bounds = bounds(edit.shown.undo.blocks().map(|(pos, _)| pos));
        self.last_checkpoint += 1;
        let checkpoint = Checkpoint {
            id: format!("cp-{}", self.last_checkpoint),
            branch: branch.to_owned(),
            kind: kind.to_owned(),
            label,
            origin: origin
                .or(bounds.map(|[x, y, z, ..]| [x, y, z]))
                .unwrap_or_default(),
            time: time(SystemTime::now()),
            placed,
            replaced,
            bounds,
            palette,
            request_id,
        };
        let record = Record::new(checkpoint.clone(), edit);
        if branch == MAIN {
            self.history.add(record);
        } else {
            self.worktree_mut(branch)?.history.add(record);
        }
        Ok(checkpoint)
    }

    /// Undoes the newest `count` checkpoints of a branch, newest first. With `keep`, blocks that
    /// were changed since stay.
    pub fn undo(&mut self, branch: &str, count: usize, keep: bool) -> Result<Restored> {
        let mut restored = Restored::default();
        for _ in 0..count {
            let history = self.history_mut(branch)?;
            let Some(record) = history.log.pop_back() else {
                break;
            };
            let mut edit = record.edit.clone();
            if let Some(cells) = &mut edit.cells {
                let worktree = self.worktree_mut(branch)?;
                worktree.changed();
                let found = worktree.step(cells.layer.undo.clone(), cells.base.undo.clone());
                cells.layer.redo = found.layer.undo;
                cells.base.redo = found.base.undo;
                restored.cells = std::mem::take(&mut restored.cells).then(edit.shown.undo.clone());
            } else {
                self.merge_undone(&record.checkpoint);
                let expected = |pos| edit.shown.redo.get(pos).map(|block| block.into_owned());
                let write = restored
                    .sort(&self.main, &edit.shown.undo, expected, keep)
                    .written;
                edit.found = self.main.apply_with_undo(write).undo;
            }
            restored.checkpoints.push(record.checkpoint.id.clone());
            let checkpoint = record.checkpoint.clone();
            let history = self.history_mut(branch)?;
            history.undone.push(Arc::new(Record::new(checkpoint, edit)));
        }
        Ok(restored)
    }

    /// Redoes the `count` checkpoints undone last, that one first.
    pub fn redo(&mut self, branch: &str, count: usize, keep: bool) -> Result<Restored> {
        let mut restored = Restored::default();
        for _ in 0..count {
            let history = self.history_mut(branch)?;
            let Some(record) = history.undone.pop() else {
                break;
            };
            let mut edit = record.edit.clone();
            if let Some(cells) = &mut edit.cells {
                let worktree = self.worktree_mut(branch)?;
                worktree.changed();
                let found = worktree.step(cells.layer.redo.clone(), cells.base.redo.clone());
                cells.layer.undo = found.layer.undo;
                cells.base.undo = found.base.undo;
                restored.cells = std::mem::take(&mut restored.cells).then(edit.shown.redo.clone());
            } else {
                let expected = |pos| edit.shown.undo.get(pos).map(|block| block.into_owned());
                let found = std::mem::take(&mut edit.found);
                let sorted = restored.sort(&self.main, &found, expected, keep);
                // A later undo puts back what was there instead.
                edit.shown.undo = edit.shown.undo.then(sorted.found);
                edit.shown.redo = edit.shown.redo.then(found);
                let _ = self.main.apply(sorted.written);
                self.merge_redone(&record.checkpoint);
            }
            restored.checkpoints.push(record.checkpoint.id.clone());
            let checkpoint = record.checkpoint.clone();
            let history = self.history_mut(branch)?;
            history
                .log
                .push_back(Arc::new(Record::new(checkpoint, edit)));
        }
        Ok(restored)
    }

    fn history_mut(&mut self, branch: &str) -> Result<&mut History> {
        if branch == MAIN {
            return Ok(&mut self.history);
        }
        Ok(&mut self.worktree_mut(branch)?.history)
    }

    fn merge_undone(&mut self, checkpoint: &Checkpoint) {
        if let Some(worktree) = self.merged_by(checkpoint)
            && worktree.merged_at.as_ref() == Some(&checkpoint.id)
        {
            worktree.undone_merge = worktree.merged_at.take();
        }
    }

    fn merge_redone(&mut self, checkpoint: &Checkpoint) {
        if let Some(worktree) = self.merged_by(checkpoint)
            && worktree.undone_merge.as_ref() == Some(&checkpoint.id)
        {
            worktree.merged_at = worktree.undone_merge.take();
        }
    }

    fn merged_by(&mut self, checkpoint: &Checkpoint) -> Option<&mut Worktree> {
        let is_merge = checkpoint.kind == "merge";
        is_merge
            .then(|| self.worktrees.get_mut(&checkpoint.label))
            .flatten()
    }

    /// The cells where `a` and `b` disagree, ordered by x, y and z. Between a worktree and `main`,
    /// those where `main` holds neither the worktree's block nor the one the worktree took the cell
    /// from.
    pub fn conflicts(&self, a: &str, b: &str) -> Result<Vec<Conflict>> {
        let mut conflicts: Vec<Conflict> = match (a == MAIN, b == MAIN) {
            (false, false) => {
                let (a, b) = (self.worktree(a)?, self.worktree(b)?);
                let mut theirs = SectionReader::new(&b.layer);
                let own = a.as_patch();
                own.blocks()
                    .filter_map(|(pos, mine)| {
                        let their = theirs.peek(pos).filter(|their| *their != mine)?;
                        Some(Conflict {
                            pos,
                            a: mine.clone(),
                            b: their.clone(),
                            base: None,
                        })
                    })
                    .collect()
            }
            (main_first, _) => {
                let worktree = self.worktree(if main_first { b } else { a })?;
                let mut layer = SectionReader::new(&worktree.layer);
                (worktree.base.changes(&self.main))
                    .filter_map(|change| {
                        let now = change.before?.into_owned();
                        let own = layer.peek(change.pos)?.clone();
                        if own == now {
                            return None;
                        }
                        let (a, b) = if main_first { (now, own) } else { (own, now) };
                        Some(Conflict {
                            pos: change.pos,
                            a,
                            b,
                            base: change.after.cloned(),
                        })
                    })
                    .collect()
            }
        };
        conflicts.sort_by_key(|conflict| (conflict.pos.x, conflict.pos.y, conflict.pos.z));
        Ok(conflicts)
    }

    /// Drops the worktree's cells that conflict with `to`, inside `within`, as a checkpoint.
    pub fn yield_to(
        &mut self,
        name: &str,
        to: &str,
        within: Option<BlockBounds>,
        request_id: String,
    ) -> Result<(usize, Option<Checkpoint>)> {
        let mut conflicts = self.conflicts(name, to)?;
        conflicts.retain(|conflict| within.is_none_or(|bounds| bounds.contains(conflict.pos)));
        if conflicts.is_empty() {
            return Ok((0, None));
        }
        let mut shown = Step::default();
        let mut holes = Patch::new();
        for conflict in &conflicts {
            let now = self
                .main
                .peek(conflict.pos)
                .map_or(Block::AIR, |now| now.into_owned());
            shown.undo.set(conflict.pos, conflict.a.clone());
            shown.redo.set(conflict.pos, now);
            holes.unset(conflict.pos);
        }
        let worktree = self.worktree_mut(name)?;
        worktree.changed();
        let cells = worktree.step(holes.clone(), holes);
        let origin = within.map(|bounds| [bounds.min().x, bounds.min().y, bounds.min().z]);
        let edit = Edit::of_worktree(shown, cells);
        let checkpoint = self.record(name, request_id, "yield", to.to_owned(), origin, edit)?;
        Ok((conflicts.len(), Some(checkpoint)))
    }

    /// Takes what `main` holds now as the base of every cell in conflict with it.
    pub fn sync(&mut self, name: &str) -> Result<usize> {
        let conflicts = self.conflicts(name, MAIN)?;
        let worktree = self.worktree_mut(name)?;
        for conflict in &conflicts {
            worktree.base.set(conflict.pos, conflict.b.clone());
        }
        Ok(conflicts.len())
    }

    /// Writes the worktree into `main` as one checkpoint. `Err` with the conflicts if there are any.
    pub fn merge(
        &mut self,
        name: &str,
        request_id: String,
    ) -> Result<std::result::Result<Checkpoint, Vec<Conflict>>> {
        if let Some(made) = self.history.by_request(&request_id) {
            return Ok(Ok(made.clone()));
        }
        let conflicts = self.conflicts(name, MAIN)?;
        if !conflicts.is_empty() {
            return Ok(Err(conflicts));
        }
        let patch = self.worktree(name)?.as_patch();
        let undo = self.main.apply_with_undo(patch.clone()).undo;
        if undo.is_empty() {
            return Err(Error::new(
                "nothing_to_merge",
                format!(
                    "Main already holds every block of worktree \"{name}\"; there is nothing to merge."
                ),
            ));
        }
        let edit = Edit::of_main(undo, patch);
        let made = self.record(MAIN, request_id, "merge", name.to_owned(), None, edit)?;
        let worktree = self.worktree_mut(name)?;
        worktree.changed();
        worktree.merged_at = Some(made.id.clone());
        Ok(Ok(made))
    }

    pub fn create_worktree(&mut self, name: &str) -> Result<()> {
        check_worktree_name(name)?;
        if self.worktrees.contains_key(name) {
            return Err(Error::new(
                "worktree_exists",
                format!(
                    "Worktree \"{name}\" already exists in world {WORLD}; choose another name."
                ),
            ));
        }
        let worktree = Worktree::new(self.main.height());
        self.worktrees.insert(name.to_owned(), worktree);
        Ok(())
    }

    pub fn remove_worktree(&mut self, name: &str, force: bool) -> Result<()> {
        let worktree = self.worktree(name)?;
        let size = worktree.size();
        if !force && size > 0 && worktree.merged_at.is_none() {
            return Err(Error::new(
                "worktree_unmerged",
                format!(
                    "Worktree \"{name}\" has {} that are not merged into main; merge it, or remove \
                     it with force to discard them.",
                    count(size, "changed cell", "changed cells")
                ),
            ));
        }
        self.removed.extend(self.worktrees.remove_entry(name));
        Ok(())
    }
}

/// What to write of a patch, by [`Restored::sort`].
struct Sorted {
    written: Patch<Block>,
    /// Where something else was than expected: what was there.
    found: Patch<Block>,
}

impl Restored {
    /// Sorts the blocks of `patch` by what `main` holds in their place: the block already, the one
    /// expected, or another.
    fn sort(
        &mut self,
        main: &Main,
        patch: &Patch<Block>,
        expected: impl Fn(BlockPos) -> Option<Block>,
        keep: bool,
    ) -> Sorted {
        let mut written = Patch::new();
        let mut found = Patch::new();
        let mut main = SectionReader::new(main);
        for (pos, target) in patch.blocks() {
            let now = main.peek(pos).cloned().unwrap_or(Block::AIR);
            if now == *target {
                found.set(pos, now);
                continue;
            }
            let expected = expected(pos).unwrap_or(Block::AIR);
            if now != expected {
                if keep {
                    self.skipped.push((pos, expected, now));
                    continue;
                }
                self.overridden.push((pos, now.clone()));
                found.set(pos, now);
            }
            written.set(pos, target.clone());
        }
        self.cells = std::mem::take(&mut self.cells).then(written.clone());
        Sorted { written, found }
    }
}

/// The box around positions.
pub fn bounds(positions: impl Iterator<Item = BlockPos>) -> Option<[i32; 6]> {
    positions.fold(None, |bounds, pos| {
        let [x1, y1, z1, x2, y2, z2] = bounds.unwrap_or([pos.x, pos.y, pos.z, pos.x, pos.y, pos.z]);
        Some([
            x1.min(pos.x),
            y1.min(pos.y),
            z1.min(pos.z),
            x2.max(pos.x),
            y2.max(pos.y),
            z2.max(pos.z),
        ])
    })
}

/// `[x, y, z]`, as messages show a position.
pub fn position(pos: BlockPos) -> String {
    format!("[{}, {}, {}]", pos.x, pos.y, pos.z)
}

pub fn time(at: SystemTime) -> String {
    humantime::format_rfc3339_seconds(at).to_string()
}

fn check_inside(chunks: impl Iterator<Item = ChunkPos>, patch: &Patch<Block>) -> Result<()> {
    let world = self::chunks();
    let Some(chunk) = chunks.into_iter().find(|chunk| !world.contains(*chunk)) else {
        return Ok(());
    };
    let cell = patch.blocks().find(|(pos, _)| pos.chunk() == chunk);
    let at = cell.map_or_else(String::new, |(pos, _)| format!(" at {}", position(pos)));
    Err(Error::new(
        "outside_world",
        format!(
            "The cell{at} is outside this world, which goes from {} {} to {} {} (x and z).",
            world.min().x * 16,
            world.min().z * 16,
            world.max().x * 16 + 15,
            world.max().z * 16 + 15
        ),
    ))
}

pub fn check_worktree_name(name: &str) -> Result<()> {
    if name == MAIN {
        return Err(Error::new(
            "invalid_worktree_name",
            "\"main\" is the world itself and cannot name a worktree; choose another name.",
        ));
    }
    let valid =
        |byte: u8| byte.is_ascii_lowercase() || byte.is_ascii_digit() || b"_-".contains(&byte);
    let starts = name
        .bytes()
        .next()
        .is_some_and(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit());
    if !starts || name.len() > 32 || !name.bytes().all(valid) {
        return Err(Error::new(
            "invalid_worktree_name",
            format!(
                "Worktree name \"{name}\" is not valid; use 1 to 32 of a-z, 0-9, _ and -, starting \
                 with a letter or digit."
            ),
        ));
    }
    Ok(())
}
