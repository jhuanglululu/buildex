//! Publishing: a branch as a map that other simc servers load.

use std::borrow::Cow;
use std::fs;
use std::io;
use std::path::PathBuf;

use serde_json::{Value, json};
use simc::data::{BlockPos, SectionPos};
use simc::proto::Registries;
use simc::save::{Snapshot, snapshot};
use simc::world::{Cell, ChunkStore, Layer, Section, SectionRef, WorldHeight};

use crate::block::Block;
use crate::error::{Error, Result};
use crate::protocol::{Answer, Reply, Site, frame, new_id};
use crate::regions::Region;
use crate::saving::COMPRESSION;
use crate::section::hash;
use crate::world::Worlds;

/// What a branch shows, as a store to take a snapshot of.
struct Shown<'a> {
    view: Worlds<'a>,
    height: WorldHeight,
}

impl Layer for Shown<'_> {
    type Block = Block;

    fn get_section(&self, at: SectionPos) -> Option<SectionRef<'_, Section<Cell<Block>>>> {
        self.view.get_section(at)
    }

    fn peek_section(&self, at: SectionPos) -> Option<SectionRef<'_, Section<Cell<Block>>>> {
        self.view.peek_section(at)
    }

    fn peek(&self, pos: BlockPos) -> Option<Cow<'_, Block>> {
        self.view.peek(pos)
    }
}

impl ChunkStore for Shown<'_> {
    fn height(&self) -> WorldHeight {
        self.height
    }
}

/// Copies what `branch` shows, and leaves the writing of the file to a worker.
pub fn publish(site: &Site, branch: &str) -> Result<Reply> {
    let world = &site.world;
    let shown = Shown {
        view: world.view(branch)?,
        height: world.main.height(),
    };
    let chunks = world.built(branch)?;
    let regions: Vec<Value> = (site.regions.shown_on(branch).into_iter())
        .map(|(name, region)| region_json(name, region))
        .collect();
    let result = json!({
        "world": world.name,
        "branch": branch,
        "regions": regions,
        "chunks": chunks.len(),
        "sent": 1,
    });
    let copy = snapshot(&shown, chunks);
    let registries = world.registries.clone();
    Ok(Reply::Later(Box::new(move || {
        let bytes = file(&copy, &registries).map_err(|error| {
            Error::new(
                "publish_failed",
                format!("The map couldn't be made: {error}."),
            )
        })?;
        Ok(Answer {
            result,
            frames: vec![frame(&hash(&bytes), &bytes)],
        })
    })))
}

/// Under its plain name, and without what only Buildex uses, such as when it expires.
fn region_json(name: &str, region: &Region) -> Value {
    json!({
        "name": name,
        "box": region.bounds,
        "tags": region.all_tags(),
        "color": region.shown_color(),
        "description": region.description,
    })
}

/// A folder that goes away with this.
struct Temporary(PathBuf);

impl Temporary {
    fn create() -> io::Result<Temporary> {
        let path = std::env::temp_dir().join(format!("buildex-publish-{}", new_id()));
        fs::create_dir(&path)?;
        Ok(Temporary(path))
    }
}

impl Drop for Temporary {
    fn drop(&mut self) {
        // What is left is only a copy.
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// The bytes of a save. simc writes one only to a path, and leaves a lock beside it.
fn file(
    copy: &Snapshot<Block>,
    registries: &Registries,
) -> std::result::Result<Vec<u8>, Box<dyn std::error::Error>> {
    let encoded = copy.encode(registries, COMPRESSION)?;
    let folder = Temporary::create()?;
    let path = folder.0.join("world.simc");
    simc::save::write(&path, &encoded)?;
    Ok(fs::read(&path)?)
}
