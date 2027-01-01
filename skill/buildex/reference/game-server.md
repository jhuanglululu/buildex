# A game server beside the building server

For developing a game server (an arena, a lobby, a plot game) on simc, with maps built in Buildex. The two are separate programs that share files:

- The building server is Buildex's simc server. It keeps running, and you build in it as everywhere in this skill. The owner starts it.
- The game server is your own program. It loads the published map, and you restart it as often as its code changes. Nothing that happens in the game changes the map.

Start the game server from one of simc's examples (`examples/` in the simc repository: `creative`, `survival`, `arena`, `bedwars` and others). Its `docs/plugins.md` explains blocks and saves.

## The loop

1. Build in the building server, on `main` or a worktree.
2. Name the places the code needs, and tag them: `buildex region put spawn-red --box 10 64 -4 12 66 -2 --tag spawn`, or `save_region` in a script.
3. `buildex publish maps/arena`, or with `--worktree NAME` to try a worktree before it is merged.
4. The game server reads `maps/arena` when it starts. After a change, publish again and restart it, or let it load the folder again.

Several maps go in worlds of their own: `buildex world create arena --void`, then `buildex connect --world arena` in a directory for it. `publish` writes the world that the directory is connected to. Give each map its own output folder.

## Blocks of the game's own

A map can hold the game's own blocks where they belong, instead of code that puts them there. The owner lists them in `blocks.json` in the building server's data folder and restarts it:

```json
{
  "arena:goal": {"looks_like": "minecraft:emerald_block"},
  "arena:gate": {
    "properties": {"team": ["red", "blue"]},
    "looks_like": {"team=red": "minecraft:red_concrete", "team=blue": "minecraft:blue_concrete"}
  }
}
```

`place_block(x, y, z, "arena:gate[team=blue]")` builds one in a script, and the game server loads it by the same name and properties. Its block type must list every such name in `SavedBlock::IDS`, or loading fails and names the block.

## What is published

`world.simc` holds the blocks by name and properties, with the data of signs, banners, heads, shelves and chiseled bookshelves. It has every chunk that something was built in, and the 512 × 512 blocks around the origin, whole from y -64 to 319. Beyond them there is no chunk. With a worktree it is `main` with the worktree over it.

`regions.json`, in world coordinates:

```json
{
  "world": "world",
  "branch": "main",
  "published": "2026-12-28T10:15:00Z",
  "regions": [
    {"name": "spawn-red", "box": [10, 64, -4, 12, 66, -2], "tags": ["spawn", "from_agent"], "color": "red", "description": ""}
  ]
}
```

It lists the regions as the published branch shows them, whoever made them, but no `last_change`. For a worktree that is what scripts saved on it, by plain name (`gate`, not `gate+other`), and every region of `main` whose name it does not have itself. Nothing of other worktrees is in it, so after a merge run the scripts that save regions on `main` (`--preview` is enough) before you publish `main`. Look places up by a tag of your own, so a new spawn needs no new code.

The game server only reads this folder: the next `publish` replaces both files. Save what players do somewhere else.

## Loading it

The game server's block type is an enum with a variant for vanilla's states and one for each kind of block of its own. This is a whole module, for `simc` with the feature `save`, `serde` with `derive`, and `serde_json`:

```rust
use std::error::Error;
use std::fs;
use std::path::Path;

use serde::Deserialize;
use simc::data::Properties;
use simc::nbt::Compound;
use simc::prelude::*;
use simc::proto::{LoadError, Registries};
use simc::world::{BlockBounds, SparseStore, Unconverted};

/// Every block of this server. The derive loads each saved name as the variant that lists it.
#[derive(Clone, Debug, PartialEq, Eq, Hash, simc::ClientBlock, simc::SavedBlock)]
pub enum ArenaBlock {
    Vanilla(BlockState),
    Goal(Goal),
}

/// A block of this server's own.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Goal;

impl ClientBlock for Goal {
    fn client_state(&self) -> BlockState {
        BlockState::EMERALD_BLOCK
    }
}

impl SavedBlock for Goal {
    const IDS: &'static [&'static str] = &["arena:goal"];

    fn save(&self, _: &Registries) -> (Ident, Properties, Option<Compound>) {
        let id = Ident::new(Goal::IDS[0]).expect("a valid identifier");
        (id, Properties::new(), None)
    }

    fn load(
        _: &Ident,
        _: &Properties,
        _: Option<&Compound>,
        _: &Registries,
    ) -> Result<Goal, LoadError> {
        Ok(Goal)
    }
}

#[derive(Deserialize)]
pub struct Regions {
    regions: Vec<Region>,
}

#[derive(Deserialize)]
pub struct Region {
    pub name: String,
    /// Two inclusive corners.
    #[serde(rename = "box")]
    corners: [i32; 6],
    tags: Vec<String>,
}

impl Regions {
    pub fn tagged(&self, tag: &str) -> impl Iterator<Item = &Region> {
        let has = move |region: &&Region| region.tags.iter().any(|other| other == tag);
        self.regions.iter().filter(has)
    }
}

impl Region {
    pub fn bounds(&self) -> BlockBounds {
        let [x1, y1, z1, x2, y2, z2] = self.corners;
        BlockBounds::new(BlockPos::new(x1, y1, z1), BlockPos::new(x2, y2, z2))
    }
}

/// Reads the folder that `buildex publish` wrote.
pub fn load(
    folder: &Path,
    registries: &Registries,
) -> Result<(SparseStore<ArenaBlock>, Regions), Box<dyn Error>> {
    let path = folder.join("world.simc");
    let files = simc::save::open(&[path.clone()])?;
    let header = files.metadata(&path).ok_or("it has no header")?;
    // An unknown block is an error that names it, instead of a gap in the map.
    let names = files.names(registries, Unconverted::Error)?;
    let height = header.height.ok_or("it has no blocks")?;
    let mut blocks = SparseStore::new(height);
    for position in files.chunk_positions() {
        let saved = files.chunk(position, &names)?.ok_or("a chunk is missing")?;
        blocks.insert(position, saved.chunk);
    }
    let regions = serde_json::from_slice(&fs::read(folder.join("regions.json"))?)?;
    Ok((blocks, regions))
}
```

```rust
let (registries, _) = RegistriesBuilder::vanilla().build();
let (blocks, regions) = map::load("maps/arena".as_ref(), &registries)?;
for spawn in regions.tagged("spawn") {
    println!("{} {:?}", spawn.name, spawn.bounds());
}
```

- `BlockState` has no place for a sign's text or a banner's patterns, so they load blank. To show them, give those blocks a type of your own whose `SavedBlock::load` keeps what it needs from the compound (a sign's lines are in `front_text` and `back_text`, `messages`) and whose `ClientBlock::block_entity` returns it.
- To place a block of your own that isn't in the map, put it where a region says after loading: `blocks.set(position, ArenaBlock::Goal(Goal))`, with `simc::world::ChunkStoreMut` in scope.
