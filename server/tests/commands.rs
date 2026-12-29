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
