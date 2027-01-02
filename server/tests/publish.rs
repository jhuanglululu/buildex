//! A published map, loaded as a game server with a block type of its own loads it.

use std::fs;
use std::path::PathBuf;

use buildex_server::block::{Block, DataKind, parse_state};
use buildex_server::custom::{self, CustomBlocks};
use buildex_server::data::Data;
use buildex_server::error::Result;
use buildex_server::protocol::{
    Answer, Blocked, Players, Reply, Site, Teleport, answer, new_id, read,
};
use buildex_server::regions::{Annotations, Target};
use buildex_server::saving::Saves;
use buildex_server::world::WORLD;
use serde_json::{Value, json};
use simc::data::Properties;
use simc::nbt::Compound;
use simc::prelude::*;
use simc::proto::{LoadError, Registries, RegistriesBuilder};
use simc::world::{BlockBounds, Cell, Layer, SparseStore, Unconverted};

/// The game server's own block, which Buildex knows only by what it looks like.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
struct Goal;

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
    ) -> std::result::Result<Goal, LoadError> {
        Ok(Goal)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, simc::ClientBlock, simc::SavedBlock)]
enum ArenaBlock {
    Vanilla(BlockState),
    Goal(Goal),
}

struct Nobody;

impl Players for Nobody {
    fn seen(&self, _: &Site) -> Vec<Value> {
        Vec::new()
    }

    fn captured(&self, _: &Site, _: BlockBounds) -> Vec<Value> {
        Vec::new()
    }

    fn rule(&mut self, _: bool, _: &[Target]) -> Vec<String> {
        Vec::new()
    }

    fn tell(
        &mut self,
        _: &Site,
        _: &str,
        _: Option<&str>,
        _: Option<Teleport>,
    ) -> Result<(Vec<String>, Option<Blocked>)> {
        Ok((Vec::new(), None))
    }
}

struct Folder(PathBuf);

