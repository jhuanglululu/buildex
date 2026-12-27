//! What a player can undo and redo on a branch.
//!
//! Axiom has an undo of its own. It keeps blocks and not what they belong to, and sends its undo as an
//! edit like any other, so [`Edits::recognize`] compares what comes with the last edits.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use simc::data::{BlockState, SectionPos};
use simc::world::{
    BlockLayout, Cell, Layout, Patch, PatchCell, PatchSection, PatchSection::Masked,
    PatchSection::Whole, SectionReader,
};
use uuid::Uuid;

use crate::axiom::{Drawn, KEEP};
use crate::block::Block;
use crate::error::Result;
use crate::world::{Way, World, Worlds};

/// How many edits can be undone.
const KEPT: usize = 50;

/// What one undo takes back, or one redo makes again.
#[derive(Clone, Default)]
pub struct Step {
    /// The operation of Axiom that made it.
    operation: Option<Uuid>,
    /// The operation of Axiom that took it back or made it again, which may go on.
    moved_by: Option<Uuid>,
    /// The ways back from its parts, in the order they were made.
    ways: Vec<Arc<Way>>,
    /// The ways that took it back, if Axiom made it: its own undo may still send them.
    taken: Vec<Arc<Way>>,
}

/// What a player can undo and redo on one branch, the last at the end.
#[derive(Clone, Default)]
pub struct Edits {
    undo: Vec<Step>,
    redo: Vec<Step>,
}

/// What an edit with Axiom repeats.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Repeats {
    Undo,
    Redo,
    /// The undo of an edit that `//undo` took back before.
    Undone,
}

impl Edits {
    /// Adds an edit, or a part of the last one if both are of one operation.
    pub fn add(&mut self, way: Way, operation: Option<Uuid>) {
        self.redo.clear();
        let way = Arc::new(way);
        if let Some(last) = self.undo.last_mut()
            && operation.is_some()
            && last.operation == operation
        {
            last.ways.push(way);
            return;
        }
        self.undo.push(Step {
            operation,
            ways: vec![way],
            ..Step::default()
        });
        if self.undo.len() > KEPT {
            self.undo.remove(0);
        }
    }

    /// Takes the last edit back, or makes it again. Returns how many blocks changed, or `None` when
    /// there is no edit.
    pub fn travel(
        &mut self,
        world: &mut World,
        branch: &str,
        undoes: bool,
    ) -> Result<Option<usize>> {
        let (from, to) = self.sides(undoes);
        let Some(step) = from.pop() else {
            return Ok(None);
        };
        let (step, changed) = step.go(world, branch, undoes)?;
        to.push(step);
        Ok(Some(changed))
    }

    fn sides(&mut self, undoes: bool) -> (&mut Vec<Step>, &mut Vec<Step>) {
        if undoes {
            (&mut self.undo, &mut self.redo)
        } else {
            (&mut self.redo, &mut self.undo)
        }
    }

    /// Whether Axiom's edit writes what its own undo of an edit here would, or its redo. `view` is what
    /// this branch shows.
    pub fn recognize(&self, drawn: &Drawn, view: &Worlds) -> Option<Repeats> {
        let of_axiom = |step: &&Step| step.operation.is_some();
        let undo = self.undo.iter().rfind(of_axiom);
        // An operation can go over its own blocks again.
        let undo = undo.filter(|step| step.operation != Some(drawn.operation));
        let redo = self.redo.iter().rfind(of_axiom);
        let candidates = [
            (Repeats::Undo, undo.map(|step| &step.ways)),
            (Repeats::Redo, redo.map(|step| &step.ways)),
            (Repeats::Undone, redo.map(|step| &step.taken)),
        ];
        let found = candidates.into_iter().find(|(_, ways)| {
            let ways = ways.map(Vec::as_slice).unwrap_or_default();
            writes_as(ways, drawn, view)
        });
        found.map(|(repeats, _)| repeats)
    }

