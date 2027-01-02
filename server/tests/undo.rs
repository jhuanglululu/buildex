//! Axiom's shortcuts, WorldEdit commands and worktree switches in one player's session.
use buildex_server::{
    axiom::{Drawn, KEEP, Section},
    edit::{
        Command::{self, *},
        Drew, From, Place, Session,
    },
    flat::Kind,
    world::{MAIN, World},
};
use simc::{
    data::{BlockPos, BlockState, Direction},
    proto::RegistriesBuilder,
    world::{BlockContainer, Layer, Patch},
};
use uuid::Uuid;
const AIR: BlockState = BlockState::AIR;
const DIRT: BlockState = BlockState::DIRT;
const STONE: BlockState = BlockState::STONE;

struct Player {
    session: Session,
    world: World,
}

impl Player {
    fn new() -> Self {
        let (registries, _) = RegistriesBuilder::vanilla().build();
        let mut world = World::new("world", Kind::Flat, registries);
        world.create_worktree("wall").unwrap();
        Self {
            session: Session::default(),
            world,
        }
    }

    fn at(&self, branch: &str, x: i32) -> BlockState {
        self.world
            .view(branch)
            .unwrap()
            .peek(BlockPos::new(x, 16, 0))
            .unwrap()
            .state
    }

    fn draw(&mut self, branch: &str, id: u128, x: i32, state: BlockState) -> Drew {
        let at = BlockPos::new(x, 16, 0);
        let mut states = BlockContainer::new(KEEP);
        states.set((x % 16) as usize, state);
        let drawn = Drawn {
            world: "minecraft:overworld".into(),
            operation: Uuid::from_u128(id),
            sections: vec![Section {
                at: at.section(),
                states,
                data: vec![],
            }],
        };
        let mut patch = Patch::new();
        patch.set(at, state.into());
        self.session
            .draw(
                patch,
                &drawn,
                Place {
                    world: &mut self.world,
                    branch,
                },
            )
            .unwrap()
    }

    fn run(&mut self, branch: &str, cmd: Command) -> Result<String, String> {
        let at = BlockPos::new(0, 16, 0);
        self.session.selection.corners = [Some(at); 2];
        self.session.run(
            cmd,
            &From {
                at,
                facing: Direction::North,
            },
            Place {
                world: &mut self.world,
                branch,
            },
        )
    }
}

#[test]
fn command_history_skips_axiom_and_keeps_its_redo() {
    let mut p = Player::new();
    p.run(MAIN, Set(STONE.into())).unwrap();
    p.draw(MAIN, 1, 16, STONE);
    p.run(MAIN, Undo(1)).unwrap();
    assert_eq!((p.at(MAIN, 0), p.at(MAIN, 16)), (AIR, STONE));
    assert!(p.run(MAIN, Undo(1)).is_err());
    p.draw(MAIN, 2, 16, DIRT);
    p.run(MAIN, Redo(1)).unwrap();
    assert_eq!((p.at(MAIN, 0), p.at(MAIN, 16)), (STONE, DIRT));
}

#[test]
fn cross_branch_redo_is_held_even_when_the_view_already_matches() {
    let mut p = Player::new();
    p.draw("wall", 1, 0, STONE);
    p.draw("wall", 2, 0, AIR);
    p.run(MAIN, Set(STONE.into())).unwrap();
    assert!(matches!(p.draw(MAIN, 3, 0, STONE), Drew::Held(_)));
}

fn confirmation(outcome: Drew) -> Command {
    let Drew::Held(Some((_, token))) = outcome else {
        panic!("expected confirmation")
    };
    ApplyHeld(token.to_string())
}

#[test]
fn one_confirmation_for_all_buffers_only_changes_the_original_worktree() {
    let mut p = Player::new();
    p.draw("wall", 1, 0, STONE);
    p.draw("wall", 1, 0, DIRT);
    p.draw("wall", 1, 16, STONE);
    assert!(matches!(p.draw(MAIN, 2, 16, AIR), Drew::Held(None)));
    let undo = confirmation(p.draw(MAIN, 2, 0, AIR));
    assert_eq!(p.at("wall", 0), DIRT);
    assert!(p.run("wall", undo.clone()).is_err());
    p.run(MAIN, undo.clone()).unwrap();
    assert!(p.run(MAIN, undo).is_err());
    assert_eq!((p.at("wall", 0), p.at("wall", 16)), (AIR, AIR));
    assert_eq!(p.world.worktree("wall").unwrap().size(), 0);
    assert!(matches!(p.draw(MAIN, 3, 0, DIRT), Drew::Held(None)));
    let redo = confirmation(p.draw(MAIN, 3, 16, STONE));
    p.run(MAIN, redo).unwrap();
    assert_eq!((p.at("wall", 0), p.at("wall", 16)), (DIRT, STONE));
    assert_eq!((p.at(MAIN, 0), p.at(MAIN, 16)), (AIR, AIR));
    assert!(p.run("wall", Undo(1)).is_err());
    assert!(p.run(MAIN, Undo(1)).is_err());
}

#[test]
fn another_players_change_stops_a_pending_undo() {
    let mut p = Player::new();
    p.draw("wall", 1, 0, STONE);
    let undo = confirmation(p.draw(MAIN, 2, 0, AIR));
    let mut patch = Patch::new();
    patch.set(BlockPos::new(0, 16, 0), DIRT.into());
    p.world.change("wall", patch).unwrap();
    assert!(p.run(MAIN, undo).is_err());
    assert_eq!(p.at("wall", 0), DIRT);
}

