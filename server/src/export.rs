//! Writes the saved world as the region files of a vanilla world, with the blocks and what signs,
//! banners, heads, shelves and chests hold.
//!
//! `cargo run --release --bin export -- OUTPUT [--data FOLDER] [--world NAME] [--worktree NAME]
//! [--blocks FILE]` makes the folder OUTPUT, which is to be a vanilla world's
//! `dimensions/minecraft/overworld`. With a worktree it is the world as that worktree shows it. Chunks
//! that nothing was built in are left out, except for those around the origin. Custom blocks are
//! written as what they look like. Stop the server first, or the last changes can be missing.

use std::error::Error;
use std::path::PathBuf;

use buildex_server::block::Block;
use buildex_server::custom;
use buildex_server::error::existing;
use buildex_server::saving::{Saves, worlds};
use buildex_server::world::{MAIN, WORLD};
use simc::anvil::{self, AnvilBlockOut, SavedBlockEntity};
use simc::data::Ident;
use simc::proto::RegistriesBuilder;
use simc::world::{ChunkStore, ClientBlock};

fn main() -> Result<(), Box<dyn Error + Send + Sync>> {
    let (mut output, mut data) = (None, PathBuf::from("run"));
    let (mut name, mut branch) = (WORLD.to_owned(), MAIN.to_owned());
    let mut blocks = None;
    let mut words = std::env::args().skip(1);
    while let Some(word) = words.next() {
        let mut value = || words.next().ok_or(format!("{word} needs a value"));
        match word.as_str() {
            "--data" => data = value()?.into(),
            "--world" => name = value()?,
            "--worktree" => branch = value()?,
            "--blocks" => blocks = Some(PathBuf::from(value()?)),
            _ if word.starts_with('-') || output.is_some() => {
                return Err(format!("unknown argument {word}").into());
            }
            _ => output = Some(PathBuf::from(word)),
        }
    }
    let output = output.ok_or("give the folder to make")?;
    if output.exists() {
        return Err(format!("{} exists already; give a new folder", output.display()).into());
    }
    if !data.is_dir() {
        return Err(format!("{} has no saved world", data.display()).into());
    }
    let names = worlds(&data)?;
    if !names.contains(&name) {
        let existing = existing("worlds", names.iter().map(String::as_str));
        return Err(format!("{} has no world {name}; {existing}", data.display()).into());
    }

    custom::set(custom::read(&data, blocks.as_deref())?);
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let (world, ..) = Saves::open(&data, &name)?.load(registries.clone())?;
    let view = world.view(&branch).map_err(|error| error.message)?;
    // `export` makes a region of the chunks of it that follow each other.
    let mut chunks = world.built(&branch).map_err(|error| error.message)?;
    chunks.sort_by_key(|chunk| (chunk.x >> 5, chunk.z >> 5, chunk.x, chunk.z));
    for region in anvil::export(&view, world.main.height(), chunks, saved) {
        anvil::write(&output, &region?)?;
    }
    println!("Wrote {branch} of {name} to {}", output.display());
    Ok(())
}

/// A block as vanilla saves it. A custom block is saved as what it looks like.
fn saved(block: &Block) -> AnvilBlockOut {
    let entity = block.block_entity().map(|entity| {
        let id = Ident::new(entity.kind.name()).expect("vanilla names are identifiers");
        SavedBlockEntity::new(id, entity.nbt)
    });
    AnvilBlockOut {
        entity,
        ..block.state.into()
    }
}
