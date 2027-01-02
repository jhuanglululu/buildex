use buildex_server::{cui, edit::Selection};
use simc::{
    prelude::*,
    proto::packets::play::{clientbound::Clientbound, serverbound::CustomPayload},
};
use simc_test_client::{next, play_pair};

#[test]
fn cui_handshake_and_corners() {
    let (mut server, mut client) = play_pair();
    let mut link = cui::Link::default();
    cui::register(&mut server).unwrap();
    let mut messages = |conn: &mut Conn<Play>| {
        conn.flush().unwrap();
        let mut received = Vec::new();
        while let Some(packet) = next(&mut client) {
            if let Clientbound::CustomPayload(p) = packet {
                received.push((p.channel.to_string(), String::from_utf8(p.data).unwrap()));
            }
        }
        received
    };
    assert_eq!(
        messages(&mut server),
        vec![("minecraft:register".into(), "worldedit:cui".into())]
    );
    let mut selection = Selection {
        corners: [Some(BlockPos::new(-3, 10, 2)), None],
        ..Default::default()
    };
    let version = |v: &str| CustomPayload {
        channel: Ident::new("worldedit:cui").unwrap(),
        data: v.as_bytes().to_vec(),
    };
    link.read(&version("v|what"));
    assert!(!link.show(selection, &mut server).unwrap());
    assert!(messages(&mut server).is_empty());
    assert!(link.read(&version("v|4")));
    let mut check = |link: &mut cui::Link, selection, expected: &[&str]| {
        assert!(link.show(selection, &mut server).unwrap());
        let actual: Vec<_> = messages(&mut server)
            .into_iter()
            .map(|(id, p)| {
                assert_eq!(id, "worldedit:cui");
                p
            })
            .collect();
        assert_eq!(actual, expected);
    };
    check(&mut link, selection, &["s|cuboid", "p|0|-3|10|2|0"]);
    selection.corners[1] = Some(BlockPos::new(-1, 9, 2));
    check(
        &mut link,
        selection,
        &["s|cuboid", "p|0|-3|10|2|6", "p|1|-1|9|2|6"],
    );
    check(&mut link, selection, &[]);
    link.entered_world();
    check(
        &mut link,
        selection,
        &["s|cuboid", "p|0|-3|10|2|6", "p|1|-1|9|2|6"],
    );
    check(&mut link, Selection::default(), &["s|cuboid"]);
}