#[test]
fn removal_does_not_redirect_history_to_a_replacement_or_to_main() {
    let mut p = Player::new();
    p.draw("wall", 1, 0, STONE);
    let undo = confirmation(p.draw(MAIN, 2, 0, AIR));
    p.world.remove_worktree("wall", true).unwrap();
    p.session.branch_removed("wall");
    p.world.create_worktree("wall").unwrap();
    p.run("wall", Set(STONE.into())).unwrap();
    assert!(p.run(MAIN, undo).is_err());
    assert!(matches!(p.draw(MAIN, 3, 0, STONE), Drew::Refused(_)));
    assert!(matches!(p.draw("wall", 4, 0, AIR), Drew::Refused(_)));
    assert_eq!((p.at("wall", 0), p.at(MAIN, 0)), (STONE, AIR));
}

#[test]
fn matching_undos_follow_client_order_even_if_the_first_prompt_is_ignored() {
    let mut p = Player::new();
    p.draw("wall", 1, 0, STONE);
    p.draw(MAIN, 2, 0, DIRT);
    // Both edits used to show air. The last was on main.
    let expired = confirmation(p.draw("wall", 3, 0, AIR));
    assert_eq!(p.at("wall", 0), STONE);
    assert!(matches!(p.draw("wall", 4, 0, AIR), Drew::Written(true)));
    assert!(p.run("wall", expired).is_err());
    assert_eq!(p.at(MAIN, 0), DIRT);
}

#[test]
fn overlapping_command_and_axiom_edits_can_each_be_reversed() {
    let mut p = Player::new();
    p.draw(MAIN, 1, 0, STONE);
    p.run(MAIN, Set(DIRT.into())).unwrap();
    p.draw(MAIN, 2, 0, AIR);
    assert_eq!(p.at(MAIN, 0), AIR);
    p.run(MAIN, Undo(1)).unwrap();
    assert_eq!(p.at(MAIN, 0), STONE);
    p.draw(MAIN, 3, 0, STONE);
    p.run(MAIN, Redo(1)).unwrap();
    assert_eq!(p.at(MAIN, 0), DIRT);
}

#[test]
fn scratch_is_a_separate_worktree_and_discard_protects_the_source() {
    let mut p = Player::new();
    p.world.create_worktree("scratch").unwrap();
    let name = p.world.open_scratch(MAIN).unwrap();
    assert_ne!(name, "scratch");
    assert_eq!(name, p.world.open_scratch(MAIN).unwrap());
    p.draw(&name, 1, 0, STONE);
    p.run(&name, Set(DIRT.into())).unwrap();
    assert_eq!((p.at(MAIN, 0), p.at(&name, 0)), (AIR, DIRT));
    assert!(p.run(MAIN, Undo(1)).is_err());
    p.run(&name, Undo(1)).unwrap();
    assert_eq!(p.at(&name, 0), STONE);
    assert!(p.world.merge(&name, "merge".into()).is_err());
    p.world.remove_worktree(&name, true).unwrap();
    p.session.branch_removed(&name);
    p.run(MAIN, Set(DIRT.into())).unwrap();
    assert!(matches!(p.draw(MAIN, 2, 0, AIR), Drew::Refused(_)));
    assert_eq!(p.at(MAIN, 0), DIRT);
}

#[test]
fn applying_a_scratch_is_one_undo_on_its_source_worktree() {
    let mut p = Player::new();
    p.run("wall", Set(STONE.into())).unwrap();
    let scratch = p.world.open_scratch("wall").unwrap();
    assert_eq!(p.at(&scratch, 0), STONE);
    assert!(p.world.remove_worktree("wall", true).is_err());
    assert!(p.run(&scratch, Undo(1)).is_err());
    p.run(&scratch, Set(DIRT.into())).unwrap();
    p.draw(&scratch, 1, 16, STONE);
    assert_eq!(p.session.apply_scratch(&mut p.world, &scratch).unwrap(), 2);
    p.session.branch_removed(&scratch);
    assert!(!p.world.worktrees.contains_key(&scratch));
    assert_eq!((p.at("wall", 0), p.at("wall", 16)), (DIRT, STONE));
    assert_eq!((p.at(MAIN, 0), p.at(MAIN, 16)), (AIR, AIR));
    p.run("wall", Undo(1)).unwrap();
    assert_eq!((p.at("wall", 0), p.at("wall", 16)), (STONE, AIR));
    p.run("wall", Redo(1)).unwrap();
    assert_eq!((p.at("wall", 0), p.at("wall", 16)), (DIRT, STONE));
}

#[test]
fn scratch_apply_stops_before_writing_anything_on_conflict() {
    let mut p = Player::new();
    let scratch = p.world.open_scratch(MAIN).unwrap();
    p.draw(&scratch, 1, 16, STONE);
    p.draw(&scratch, 1, 0, STONE);
    p.run(MAIN, Set(DIRT.into())).unwrap();
    assert_eq!(
        p.session
            .apply_scratch(&mut p.world, &scratch)
            .unwrap_err()
            .code,
        "scratch_conflict"
    );
    assert_eq!((p.at(MAIN, 0), p.at(MAIN, 16)), (DIRT, AIR));
    assert_eq!((p.at(&scratch, 0), p.at(&scratch, 16)), (STONE, STONE));
}

#[test]
fn one_brush_stroke_cannot_continue_onto_a_different_branch() {
    let mut p = Player::new();
    p.draw("wall", 1, 0, STONE);
    assert!(matches!(p.draw(MAIN, 1, 16, DIRT), Drew::Refused(_)));
    assert_eq!(p.at(MAIN, 16), AIR);
}
