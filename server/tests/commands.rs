//! What players type about regions with a `:` in their names and tags.

use std::sync::Arc;

use buildex_server::commands::{Command, Dispatcher, Names, Region, Source, dispatcher};
use buildex_server::flat::Kind;
use buildex_server::protocol::Site;
use buildex_server::regions::{Draft, Regions, Source as Maker, Target};
use buildex_server::world::World;
use simc::data::{Rotation, Vec3};
use simc::proto::RegistriesBuilder;

struct Typing {
    commands: Dispatcher,
    source: Source,
}

impl Typing {
    /// In a world with the region `rpg:gate`, tagged `rpg:door`, by a player and on a worktree.
    fn new() -> Typing {
        let (registries, _) = RegistriesBuilder::vanilla().build();
        let mut regions = Regions::default();
        let draft = Draft {
            name: "rpg:gate".into(),
            bounds: [0, 0, 0, 1, 1, 1],
            tags: Some(vec!["rpg:door".into()]),
            color: None,
            description: None,
        };
        let well = Draft {
            name: "well".into(),
            ..draft.clone()
        };
        regions.put(draft, None, Maker::Player).unwrap();
        regions.save_script("a.py", "other", vec![well]).unwrap();
        let site = Site {
            world: World::new("world", Kind::Flat, registries.clone()),
            regions,
            annotations: Default::default(),
        };
        Typing {
            commands: dispatcher(&registries),
            source: Source {
                at: Vec3::new(0.0, 0.0, 0.0),
                rotation: Rotation::default(),
                names: Arc::new(Names::new(&site, &[])),
            },
        }
    }

    fn run(&self, line: &str) -> Region {
        let parsed = self.commands.parse(line, self.source.clone());
        let ran = self.commands.execute(&parsed);
        let ran = ran.unwrap_or_else(|error| panic!("{line}: {error}"));
        match ran.iter().next() {
            Some(Command::Region(region)) => region.clone(),
            _ => panic!("{line} is about a region"),
        }
    }

    /// The lines after each suggestion for the end of `line`.
    fn suggested(&self, line: &str) -> Vec<String> {
        let parsed = self.commands.parse(line, self.source.clone());
        let suggestions = self.commands.completion_suggestions(&parsed);
        let all = suggestions.list().iter();
        all.map(|suggestion| suggestion.apply(line)).collect()
    }
}

#[test]
fn a_name_with_a_colon_can_be_typed_and_suggested() {
    let typing = Typing::new();
    for name in ["rpg:gate", "\"rpg:gate\""] {
        let put = typing.run(&format!("region put {name} #rpg:door red"));
        let Region::Put {
            name, tags, color, ..
        } = put
        else {
            panic!("it puts");
        };
        assert_eq!((name.as_str(), color.as_deref()), ("rpg:gate", Some("red")));
        assert_eq!(tags, ["rpg:door"]);
    }
    let tagged = typing.run("region tag rpg:gate +rpg:a -rpg:b");
    let Region::Tag { name, add, remove } = tagged else {
        panic!("it tags");
    };
    assert_eq!(name, "rpg:gate");
    assert_eq!((add, remove), (vec!["rpg:a".into()], vec!["rpg:b".into()]));
    for name in ["rpg:gate", "\"rpg:gate\""] {
        let removed = typing.run(&format!("region remove {name}"));
        let gate = Target::Name("rpg:gate".into());
        assert!(matches!(removed, Region::Remove(target) if target == gate));
    }

    for (line, whole) in [
        ("region tp rpg:g", "region tp rpg:gate"),
        ("region tag r", "region tag rpg:gate"),
        ("region tp w", "region tp well+other"),
        ("region hide rpg:g", "region hide rpg:gate"),
    ] {
        assert_eq!(typing.suggested(line), [whole], "{line}");
        let parsed = typing.commands.parse(whole, typing.source.clone());
        assert!(!parsed.reader().can_read(), "{whole} is read to its end");
    }
    // A player can't save under the name of a worktree's region.
    assert_eq!(typing.suggested("region put "), ["region put rpg:gate"]);
}

fn edit(line: &str) -> buildex_server::edit::Command {
    let typing = Typing::new();
    let parsed = typing.commands.parse(line, typing.source);
    let ran = typing.commands.execute(&parsed).unwrap();
    let Some(Command::Edit(cmd)) = ran.iter().next() else {
        panic!("expected edit from {line}")
    };
    cmd.clone()
}

