//! The player's command history is local to a branch. Axiom has one client-side history
//! across branches and sends its reversals as ordinary block writes.

use std::collections::{HashMap, HashSet};

use simc::data::{BlockState, SectionPos};
use simc::world::{
    BlockLayout, Cell, Layout, Patch, PatchCell, PatchSection, PatchSection::Masked,
    PatchSection::Whole, SectionReader,
};
use uuid::Uuid;

use crate::axiom::{Drawn, KEEP};
use crate::block::Block;
use crate::edit::Drew;
use crate::error::Result;
use crate::world::{Way, World, Worlds};

const KEPT: usize = 50;

/// Keep the actual result of a write. An intervening edit from another tool
/// must not become the command's redo.
pub struct Change {
    before: Way,
    after: Patch<Block>,
}

impl Change {
    pub fn write(world: &mut World, branch: &str, patch: Patch<Block>) -> Result<(Self, bool)> {
        let (before, outside) = world.change(branch, patch)?;
        let view = world.view(branch)?;
        let mut reader = SectionReader::new(&view);
        let mut after = Patch::new();
        for (pos, _) in before.shown.blocks() {
            after.set(pos, reader.peek(pos).cloned().unwrap_or(Block::AIR));
        }
        Ok((Self { before, after }, outside))
    }

    fn patches(&self) -> [&Patch<Block>; 4] {
        [
            &self.before.shown,
            &self.before.layer,
            &self.before.base,
            &self.after,
        ]
    }

    pub fn count(&self) -> usize {
        self.before.shown.blocks().count()
    }

    fn apply(&self, world: &mut World, branch: &str, undo: bool) -> Result<Way> {
        if undo {
            world.go_back(branch, &self.before)
        } else {
            Ok(world.change(branch, self.after.clone())?.0)
        }
    }
}

#[derive(Default)]
pub struct Edits {
    undo: Vec<Change>,
    redo: Vec<Change>,
}

impl Edits {
    pub fn add(&mut self, change: Change) {
        self.redo.clear();
        self.undo.push(change);
        if self.undo.len() > KEPT {
            self.undo.remove(0);
        }
    }

    pub fn travel(
        &mut self,
        world: &mut World,
        branch: &str,
        undoes: bool,
    ) -> Result<Option<usize>> {
        let (from, to) = if undoes {
            (&mut self.undo, &mut self.redo)
        } else {
            (&mut self.redo, &mut self.undo)
        };
        let Some(step) = from.last() else {
            return Ok(None);
        };
        let back = step.apply(world, branch, undoes)?;
        to.push(from.pop().unwrap());
        Ok(Some(back.shown.blocks().count()))
    }

    pub fn patches(&self) -> impl Iterator<Item = &Patch<Block>> {
        self.undo.iter().chain(&self.redo).flat_map(Change::patches)
    }
}

struct Step {
    operation: Uuid,
    branch: String,
    change: Change,
    removed: bool,
    // The client moves its cursor even if the player never confirms a reversal.
    applied: bool,
}

impl Step {
    fn target(&self, undo: bool) -> &Patch<Block> {
        if undo {
            &self.change.before.shown
        } else {
            &self.change.after
        }
    }

    fn extend(&mut self, Change { before, after }: Change) {
        // A brush can go over its own blocks. Keep the first before and the last after.
        self.change.before.shown = before
            .shown
            .then(std::mem::take(&mut self.change.before.shown));
        self.change.before.layer = before
            .layer
            .then(std::mem::take(&mut self.change.before.layer));
        self.change.before.base = before
            .base
            .then(std::mem::take(&mut self.change.before.base));
        self.change.after = std::mem::take(&mut self.change.after).then(after);
    }

    fn apply(&mut self, world: &mut World, undo: bool) -> Result<bool> {
        let changed = self.change.apply(world, &self.branch, undo)?;
        self.applied = !undo;
        Ok(!changed.shown.is_empty())
    }
}

