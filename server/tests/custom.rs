//! Custom blocks: what their file may say, and what turning and replacing make of them.

use std::sync::Once;

use buildex_server::block::{Block, parse_state};
use buildex_server::custom::{CustomBlocks, set};
use buildex_server::turn::Turn;
use simc::data::Direction;

const FILE: &str = r#"{
  "rpg:machine": {
    "properties": {
      "facing": ["north", "east", "south", "west"],
      "charge": ["0", "1", "2"],
      "broken": ["false", "true"]
    },
    "looks_like": {
      "broken=true": "minecraft:cobblestone",
      "facing=north": "minecraft:furnace[facing=north]",
      "facing=east": "minecraft:furnace[facing=east]",
      "facing=south,charge=2": "minecraft:furnace[facing=south,lit=true]",
      "facing=south": "minecraft:furnace[facing=south]",
      "facing=west": "minecraft:stone"
    }
  },
  "better_ores:jade_ore": {"looks_like": "minecraft:emerald_ore"}
}"#;

fn block(name: &str) -> Block {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| set(CustomBlocks::parse(FILE).expect("the file is right")));
    Block::parse(name).unwrap_or_else(|| panic!("{name} is a block"))
}

#[test]
fn a_state_has_its_defaults_and_the_first_look_that_matches() {
    for (given, name, look) in [
        (
            "better_ores:jade_ore",
            "better_ores:jade_ore",
            "minecraft:emerald_ore",
        ),
        (
            "rpg:machine",
            "rpg:machine[broken=false,charge=0,facing=north]",
            "minecraft:furnace[facing=north,lit=false]",
        ),
        (
            "rpg:machine[facing=south,charge=2]",
            "rpg:machine[broken=false,charge=2,facing=south]",
            "minecraft:furnace[facing=south,lit=true]",
        ),
        (
            "rpg:machine[facing=south,broken=true]",
            "rpg:machine[broken=true,charge=0,facing=south]",
            "minecraft:cobblestone",
        ),
    ] {
        let block = block(given);
        assert_eq!(block.name(), name);
        assert_eq!(Some(block.state), parse_state(look), "the look of {given}");
    }
    for wrong in [
        "rpg:machine[facing=up]",
        "rpg:machine[lit=true]",
        "rpg:lamp",
    ] {
        assert_eq!(Block::parse(wrong), None, "{wrong}");
    }
}

#[test]
fn a_turned_block_keeps_what_its_look_does_not_show() {
    let turned = |turn: Turn, name: &str| turn.block(block(name)).name();
    assert_eq!(
        turned(Turn::rotate(1), "rpg:machine[facing=north,charge=1]"),
        "rpg:machine[broken=false,charge=1,facing=east]"
    );
    // No state looks like a furnace to the west.
    assert_eq!(
        turned(
            Turn::flip(Direction::East),
            "rpg:machine[facing=east,charge=1]"
        ),
        "rpg:machine[broken=false,charge=1,facing=east]"
    );
}

#[test]
fn a_custom_block_is_not_what_it_looks_like() {
    let (own, vanilla) = (
        block("better_ores:jade_ore"),
        block("minecraft:emerald_ore"),
    );
    assert_eq!(own.state, vanilla.state);
    assert_ne!(own, vanilla);
    assert!(!own.is_same_kind(&vanilla));
}

#[test]
fn a_mistake_names_the_block_and_the_fix() {
    for (file, name, fix) in [
        (
            r#"{"jade": {"looks_like": "minecraft:stone"}}"#,
            "jade",
            "namespace",
        ),
        (
            r#"{"minecraft:jade": {"looks_like": "minecraft:stone"}}"#,
            "minecraft:jade",
            "namespace",
        ),
        (r#"{"a:b": {}}"#, "a:b", "looks_like"),
        (
            r#"{"a:b": {"looks_like": "minecraft:jade"}}"#,
            "a:b",
            "minecraft:jade",
        ),
        (
            r#"{"a:b": {"look_like": "minecraft:stone", "looks_like": "minecraft:stone"}}"#,
            "a:b",
            "look_like",
        ),
        (
            r#"{"a:b": {"looks_like": "minecraft:stone"}, "a:b": {"looks_like": "minecraft:dirt"}}"#,
            "a:b",
            "twice",
        ),
        (
            r#"{"a:b": {"properties": {"lit": ["no", "yes"]}, "looks_like": {"lit=no": "minecraft:stone"}}}"#,
            "a:b",
            "lit=yes",
        ),
        (
            r#"{"a:b": {"properties": {"lit": ["no"]}, "looks_like": {"lit=maybe": "minecraft:stone"}}}"#,
            "a:b",
            "lit=maybe",
        ),
        (
            r#"{"a:b": {"properties": {"lit": []}, "looks_like": "minecraft:stone"}}"#,
            "a:b",
            "lit has no values",
        ),
    ] {
        let problem = CustomBlocks::parse(file).expect_err(file);
        assert!(problem.starts_with(&format!("{name}: ")), "{problem}");
        assert!(problem.contains(fix), "{problem}");
    }
}

#[test]
fn rotating_a_clipboard_needs_only_the_final_custom_state() {
    use buildex_server::edit::{Command, From, Place, Session};
    use buildex_server::flat::Kind;
    use buildex_server::world::{MAIN, WORLD, World};
    use simc::data::BlockPos;
    use simc::proto::RegistriesBuilder;
    use simc::world::Layer;

    let (registries, _) = RegistriesBuilder::vanilla().build();
    let mut world = World::new(WORLD, Kind::Flat, registries);
    let mut session = Session::default();
    let from = From {
        at: BlockPos::new(20, 10, 20),
        facing: Direction::North,
    };
    session.selection.corners = [Some(BlockPos::new(22, 10, 21)); 2];
    // South can turn to east, but there is no west-facing furnace for the first clockwise step.
    for command in [
        Command::Set(block("rpg:machine[facing=south,charge=1]")),
        Command::Copy(None),
        Command::Rotate(-1),
        Command::Paste {
            mask: None,
            select: false,
        },
    ] {
        session
            .run(
                command,
                &from,
                Place {
                    world: &mut world,
                    branch: MAIN,
                },
            )
            .unwrap();
    }
    let pasted = world.main.peek(BlockPos::new(21, 10, 18)).unwrap();
    assert_eq!(
        pasted.name(),
        "rpg:machine[broken=false,charge=1,facing=east]"
    );
}