#[test]
fn replacing_matches_only_explicit_properties() {
    use buildex_server::{
        block::Block,
        edit::{From, Place, Session},
        world::MAIN,
    };
    use simc::{
        data::{BlockPos, Direction},
        world::Layer,
    };
    let mut world = World::new("world", Kind::Flat, RegistriesBuilder::vanilla().build().0);
    let at = BlockPos::new(0, 16, 0);
    let mut s = Session::default();
    s.selection.corners = [Some(at); 2];
    for line in [
        "/set oak_stairs[facing=east,half=top]",
        "/replace oak_stairs[facing=east] stone",
    ] {
        s.run(
            edit(line),
            &From {
                at,
                facing: Direction::North,
            },
            Place {
                world: &mut world,
                branch: MAIN,
            },
        )
        .unwrap();
    }
    assert_eq!(
        world.main.peek(at).unwrap().as_ref(),
        &Block::parse("minecraft:stone").unwrap()
    );
}

#[test]
fn paste_and_move_select_the_destination_after_the_edit() {
    use buildex_server::{
        edit::{From, Place, Session},
        world::MAIN,
    };
    use simc::{
        data::{BlockPos, BlockState, Direction},
        world::Layer,
    };
    let mut world = World::new("world", Kind::Flat, RegistriesBuilder::vanilla().build().0);
    let pos = |x| BlockPos::new(x, 16, 0);
    let mut s = Session::default();
    let mut run = |s: &mut Session, x, line| {
        s.run(
            edit(line),
            &From {
                at: pos(x),
                facing: Direction::East,
            },
            Place {
                world: &mut world,
                branch: MAIN,
            },
        )
        .unwrap()
    };
    s.selection.corners = [Some(pos(1)); 2];
    for line in ["/set stone", "/expand 2 east", "/copy", "/paste -s"] {
        run(&mut s, if line == "/paste -s" { 10 } else { 0 }, line);
    }
    assert_eq!(s.selection.corners, [Some(pos(11)), Some(pos(13))]);
    run(&mut s, 0, "/move -s 5 east");
    assert_eq!(s.selection.corners, [Some(pos(16)), Some(pos(18))]);
    run(&mut s, 0, "/enc #existing");
    assert_eq!(s.selection.corners, [Some(pos(16)); 2]);
    assert_eq!(world.main.peek(pos(16)).unwrap().state, BlockState::STONE);
    assert_eq!(world.main.peek(pos(11)).unwrap().state, BlockState::AIR);
}

#[test]
fn clipboard_masks_and_legacy_numbers_filter_the_source_and_preserve_holes() {
    use buildex_server::{
        edit::{From, Place, Session},
        world::MAIN,
    };
    use simc::{
        data::{BlockPos, BlockState, Direction},
        world::Layer,
    };
    let mut world = World::new("world", Kind::Flat, RegistriesBuilder::vanilla().build().0);
    let pos = |x| BlockPos::new(x, 16, 0);
    let mut s = Session::default();
    let mut run = |x, line: &str| {
        s.run(
            edit(line),
            &From {
                at: pos(x),
                facing: Direction::East,
            },
            Place {
                world: &mut world,
                branch: MAIN,
            },
        )
        .unwrap_or_else(|e| panic!("{line}: {e}"))
    };
    for (x, line) in [
        (0, "/pos1"),
        (45, "/pos2"),
        (0, "/set dirt"),
        (0, "/pos2"),
        (0, "/set 35:14"),
        (1, "/pos1"),
        (1, "/pos2"),
        (1, "/set 4"),
        (2, "/pos1"),
        (2, "/pos2"),
        (2, "/set 0"),
        (3, "/pos1"),
        (3, "/pos2"),
        (3, "/set oak_stairs[half=top,facing=west]"),
        (0, "/pos1"),
        (0, "/replace oak_stairs ^spruce_stairs[facing=east]"),
        (0, "/copy"),
        (10, "/paste -m 4,0"),
        (20, "/paste -a"),
        (30, "/paste -s"),
        (0, "/pos1"),
        (3, "/pos2"),
        (0, "/copy -m 35:14,spruce_stairs[facing=east,half=top]"),
        (40, "/paste"),
        (0, "/replace 4 0"),
    ] {
        run(x, line);
    }
    let state = |x| world.main.peek(pos(x)).unwrap().state;
    assert_eq!(state(1), BlockState::AIR);
    assert_eq!(state(10), BlockState::DIRT);
    assert_eq!(state(11), BlockState::COBBLESTONE);
    assert_eq!(state(12), BlockState::AIR);
    assert_eq!(state(20), BlockState::RED_WOOL);
    assert_eq!(state(22), BlockState::DIRT);
    assert_eq!(state(32), BlockState::AIR);
    assert_eq!(state(40), BlockState::RED_WOOL);
    assert_eq!(state(41), BlockState::DIRT);
    assert_eq!(state(42), BlockState::DIRT);
    assert_eq!(state(43).get("half"), Some("top"));
    assert_eq!(state(43).get("facing"), Some("east"));
}