/// A reversal may arrive in several buffers with one new UUID. Wait until every section
/// has been matched before offering a button or changing any blocks.
struct Reversal {
    operation: Uuid,
    undo: bool,
    viewing: String,
    remaining: HashSet<SectionPos>,
    token: Option<Uuid>,
}

#[derive(Default)]
pub struct AxiomHistory {
    undo: Vec<Step>,
    redo: Vec<Step>,
    reversal: Option<Reversal>,
}

impl AxiomHistory {
    fn top(&self, undo: bool) -> Option<&Step> {
        if undo {
            self.undo.last()
        } else {
            self.redo.last()
        }
    }

    fn write(
        &mut self,
        world: &mut World,
        branch: &str,
        operation: Uuid,
        patch: Patch<Block>,
    ) -> Result<Drew> {
        if let Some(step) = self.undo.last()
            && step.operation == operation
            && (step.removed || step.branch != branch)
        {
            return Ok(Drew::Refused(format!(
                "Axiom edit started on {}. Remaining blocks skipped",
                step.branch
            )));
        }
        let (change, _) = Change::write(world, branch, patch)?;
        if change.before.shown.is_empty() {
            return Ok(Drew::Written(false));
        }
        self.redo.clear();
        if let Some(last) = self.undo.last_mut()
            && last.operation == operation
            && last.branch == branch
            && !last.removed
        {
            last.extend(change);
        } else {
            self.undo.push(Step {
                operation,
                branch: branch.to_owned(),
                change,
                removed: false,
                applied: true,
            });
            if self.undo.len() > KEPT {
                self.undo.remove(0);
            }
        }
        Ok(Drew::Written(true))
    }

    pub fn draw(
        &mut self,
        world: &mut World,
        branch: &str,
        drawn: &Drawn,
        patch: Patch<Block>,
    ) -> Result<Drew> {
        let operation = drawn.operation;
        let view = world.view(branch)?;
        let matches = |step: &Step, undo| {
            let target = step.target(undo);
            writes_as(target, drawn, &view)
                || (step.branch != branch
                    && world
                        .view(&step.branch)
                        .is_ok_and(|origin| writes_as(target, drawn, &origin)))
        };
        let ongoing = self.reversal.take().filter(|r| r.operation == operation);
        let mut reversal = if let Some(r) = ongoing {
            if r.remaining.is_empty()
                || r.viewing != branch
                || !self.top(r.undo).is_some_and(|step| matches(step, r.undo))
            {
                self.reversal = Some(r);
                return Ok(Drew::Held(None));
            }
            r
        } else {
            // When both are plausible, never silently prefer the local write.
            let candidate = [true, false]
                .into_iter()
                .filter_map(|undo| {
                    let step = self.top(undo)?;
                    (step.operation != operation && matches(step, undo)).then_some((undo, step))
                })
                .min_by_key(|(_, step)| step.branch == branch && !step.removed);
            let Some((undo, step)) = candidate else {
                return self.write(world, branch, operation, patch);
            };
            Reversal {
                operation,
                undo,
                viewing: branch.to_owned(),
                remaining: step.target(undo).sections().collect(),
                token: None,
            }
        };
        let undo = reversal.undo;
        for section in &drawn.sections {
            reversal.remaining.remove(&section.at);
        }
        if !reversal.remaining.is_empty() {
            self.reversal = Some(reversal);
            return Ok(Drew::Held(None));
        }

        let (from, to) = if undo {
            (&mut self.undo, &mut self.redo)
        } else {
            (&mut self.redo, &mut self.undo)
        };
        let mut step = from.pop().unwrap();
        let action = if undo { "undo" } else { "redo" };
        let on = &step.branch;
        let outcome = if step.removed {
            Drew::Refused(format!("Axiom {action} skipped. Worktree {on} was removed"))
        } else if step.applied != undo {
            Drew::Refused(format!(
                "Axiom {action} skipped on {on}. This step is already in that state"
            ))
        } else if on == branch {
            Drew::Written(step.apply(world, undo)?)
        } else if world.view(on).is_err() {
            Drew::Refused(format!("Axiom {action} skipped. Worktree {on} was removed"))
        } else {
            let token = Uuid::new_v4();
            reversal.token = Some(token);
            Drew::Held(Some((format!("Apply Axiom {action} on {on}?"), token)))
        };
        to.push(step);
        self.reversal = Some(reversal);
        Ok(outcome)
    }

