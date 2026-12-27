//! Where worlds are saved, and what comes back of them.

use std::path::PathBuf;

use buildex_server::block::Block;
use buildex_server::flat::Kind;
use buildex_server::memory::Records;
use buildex_server::protocol::Site;
use buildex_server::regions::Regions;
use buildex_server::saving::{AllRules, Writer, load_all};
use buildex_server::world::{MAIN, WORLD, World};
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
