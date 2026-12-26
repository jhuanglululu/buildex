//! The checkpoints of a branch. Each holds two patches: the way back and the way there again.

use std::collections::{BTreeMap, VecDeque};
use std::sync::{Arc, OnceLock};

use serde::{Deserialize, Serialize};
use simc::data::BlockPos;
use simc::world::{Patch, PatchCell, PatchSection};

use crate::block::Block;

/// How many of its newest checkpoints a branch keeps.
const KEPT: usize = 200;

/// A checkpoint as the protocol sends it.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Checkpoint {
    pub id: String,
    pub branch: String,
    /// `run`, `schematic`, `merge` or `yield`.
    pub kind: String,
    pub label: String,
    pub origin: [i32; 3],
    pub time: String,
    pub placed: usize,
    pub replaced: usize,
    #[serde(rename = "box")]
    pub bounds: Option<[i32; 6]>,
    /// The placed blocks by id.
    pub palette: BTreeMap<String, usize>,
    pub request_id: String,
}

/// The two ways of an edit. Applying one gives the other back, as it finds the world.
#[derive(Clone, Debug, Default)]
pub struct Step {
    pub undo: Patch<Block>,
    pub redo: Patch<Block>,
}

/// What a checkpoint did.
#[derive(Clone, Debug)]
pub struct Edit {
    /// The blocks that were shown before and after. On `main` they are the edit itself.
    pub shown: Step,
    /// The edit of a worktree's own cells.
    pub cells: Option<CellStep>,
    /// Once undone on `main`: the blocks the undo wrote over, which a redo puts back.
    pub found: Patch<Block>,
}

impl Edit {
    pub fn of_main(undo: Patch<Block>, redo: Patch<Block>) -> Edit {
        Edit {
            shown: Step { undo, redo },
            cells: None,
            found: Patch::new(),
        }
    }

    pub fn of_worktree(shown: Step, cells: CellStep) -> Edit {
        Edit {
            shown,
            cells: Some(cells),
            found: Patch::new(),
        }
    }
}

/// An edit of a worktree. A hole is a cell the worktree doesn't have.
#[derive(Clone, Debug, Default)]
pub struct CellStep {
    pub layer: Step,
    pub base: Step,
}

#[derive(Clone, Debug)]
pub struct Record {
    pub checkpoint: Checkpoint,
    pub edit: Edit,
    /// The folder of its patches, once a save named it.
    pub file: OnceLock<String>,
}

impl Record {
    pub fn new(checkpoint: Checkpoint, edit: Edit) -> Record {
        Record {
            checkpoint,
            edit,
            file: OnceLock::new(),
        }
    }
}

/// A branch's log, and the undone checkpoints that can be redone.
#[derive(Clone, Debug, Default)]
pub struct History {
    /// Oldest first.
    pub log: VecDeque<Arc<Record>>,
    /// The one undone last is last.
    pub undone: Vec<Arc<Record>>,
}

impl History {
    /// Adds a checkpoint. What was undone can't be redone any more.
    pub fn add(&mut self, record: Record) {
        self.undone.clear();
        self.log.push_back(Arc::new(record));
        while self.log.len() > KEPT {
            self.log.pop_front();
        }
    }

    pub fn by_request(&self, request: &str) -> Option<&Checkpoint> {
        let mut checkpoints = self.log.iter().map(|record| &record.checkpoint);
        checkpoints.find(|checkpoint| checkpoint.request_id == request)
    }

    pub fn newest(&self) -> Option<&Arc<Record>> {
        self.log.back()
    }
}

/// Every cell a patch writes, `None` for a hole. simc lists only the blocks.
pub fn cells(patch: &Patch<Block>) -> impl Iterator<Item = (BlockPos, Option<&Block>)> {
    patch.entries().flat_map(|(at, section)| {
        let written: Vec<_> = match section {
            PatchSection::Masked(section) => (section.blocks().iter().enumerate())
                .filter_map(|(index, cell)| match cell {
                    PatchCell::Keep => None,
                    PatchCell::Hole => Some((at.block(index), None)),
                    PatchCell::Block(block) => Some((at.block(index), Some(block))),
                })
                .collect(),
            PatchSection::Whole(section) => (section.blocks().iter().enumerate())
                .map(|(index, cell)| (at.block(index), cell.as_block()))
                .collect(),
        };
        written
    })
}
