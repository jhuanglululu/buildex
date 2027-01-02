//! Player feedback lives in the editor save. Diffs compare the same cells for players and scripts.

use std::collections::{BTreeMap, BinaryHeap};
use std::time::SystemTime;

use serde::{Deserialize, Serialize};
use simc::data::BlockPos;
use simc::world::{Patch, SectionReader};

use crate::block::Block;
use crate::error::{Error, Result};
use crate::world::{MAIN, World, bounds, time};

#[derive(Clone, Default, Deserialize, Serialize)]
pub struct FeedbackBook {
    last_id: u64,
    pub open: BTreeMap<u64, Feedback>,
}

#[derive(Clone, Deserialize, Serialize)]
pub struct Feedback {
    pub id: u64,
    pub author: String,
    pub branch: String,
    pub created: String,
    #[serde(rename = "box")]
    pub bounds: [i32; 6],
    pub message: String,
    pub detached: bool,
}

impl FeedbackBook {
    pub fn add(
        &mut self,
        author: &str,
        branch: &str,
        bounds: [i32; 6],
        message: &str,
    ) -> Result<u64> {
        let message = message.trim();
        if message.is_empty() || message.chars().count() > 1024 {
            return Err(Error::params("Give a message of 1 to 1024 characters"));
        }
        self.last_id += 1;
        let id = self.last_id;
        self.open.insert(
            id,
            Feedback {
                id,
                author: author.into(),
                branch: branch.into(),
                created: time(SystemTime::now()),
                bounds,
                message: message.into(),
                detached: false,
            },
        );
        Ok(id)
    }

    pub fn resolve(&mut self, id: u64) -> Result<Feedback> {
        self.open
            .remove(&id)
            .ok_or_else(|| Error::new("feedback_not_found", format!("No open feedback #{id}")))
    }

    pub fn detach(&mut self, branch: &str) {
        for entry in self.open.values_mut().filter(|e| e.branch == branch) {
            entry.detached = true;
        }
    }
}

pub enum Scan {
    All,
    Nearby(BlockPos),
    /// Continue after a position in Patch::blocks order. Skip earlier sections entirely.
    After(Option<BlockPos>, usize),
}

impl World {
    pub fn source(&self, name: &str) -> Result<&str> {
        if name == MAIN {
            return Err(Error::params("View a worktree or scratch first"));
        }
        Ok(self.worktree(name)?.scratch_of.as_deref().unwrap_or(MAIN))
    }

    /// The base indexes owned cells, including hand edits without checkpoints. A scratch
    /// also contains a copy of the parent's layer. Ignore unchanged copies even if the
    /// parent has since changed, just as applying the scratch does.
    pub fn differences(
        &self,
        name: &str,
        scan: Scan,
        mut visit: impl FnMut(BlockPos, &Block, &Block),
    ) -> Result<Option<[i32; 6]>> {
        let view = self.view(self.source(name)?)?;
        let tree = self.worktree(name)?;
        let mut source = SectionReader::new(&view);
        let mut layer = SectionReader::new(&tree.layer);
        let mut changed = |(pos, original): (BlockPos, &Block)| {
            let after = layer.peek(pos)?;
            if tree.scratch_of.is_some() && after == original {
                return None;
            }
            let before = source.peek(pos).unwrap_or(&Block::AIR);
            if before == after {
                return None;
            }
            visit(pos, before, after);
            Some(pos)
        };
        match scan {
            Scan::All => Ok(bounds(tree.base.blocks().filter_map(changed))),
            Scan::Nearby(center) => {
                let origin = center.section();
                let nearby = Patch::from_sections(
                    tree.base
                        .entries()
                        .filter(|(p, _)| {
                            (p.x - origin.x).abs() <= 2
                                && (p.y - origin.y).abs() <= 2
                                && (p.z - origin.z).abs() <= 2
                        })
                        .map(|(p, s)| (p, s.clone())),
                );
                Ok(bounds(
                    nearby
                        .blocks()
                        .filter(|(pos, _)| distance(center, *pos) <= 32 * 32)
                        .filter_map(changed),
                ))
            }
            Scan::After(cursor, limit) => {
                let order = |p: BlockPos| (p.section(), p.y, p.z, p.x);
                let mut count = 0;
                for (at, section) in tree.base.entries() {
                    if cursor.is_some_and(|p| at < p.section()) {
                        continue;
                    }
                    let patch = Patch::from_sections([(at, section.clone())]);
                    for cell in patch.blocks() {
                        if cursor.is_some_and(|p| order(cell.0) <= order(p)) {
                            continue;
                        }
                        if changed(cell).is_some() {
                            count += 1;
                            if count == limit {
                                return Ok(None);
                            }
                        }
                    }
                }
                Ok(None)
            }
        }
    }

    pub fn nearby_changes(
        &self,
        name: &str,
        center: BlockPos,
    ) -> Result<Vec<(BlockPos, &'static str)>> {
        let mut closest = BinaryHeap::new();
        self.differences(name, Scan::Nearby(center), |pos, before, after| {
            let color = if after.is_air() {
                "red"
            } else if before.is_air() {
                "lime"
            } else {
                "yellow"
            };
            let entry = (distance(pos, center), pos.x, pos.y, pos.z, color);
            if closest.len() == 512 && closest.peek().is_some_and(|p| *p <= entry) {
                return;
            }
            closest.push(entry);
            if closest.len() > 512 {
                closest.pop();
            }
        })?;
        Ok(closest
            .into_iter()
            .map(|(_, x, y, z, color)| (BlockPos::new(x, y, z), color))
            .collect())
    }
}

fn distance(a: BlockPos, b: BlockPos) -> i64 {
    [a.x - b.x, a.y - b.y, a.z - b.z]
        .into_iter()
        .map(|d| i64::from(d).pow(2))
        .sum()
}
