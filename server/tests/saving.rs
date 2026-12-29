//! Where worlds are saved, and what comes back of them.

use std::path::PathBuf;

use buildex_server::block::Block;
use buildex_server::flat::Kind;
use buildex_server::memory::Records;
use buildex_server::protocol::Site;
use buildex_server::regions::{Regions, Target};
use buildex_server::saving::{AllRules, Writer, load_all};
use buildex_server::world::{MAIN, WORLD, World};
use serde_json::{Value, json};
use simc::data::{BlockPos, BlockState};
use simc::proto::RegistriesBuilder;
use simc::world::{Layer, Patch};

/// A folder that is gone after the test.
struct Folder(PathBuf);

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[test]
fn worlds_come_back_from_folders_of_their_own() {
    let folder =
        Folder(std::env::temp_dir().join(format!("buildex-saving-{}", std::process::id())));
    let data = &folder.0;
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let build = |name: &str, kind: Kind, block: BlockState| {
        let mut world = World::new(name, kind, registries.clone());
        let mut patch = Patch::new();
        patch.set(BlockPos::new(100, 5, 100), Block::from(block));
        world.change(MAIN, patch).unwrap();
        Site {
            world,
            regions: Regions::default(),
            annotations: Default::default(),
        }
    };
    let sites = [
        build(WORLD, Kind::Flat, BlockState::STONE),
        build("sky", Kind::Void, BlockState::GLASS),
    ];
    let rules = AllRules::new();
    let writer = Writer::new(data.clone(), Vec::new(), Records::create(data).unwrap());
    writer
        .finish(sites.iter().map(|site| (site, &rules)))
        .unwrap();
    // A crash right after a world was made leaves a folder without a save.
    std::fs::create_dir_all(data.join("worlds/half/saves")).unwrap();

    assert!(data.join("saves").is_dir() && data.join("worlds/sky/saves").is_dir());
    let (loaded, _) = load_all(data, &registries).unwrap();
    let state = |world: &World, x, y, z| world.main.peek(BlockPos::new(x, y, z)).unwrap().state;
    let found = loaded.iter().map(|(world, ..)| {
        let (built, ground) = (state(world, 100, 5, 100), state(world, 100, -61, 100));
        (world.name.as_str(), world.kind(), built, ground)
    });
    assert_eq!(
        found.collect::<Vec<_>>(),
        [
            ("sky", Kind::Void, BlockState::GLASS, BlockState::AIR),
            (
                WORLD,
                Kind::Flat,
                BlockState::STONE,
                BlockState::GRASS_BLOCK
            ),
        ]
    );
}

#[test]
fn a_region_that_an_earlier_version_saved_on_a_worktree_gets_its_full_name() {
    let folder =
        Folder(std::env::temp_dir().join(format!("buildex-regions-{}", std::process::id())));
    let data = &folder.0;
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let site = Site {
        world: World::new(WORLD, Kind::Flat, registries.clone()),
        regions: Regions::default(),
        annotations: Default::default(),
    };
    let rules = AllRules::new();
    let writer = Writer::new(data.clone(), Vec::new(), Records::create(data).unwrap());
    writer.finish([(&site, &rules)].into_iter()).unwrap();

    let region = |name: &str, source: Value| {
        json!({
            "name": name, "bounds": [0, 0, 0, 1, 1, 1], "tags": [], "color": null,
            "description": "", "expires": null, "source": source,
        })
    };
    let script = |branch: &str| json!({"Script": {"script": "a.py", "branch": branch}});
    let saves = std::fs::read_dir(data.join("saves")).unwrap();
    let mut states = saves.map(|save| save.unwrap().path().join("state.json"));
    let path = states.find(|path| path.exists()).unwrap();
    let mut state: Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    state["regions"] = json!({"stored": {
        "gate": region("gate", script("other")),
        "spawn": region("spawn", script("main")),
        "well": region("well", json!("Player")),
    }});
    std::fs::write(&path, state.to_string()).unwrap();

    let (loaded, _) = load_all(data, &registries).unwrap();
    let (world, regions, _) = &loaded[0];
    let listed = regions.list(world);
    let names: Vec<&str> = listed.iter().map(|region| region.name.as_str()).collect();
    assert_eq!(names, ["gate+other", "spawn", "well"]);
    let gate = Target::Name("gate+other".into());
    assert_eq!(regions.find(world, &[gate]).unwrap().len(), 1);
}