    pub fn confirm(
        &mut self,
        world: &mut World,
        branch: &str,
        token: &str,
    ) -> std::result::Result<String, String> {
        let pending = self
            .reversal
            .as_mut()
            .filter(|r| r.viewing == branch && r.token.is_some_and(|id| id.to_string() == token))
            .ok_or("This Axiom confirmation is no longer available here")?;
        pending.token = None;
        let undo = pending.undo;
        let steps = if undo { &mut self.redo } else { &mut self.undo };
        let step = steps.last_mut().unwrap();
        if step.removed {
            return Err("The worktree was removed".into());
        }
        let view = world.view(&step.branch).map_err(|error| error.message)?;
        let mut reader = SectionReader::new(&view);
        if step
            .target(!undo)
            .blocks()
            .any(|(at, expected)| reader.peek(at) != Some(expected))
        {
            return Err(format!(
                "Blocks on {} changed. Nothing was written",
                step.branch
            ));
        }
        step.apply(world, undo).map_err(|error| error.message)?;
        let action = if undo { "Undid" } else { "Redid" };
        Ok(format!("{action} Axiom edit on {}", step.branch))
    }

    pub fn removed(&mut self, branch: &str) {
        for step in self
            .undo
            .iter_mut()
            .chain(&mut self.redo)
            .filter(|s| s.branch == branch)
        {
            step.removed = true;
        }
        if self.reversal.as_ref().is_some_and(|r| r.viewing == branch) {
            self.reversal = None;
        }
    }

    pub fn patches(&self) -> impl Iterator<Item = &Patch<Block>> {
        self.undo
            .iter()
            .chain(&self.redo)
            .flat_map(|step| step.change.patches())
    }
}

/// The state that a section of a patch writes at an index.
fn written(section: &PatchSection<Block>, index: usize) -> Option<BlockState> {
    match section {
        Masked(section) => match section.blocks().get(index) {
            PatchCell::Keep => None,
            PatchCell::Block(block) => Some(block.state),
            _ => Some(BlockState::AIR),
        },
        Whole(section) => match section.blocks().get(index) {
            Cell::Block(block) => Some(block.state),
            _ => Some(BlockState::AIR),
        },
    }
}

/// Axiom can send whole sections. Allow unchanged padding and omitted cells already
/// at the target, but require at least one explicit matching write.
fn writes_as(target: &Patch<Block>, drawn: &Drawn, view: &Worlds) -> bool {
    let at: HashSet<_> = drawn.sections.iter().map(|section| section.at).collect();
    let sections: HashMap<_, _> = target
        .entries()
        .filter(|(pos, _)| at.contains(pos))
        .collect();
    if sections.is_empty() {
        return false;
    }
    let mut reader = SectionReader::new(view);
    let mut writes = false;
    drawn.sections.iter().all(|section| {
        let target = sections.get(&section.at);
        (0..BlockLayout::ENTRIES).all(|index| {
            let drawn = *section.states.get(index);
            let led = target.and_then(|section| written(section, index));
            if drawn != KEEP && led == Some(drawn) {
                writes = true;
                return true;
            }
            if drawn == KEEP && led.is_none() {
                return true;
            }
            let there = reader
                .peek(section.at.block(index))
                .map_or(BlockState::AIR, |b| b.state);
            match led {
                Some(led) => drawn == KEEP && led == there,
                None => drawn == there,
            }
        })
    }) && writes
}