#[test]
fn selection_geometry_keeps_reversed_corners_and_rejects_empty_results() {
    use buildex_server::{
        edit::{From, Place, Session},
        world::MAIN,
    };
    use simc::data::{BlockPos, Direction};
    let mut world = World::new("world", Kind::Flat, RegistriesBuilder::vanilla().build().0);
    let mut session = Session::default();
    let a = BlockPos::new(4, 16, 4);
    let b = BlockPos::new(1, 16, 1);
    session.selection.corners = [Some(a), Some(b)];
    let mut run = |s: &mut Session, line| {
        s.run(
            edit(line),
            &From {
                at: a,
                facing: Direction::North,
            },
            Place {
                world: &mut world,
                branch: MAIN,
            },
        )
    };
    for line in [
        "/outset -h 2",
        "/inset -h 2",
        "/expand 3 1 east",
        "/contract 1 3 east",
    ] {
        run(&mut session, line).unwrap();
    }
    assert_eq!(session.selection.corners, [Some(a), Some(b)]);
    assert!(run(&mut session, "/inset 2").is_err());
    assert!(run(&mut session, "/sel changed").is_err());
    assert_eq!(session.selection.corners, [Some(a), Some(b)]);
    run(&mut session, "/shift 1").unwrap();
    run(&mut session, "/expand vert").unwrap();
    assert_eq!(
        session.selection.corners,
        [
            Some(BlockPos::new(4, -64, 3)),
            Some(BlockPos::new(1, 319, 0))
        ]
    );
}

#[test]
fn paste_selects_the_rotated_footprint_even_for_a_sparse_clipboard() {
    use buildex_server::{
        edit::{From, Place, Session},
        world::MAIN,
    };
    use simc::{
        data::{BlockPos, BlockState, Direction},
        world::Layer,
    };
    let mut world = World::new("world", Kind::Flat, RegistriesBuilder::vanilla().build().0);
    let mut s = Session::default();
    let pos = |x, z| BlockPos::new(x, 16, z);
    for (x, line) in [
        (2, "/pos1"),
        (2, "/pos2"),
        (2, "/set 1"),
        (1, "/pos1"),
        (3, "/pos2"),
        (0, "/copy -m stone"),
        (0, "/rotate 90"),
        (10, "/paste -s"),
    ] {
        s.run(
            edit(line),
            &From {
                at: pos(x, 0),
                facing: Direction::East,
            },
            Place {
                world: &mut world,
                branch: MAIN,
            },
        )
        .unwrap();
    }
    assert_eq!(
        world.main.peek(pos(10, 2)).unwrap().state,
        BlockState::STONE
    );
    assert_eq!(s.selection.corners, [Some(pos(10, 1)), Some(pos(10, 3))]);
}

#[test]
fn size_copies_inclusive_dimensions_and_the_original_corner_order() {
    use buildex_server::{chat, edit::Selection};
    use simc::data::BlockPos;
    let selection = Selection {
        corners: [
            Some(BlockPos::new(5, 12, -1)),
            Some(BlockPos::new(1, 12, 0)),
        ],
        extends: false,
    };
    let message = chat::selection_size(selection).to_json();
    assert_eq!(message.matches("copy_to_clipboard").count(), 4);
    for value in ["5 1 2", "5 12 -1", "1 12 0", "5 12 -1 1 12 0"] {
        assert!(
            message.contains(&format!(r#""value":"{value}""#)),
            "{message}"
        );
    }
}