    /// Takes the last edit of Axiom back, or makes it again, in the sections that `drawn` names. Another
    /// part of the same operation of Axiom goes on with it. Returns whether blocks changed.
    pub fn follow(
        &mut self,
        drawn: &Drawn,
        world: &mut World,
        branch: &str,
        undoes: bool,
    ) -> Result<bool> {
        let (from, to) = self.sides(undoes);
        let Some(index) = from.iter().rposition(|step| step.operation.is_some()) else {
            return Ok(false);
        };
        let at = drawn.sections.iter().map(|section| section.at).collect();
        let part = from[index].split_off(&at);
        if from[index].ways.is_empty() {
            from.remove(index);
        }
        let (mut part, changed) = part.go(world, branch, undoes)?;
        part.moved_by = Some(drawn.operation);
        match to.last_mut() {
            Some(last) if last.moved_by == part.moved_by && last.operation == part.operation => {
                last.ways.extend(part.ways);
                last.taken.extend(part.taken);
            }
            _ => to.push(part),
        }
        Ok(changed > 0)
    }

    pub fn patches(&self) -> impl Iterator<Item = &Patch<Block>> {
        let steps = self.undo.iter().chain(&self.redo);
        let ways = steps.flat_map(|step| step.ways.iter().chain(&step.taken));
        ways.flat_map(|way| [&way.shown, &way.layer, &way.base])
    }
}

impl Step {
    /// Goes its ways back, the last first. Returns the step that leads here again, and how many blocks
    /// changed.
    fn go(self, world: &mut World, branch: &str, undoes: bool) -> Result<(Step, usize)> {
        let (mut ways, mut changed) = (Vec::with_capacity(self.ways.len()), 0);
        for way in self.ways.iter().rev() {
            let back = world.go_back(branch, way)?;
            changed += back.shown.blocks().count();
            ways.push(Arc::new(back));
        }
        let keeps = undoes && self.operation.is_some();
        let step = Step {
            operation: self.operation,
            moved_by: None,
            ways,
            taken: if keeps { self.ways } else { Vec::new() },
        };
        Ok((step, changed))
    }

    /// Takes out what is in these sections.
    fn split_off(&mut self, at: &HashSet<SectionPos>) -> Step {
        let (mut taken, mut left) = (Vec::new(), Vec::new());
        for way in self.ways.drain(..) {
            let is_in = |section: &SectionPos| at.contains(section);
            let sections = || way.shown.sections().chain(way.layer.sections());
            if sections().all(|section| is_in(&section)) {
                taken.push(way);
            } else if !sections().any(|section| is_in(&section)) {
                left.push(way);
            } else {
                let part = |keeps: bool| {
                    let part = |patch: &Patch<Block>| {
                        let sections = patch.entries().filter(|(at, _)| is_in(at) == keeps);
                        Patch::from_sections(sections.map(|(at, section)| (at, section.clone())))
                    };
                    Arc::new(Way {
                        shown: part(&way.shown),
                        layer: part(&way.layer),
                        base: part(&way.base),
                    })
                };
                taken.push(part(true));
                left.push(part(false));
            }
        }
        self.ways = left;
        Step {
            operation: self.operation,
            ways: taken,
            ..Step::default()
        }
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

/// Whether an edit writes what these ways lead back to, in the sections it has. What it writes beside
/// that must be there already: a client may send whole sections, or only what changes.
fn writes_as(ways: &[Arc<Way>], drawn: &Drawn, view: &Worlds) -> bool {
    let at: HashSet<SectionPos> = drawn.sections.iter().map(|section| section.at).collect();
    let mut led: HashMap<SectionPos, Vec<Option<BlockState>>> = HashMap::new();
    // The first way leads to what was there before all of them.
    for way in ways.iter().rev() {
        for (pos, section) in way.shown.entries().filter(|(pos, _)| at.contains(pos)) {
            let states = led
                .entry(pos)
                .or_insert_with(|| vec![None; BlockLayout::ENTRIES]);
            for (index, state) in states.iter_mut().enumerate() {
                *state = written(section, index).or(*state);
            }
        }
    }
    let mut reader = SectionReader::new(view);
    let mut writes = false;
    drawn.sections.iter().all(|section| {
        let led = led.get(&section.at);
        (0..BlockLayout::ENTRIES).all(|index| {
            let drawn = *section.states.get(index);
            let led = led.and_then(|states| states[index]);
            if drawn != KEEP && led == Some(drawn) {
                writes = true;
                return true;
            }
            if drawn == KEEP && led.is_none() {
                return true;
            }
            let there = reader.peek(section.at.block(index));
            let there = there.map_or(BlockState::AIR, |block| block.state);
            match led {
                Some(led) => drawn == KEEP && led == there,
                None => drawn == there,
            }
        })
    }) && writes
}
