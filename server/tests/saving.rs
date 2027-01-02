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

#[test]
fn a_scratch_reopens_over_its_original_worktree() {
    let folder =
        Folder(std::env::temp_dir().join(format!("buildex-scratch-{}", std::process::id())));
    let data = &folder.0;
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let mut world = World::new(WORLD, Kind::Flat, registries.clone());
    world.create_worktree("build").unwrap();
    let at = BlockPos::new(24, 10, 30);
    let set = |world: &mut World, name: &str, state: BlockState| {
        let mut patch = Patch::new();
        patch.set(at, Block::from(state));
        world.change(name, patch).unwrap();
    };
    set(&mut world, "build", BlockState::STONE);
    let name = world.open_scratch("build").unwrap();
    set(&mut world, &name, BlockState::GLASS);
    let message = world
        .feedback
        .add("Player", &name, [24, 10, 30, 24, 10, 30], "use glass")
        .unwrap();
    let site = Site {
        world,
        regions: Regions::default(),
        annotations: Default::default(),
    };
    let writer = Writer::new(data.clone(), Vec::new(), Records::create(data).unwrap());
    writer
        .finish([(&site, &AllRules::new())].into_iter())
        .unwrap();
    let (mut loaded, _) = load_all(data, &registries).unwrap();
    let world = &mut loaded[0].0;
    assert_eq!(world.open_scratch("build").unwrap(), name);
    let feedback = world.feedback.resolve(message).unwrap();
    assert_eq!(feedback.message, "use glass");
    assert_eq!(feedback.branch, name);
    assert!(
        world
            .feedback
            .add("Player", &name, feedback.bounds, "more")
            .unwrap()
            > message
    );
    let (parent, changes) = world.scratch_patch(&name).unwrap();
    assert_eq!(parent, "build");
    assert_eq!(changes.get(at).unwrap().state, BlockState::GLASS);
    assert_eq!(
        world.view("build").unwrap().peek(at).unwrap().state,
        BlockState::STONE
    );
}

#[test]
fn legacy_marks_move_off_main_but_later_script_edits_stay() {
    use buildex_server::{saving::COMPRESSION, world::height};
    use simc::save::{snapshot_patch, write};
    let folder =
        Folder(std::env::temp_dir().join(format!("buildex-old-marks-{}", std::process::id())));
    let data = &folder.0;
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let mut world = World::new(WORLD, Kind::Flat, registries.clone());
    let mark = BlockPos::new(5, 16, 0);
    let script = BlockPos::new(6, 16, 0);
    let mut left = Patch::new();
    left.set(mark, BlockState::STONE.into());
    left.set(script, BlockState::STONE.into());
    let (before, _) = world.change(MAIN, left.clone()).unwrap();
    let mut later = Patch::new();
    later.set(script, BlockState::GLASS.into());
    world.change(MAIN, later).unwrap();
    let site = Site {
        world,
        regions: Regions::default(),
        annotations: Default::default(),
    };
    let writer = Writer::new(data.clone(), Vec::new(), Records::create(data).unwrap());
    writer
        .finish([(&site, &AllRules::new())].into_iter())
        .unwrap();

    let dir = std::fs::read_dir(data.join("saves"))
        .unwrap()
        .map(|e| e.unwrap().path())
        .find(|dir| dir.join("state.json").exists())
        .unwrap();
    let path = dir.join("state.json");
    let mut state: Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    state["scratches"] = json!([MAIN]);
    std::fs::write(path, state.to_string()).unwrap();
    for (name, patch) in [
        ("shown", before.shown),
        ("layer", before.layer),
        ("base", before.base),
        ("left", left),
    ] {
        let encoded = snapshot_patch(&patch, height())
            .encode(&registries, COMPRESSION)
            .unwrap();
        write(&dir.join(format!("scratch-{name}-main.simc")), &encoded).unwrap();
    }
    let (mut loaded, _) = load_all(data, &registries).unwrap();
    let world = &mut loaded[0].0;
    assert_eq!(world.main.peek(mark).unwrap().state, BlockState::AIR);
    assert_eq!(world.main.peek(script).unwrap().state, BlockState::GLASS);
    let scratch = world.open_scratch(MAIN).unwrap();
    let view = world.view(&scratch).unwrap();
    assert_eq!(view.peek(mark).unwrap().state, BlockState::STONE);
    assert_eq!(view.peek(script).unwrap().state, BlockState::GLASS);
}