impl Folder {
    fn new() -> Folder {
        let path = std::env::temp_dir().join(format!("buildex-test-{}", new_id()));
        fs::create_dir(&path).unwrap();
        Folder(path)
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn ask(site: &mut Site, op: &str, params: Value) -> Answer {
    let (_, request) = read(&json!({"id": 1, "op": op, "params": params}).to_string());
    match answer(site, &mut Nobody, request.unwrap()).unwrap() {
        Reply::Now(result) => Answer {
            result,
            frames: Vec::new(),
        },
        Reply::Later(work) => work().unwrap(),
    }
}

/// Commits blocks, with data by their indices.
fn build(site: &mut Site, branch: &str, blocks: &[([i32; 3], &str)], data: Value) {
    let states: Vec<&str> = blocks.iter().map(|(_, state)| *state).collect();
    let cells = blocks.iter().enumerate();
    let cells: Vec<[i32; 4]> = cells
        .map(|(i, ([x, y, z], _))| [*x, *y, *z, i as i32])
        .collect();
    ask(
        site,
        "commit",
        json!({
            "branch": branch, "request_id": new_id(), "kind": "run", "label": "arena.py",
            "origin": [0, 0, 0], "states": states, "cells": cells, "data": data, "reads": [],
        }),
    );
}

/// Publishes a branch and loads its map with the block type `B`.
fn load<B: SavedBlock + Clone + Eq + std::hash::Hash>(
    site: &mut Site,
    branch: &str,
    folder: &Folder,
) -> SparseStore<B> {
    let Answer { result, frames } = ask(site, "publish", json!({"branch": branch}));
    let [frame] = &frames[..] else {
        panic!("one frame, not {}", frames.len());
    };
    let path = folder.0.join(format!("{}.simc", new_id()));
    fs::write(&path, &frame[32..]).unwrap();

    let (registries, _) = RegistriesBuilder::vanilla().build();
    let files = simc::save::open(std::slice::from_ref(&path)).unwrap();
    let names = files.names(&registries, Unconverted::Error).unwrap();
    let mut store = SparseStore::new(files.metadata(&path).unwrap().height.unwrap());
    for position in files.chunk_positions() {
        let saved = files.chunk(position, &names).unwrap().unwrap();
        for section in saved.chunk.sections() {
            assert!(!section.blocks().palette().contains(&Cell::Hole));
        }
        store.insert(position, saved.chunk);
    }
    assert_eq!(result["chunks"], store.chunk_positions().count());
    store
}

#[test]
fn another_block_type_loads_what_the_branch_shows() {
    let folder = Folder::new();
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let saves = Saves::open(&folder.0, WORLD).unwrap();
    let (world, regions, _) = saves.load(registries).unwrap();
    let mut site = Site {
        world,
        regions,
        annotations: Annotations::default(),
    };

    let sign = [3, -60, 0];
    let post = [4, -60, 0];
    // In a chunk where `main` has nothing but its ground.
    let far = [1000, -60, 1000];
    let text = json!({
        "front": {"lines": ["Red", "", "", ""], "color": "red", "glowing": false},
        "back": {"lines": ["", "", "", ""], "color": "black", "glowing": false},
        "waxed": true,
    });
    let stairs = "minecraft:oak_stairs[facing=east,half=top,shape=straight,waterlogged=false]";
    let blocks = [
        (sign, "minecraft:oak_sign[rotation=4,waterlogged=false]"),
        (post, stairs),
    ];
    build(&mut site, "main", &blocks, json!({"0": text}));
    ask(&mut site, "worktree_create", json!({"name": "red"}));
    let blocks = [(far, "minecraft:red_wool"), (post, "minecraft:air")];
    build(&mut site, "red", &blocks, json!({}));

    let goal = [5, -60, 0];
    let blocks = CustomBlocks::parse(r#"{"arena:goal": {"looks_like": "minecraft:stone"}}"#);
    custom::set(blocks.unwrap());
    build(&mut site, "main", &[(goal, "arena:goal")], json!({}));

    let state = |name: &str| Some(ArenaBlock::Vanilla(parse_state(name)?));
    let at = |store: &SparseStore<ArenaBlock>, [x, y, z]: [i32; 3]| {
        store
            .get(BlockPos::new(x, y, z))
            .map(|block| block.into_owned())
    };
    let main = load::<ArenaBlock>(&mut site, "main", &folder);
    assert_eq!(at(&main, sign), state("minecraft:oak_sign[rotation=4]"));
    assert_eq!(at(&main, post), state(stairs));
    assert_eq!(at(&main, [0, -61, 0]), state("minecraft:grass_block"));
    assert_eq!(at(&main, goal), Some(ArenaBlock::Goal(Goal)));
    assert_eq!(at(&main, far), None);

    let red = load::<ArenaBlock>(&mut site, "red", &folder);
    assert_eq!(at(&red, sign), state("minecraft:oak_sign[rotation=4]"));
    assert_eq!(at(&red, post), state("minecraft:air"));
    assert_eq!(at(&red, far), state("minecraft:red_wool"));
    assert_eq!(at(&red, [1000, -61, 1000]), state("minecraft:grass_block"));

    // `BlockState` has no place for a sign's text, but the file does.
    let blocks = load::<Block>(&mut site, "red", &folder);
    let [x, y, z] = sign;
    let sign = blocks.get(BlockPos::new(x, y, z)).unwrap().into_owned();
    assert_eq!(
        Data::json(DataKind::Sign, sign.data.as_deref())["front"],
        text["front"]
    );
}

#[test]
fn only_the_regions_that_somebody_made_are_published() {
    let folder = Folder::new();
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let saves = Saves::open(&folder.0, WORLD).unwrap();
    let (world, regions, _) = saves.load(registries).unwrap();
    let mut site = Site {
        world,
        regions,
        annotations: Annotations::default(),
    };
    // It makes the region `last_change`.
    build(
        &mut site,
        "main",
        &[([0, -60, 0], "minecraft:stone")],
        json!({}),
    );
    for name in ["spawn-red", "goal"] {
        let params = json!({
            "name": name, "box": [0, -60, 0, 2, -58, 2], "tags": ["spawn"], "color": "red",
        });
        ask(&mut site, "region_put", params);
    }
    let answer = ask(&mut site, "publish", json!({"branch": "main"}));
    let region = |name: &str| {
        json!({
            "name": name, "box": [0, -60, 0, 2, -58, 2], "tags": ["spawn", "from_agent"],
            "color": "red", "description": "",
        })
    };
    assert_eq!(
        answer.result["regions"],
        json!([region("goal"), region("spawn-red")])
    );
}

#[test]
fn a_worktree_has_its_own_region_of_a_name() {
    let folder = Folder::new();
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let saves = Saves::open(&folder.0, WORLD).unwrap();
    let (world, regions, _) = saves.load(registries).unwrap();
    let mut site = Site {
        world,
        regions,
        annotations: Annotations::default(),
    };
    let (first, second) = ([0, -60, 0, 2, -58, 2], [8, -60, 8, 9, -59, 9]);
    let save = |site: &mut Site, branch: &str, regions: &[(&str, [i32; 6])]| {
        let regions = regions.iter();
        let regions: Vec<Value> = regions
            .map(|(name, bounds)| json!({"name": name, "box": bounds}))
            .collect();
        let params = json!({"script": "arena.py", "branch": branch, "regions": regions});
        ask(site, "region_save_script", params).result
    };
    let boxes = |regions: &Value| -> Vec<(String, Value)> {
        let regions = regions.as_array().unwrap().iter();
        regions
            .map(|region| {
                (
                    region["name"].as_str().unwrap().to_owned(),
                    region["box"].clone(),
                )
            })
            .collect()
    };
    let published = |site: &mut Site, branch: &str| {
        let answer = ask(site, "publish", json!({"branch": branch}));
        boxes(&answer.result["regions"])
    };
    let listed = |site: &mut Site| {
        let answer = ask(site, "region_list", json!({"limit": 100, "offset": 0}));
        boxes(&answer.result["items"])
    };
    let named = |name: &str, bounds: [i32; 6]| (name.to_owned(), json!(bounds));

    ask(&mut site, "worktree_create", json!({"name": "other"}));
    ask(&mut site, "worktree_create", json!({"name": "third"}));
    save(&mut site, "main", &[("gate", first), ("spawn", first)]);
    let saved = save(&mut site, "other", &[("gate", second), ("well", second)]);
    assert_eq!(
        saved,
        json!({"saved": ["gate+other", "well+other"], "removed": []})
    );
    assert_eq!(
        listed(&mut site),
        [
            named("gate", first),
            named("gate+other", second),
            named("spawn", first),
            named("well+other", second),
        ]
    );

    let main = [named("gate", first), named("spawn", first)];
    assert_eq!(published(&mut site, "main"), main);
    assert_eq!(published(&mut site, "third"), main);
    assert_eq!(
        published(&mut site, "other"),
        [
            named("gate", second),
            named("spawn", first),
            named("well", second)
        ]
    );

    let saved = save(&mut site, "other", &[("gate", second)]);
    assert_eq!(
        saved,
        json!({"saved": ["gate+other"], "removed": ["well+other"]})
    );
    ask(&mut site, "worktree_remove", json!({"name": "other"}));
    assert_eq!(listed(&mut site), main);
}

#[test]
fn the_agent_can_find_and_capture_a_scratch_without_seeing_its_marks_on_main() {
    let folder = Folder::new();
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let saves = Saves::open(&folder.0, WORLD).unwrap();
    let (world, regions, _) = saves.load(registries).unwrap();
    let mut site = Site {
        world,
        regions,
        annotations: Annotations::default(),
    };
    let name = site.world.open_scratch("main").unwrap();
    let mut marks = simc::world::Patch::new();
    marks.set(BlockPos::new(0, 16, 0), Block::from(BlockState::GOLD_BLOCK));
    site.world.change(&name, marks).unwrap();
    let list = ask(&mut site, "worktree_list", json!({})).result;
    let scratch = &list["items"][0];
    assert_eq!(scratch["scratch_of"], "main");
    let mut capture = |branch: &str| {
        ask(
            &mut site,
            "capture",
            json!({
                "branch": branch, "box": [0,16,0,0,16,0], "have": []
            }),
        )
        .result
    };
    let marks = capture(scratch["name"].as_str().unwrap());
    let source = capture("main");
    assert!(marks["states"].get("minecraft:gold_block").is_some());
    assert!(source["states"].get("minecraft:gold_block").is_none());
    assert_ne!(marks["sections"], source["sections"]);
}

#[test]
fn scratch_reviews_match_the_source_and_ignore_untouched_parent_cells() {
    let folder = Folder::new();
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let (world, regions, _) = Saves::open(&folder.0, WORLD)
        .unwrap()
        .load(registries)
        .unwrap();
    let mut site = Site {
        world,
        regions,
        annotations: Annotations::default(),
    };
    site.world.create_worktree("roof").unwrap();
    let pos = |x| BlockPos::new(x, 10, 0);
    let change = |site: &mut Site, name: &str, steps: &[(i32, BlockState)]| {
        let mut patch = simc::world::Patch::new();
        for &(x, state) in steps {
            patch.set(pos(x), Block::from(state));
        }
        site.world.change(name, patch).unwrap();
    };
    let stone = BlockState::STONE;
    let glass = BlockState::GLASS;
    change(&mut site, "roof", &[(0, stone), (1, stone), (2, stone)]);
    let name = site.world.open_scratch("roof").unwrap();
    change(&mut site, "roof", &[(0, glass)]);
    change(
        &mut site,
        &name,
        &[(1, glass), (2, BlockState::AIR), (3, glass), (90, glass)],
    );
    let diff = ask(
        &mut site,
        "worktree_diff",
        json!({"name":name,"page":2,"limit":1}),
    )
    .result;
    assert_eq!(diff["source"], "roof");
    assert_eq!(diff["total"], 4);
    assert_eq!(diff["box"], json!([1, 10, 0, 90, 10, 0]));
    assert_eq!(
        diff["items"],
        json!([{"at":[2,10,0],"before":"minecraft:stone","after":"minecraft:air"}])
    );
    let summary = ask(
        &mut site,
        "worktree_diff",
        json!({"name":name,"summary":true}),
    )
    .result;
    assert_eq!(
        summary["summary"][0],
        json!({"before":"minecraft:air","after":"minecraft:glass","count":2})
    );
    let mut cursor = Value::Null;
    let mut coordinates = Vec::new();
    loop {
        let batch = ask(
            &mut site,
            "worktree_diff",
            json!({"name":name,"cursor":cursor,"limit":2}),
        )
        .result;
        coordinates.extend(
            batch["items"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| v["at"][0].as_i64().unwrap()),
        );
        cursor = batch["next"].clone();
        if cursor.is_null() {
            break;
        }
        assert!(coordinates.len() <= 4);
    }
    assert_eq!(coordinates, [1, 2, 3, 90]);
    let mut nearby = site.world.nearby_changes(&name, pos(2)).unwrap();
    nearby.sort_by_key(|(p, _)| p.x);
    assert_eq!(
        nearby,
        vec![(pos(1), "yellow"), (pos(2), "red"), (pos(3), "lime")]
    );
    let id = site
        .world
        .feedback
        .add("Player", &name, [1, 10, 0, 2, 10, 0], "raise roof")
        .unwrap();
    site.world.remove_worktree(&name, true).unwrap();
    let feedback = ask(&mut site, "feedback_list", json!({})).result;
    assert_eq!(feedback["items"][0]["branch"], name);
    assert_eq!(feedback["items"][0]["detached"], true);
    let resolved = ask(&mut site, "feedback_resolve", json!({"id":id})).result;
    assert_eq!(resolved["resolved"]["message"], "raise roof");
    assert_eq!(
        ask(&mut site, "feedback_list", json!({})).result["total"],
        0
    );
}
