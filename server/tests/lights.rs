//! The light that is kept through edits, held against light from nothing.

use buildex_server::block::Block;
use buildex_server::flat::FlatStore;
use buildex_server::history::History;
use buildex_server::lights::Lights;
use buildex_server::world::{MAIN, World};
use simc::data::{BiomeId, BlockPos, BlockState, ChunkPos};
use simc::light::LightEngine;
use simc::proto::{Dimension, RegistriesBuilder};
use simc::sync::ChunkEncoder;
use simc::world::{ChangeLog, ChunkBounds, Patch, Tracked, TrackedLayer, WorldHeight};

const TREE: &str = "tree";

fn chunks() -> impl Iterator<Item = ChunkPos> {
    ChunkBounds::new(ChunkPos::new(-5, -5), ChunkPos::new(4, 4)).positions()
}

struct Scene {
    world: World,
    lights: Lights,
    fresh: LightEngine,
    seed: u32,
}

impl Scene {
    fn new() -> Scene {
        let (registries, _) = RegistriesBuilder::vanilla().build();
        let dimension = Dimension::overworld();
        let fresh = LightEngine::new(&dimension, &registries).unwrap();
        let encoder =
            ChunkEncoder::lit(&dimension, &registries, BiomeId::PLAINS, fresh.clone()).unwrap();
        let height = WorldHeight::new(-64, 384).unwrap();
        let world = World {
            registries,
            main: Tracked::new(FlatStore::new(height)),
            history: History::default(),
            worktrees: Default::default(),
            removed: Vec::new(),
            scratches: Default::default(),
            time: 0,
            last_checkpoint: 0,
        };
        Scene {
            world,
            lights: Lights::new(encoder),
            fresh,
            seed: 1,
        }
    }

    fn next(&mut self, below: i32) -> i32 {
        self.seed ^= self.seed << 13;
        self.seed ^= self.seed >> 17;
        self.seed ^= self.seed << 5;
        (self.seed % below as u32) as i32
    }

    /// Fills a box of up to `side` blocks a side somewhere over the ground.
    fn fill(&mut self, branch: &str, side: i32) {
        let blocks = [
            BlockState::STONE,
            BlockState::AIR,
            BlockState::GLOWSTONE,
            BlockState::GLASS,
            BlockState::OAK_LEAVES,
        ];
        let block = blocks[self.next(5) as usize];
        let low = [self.next(100) - 60, self.next(60) - 62, self.next(100) - 60];
        let size = [(); 3].map(|()| 1 + self.next(side));
        let mut patch = Patch::new();
        for x in 0..size[0] {
            for y in 0..size[1] {
                for z in 0..size[2] {
                    let at = BlockPos::new(low[0] + x, low[1] + y, low[2] + z);
                    patch.set(at, block.into());
                }
            }
        }
        self.world.change(branch, patch).unwrap();
    }

    /// Relights what is seen, as the game does each tick.
    fn relight(&mut self) {
        let main = self.world.main.take_changes();
        let mut layers = simc::world::World::new(Block::AIR, BiomeId::PLAINS);
        let mut logs = vec![(MAIN, main.clone())];
        if let Some(tree) = self.world.worktrees.get_mut(TREE) {
            let own = tree.layer.take_changes();
            layers = layers.with_log(&self.world.main, main);
            layers = layers.with_log(&self.world.worktrees[TREE].layer, own);
            logs.push((TREE, layers.take_changes()));
        }
        for (branch, log) in logs {
            let _ = self.lights.relight(&self.world, branch, &log);
        }
    }

    fn check(&self, branch: &str, when: &str) {
        let view = self.world.view(branch).unwrap();
        let kept = self.lights.encoder(branch).light();
        for (chunk, light) in self.fresh.light_chunks(&view, chunks()) {
            assert!(
                kept.chunk(chunk) == Some(&light),
                "{branch} {chunk:?} {when}"
            );
        }
    }
}

#[test]
fn light_stays_that_of_the_blocks() {
    let mut scene = Scene::new();
    scene.fill(MAIN, 40);
    scene.relight();
    let nothing = ChangeLog::new();
    let _ = (scene.lights).enter(&scene.world, (MAIN, MAIN), &nothing, chunks());
    scene.world.create_worktree(TREE).unwrap();
    for side in [4, 30, 60] {
        scene.fill(TREE, side);
    }
    scene.relight();
    let differs = ChangeLog::from(&scene.world.worktrees[TREE].as_patch());
    let _ = (scene.lights).enter(&scene.world, (MAIN, TREE), &differs, chunks());
    scene.check(TREE, "entered");
    // Small edits are followed and large ones lit anew, on `main` also under the worktree.
    for round in 0..24 {
        let side = [3, 12, 60][round % 3];
        scene.fill([MAIN, TREE][round / 3 % 2], side);
        scene.relight();
        scene.check(MAIN, &format!("after round {round}"));
        scene.check(TREE, &format!("after round {round}"));
    }
}
