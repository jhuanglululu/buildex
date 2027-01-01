//! Turned blocks, held against the shapes that vanilla gives their states.

use buildex_server::block::{blocks, parse_state, state_name};
use buildex_server::turn::Turn;
use simc::data::{BlockState, Direction};

type Boxes = Vec<[i64; 6]>;

/// The boxes of a state's outline in 1/1000 of a block, turned.
fn outline(state: BlockState, turn: impl Fn([f64; 3]) -> [f64; 3]) -> Boxes {
    let shape = state.outline_shape();
    let boxes = shape.boxes().map(|part| {
        let (low, high) = (part.min(), part.max());
        let one = turn([low.x, low.y, low.z]);
        let other = turn([high.x, high.y, high.z]);
        let whole = |side: f64| (side * 1000.0).round() as i64;
        let ends = |axis: usize| {
            let (one, other) = (whole(one[axis]), whole(other[axis]));
            (one.min(other), one.max(other))
        };
        let ((x1, x2), (y1, y2), (z1, z2)) = (ends(0), ends(1), ends(2));
        [x1, y1, z1, x2, y2, z2]
    });
    let mut boxes: Boxes = boxes.collect();
    boxes.sort_unstable();
    boxes
}

/// Boxes can cut the same shape in other places, so shapes are compared by the points inside.
fn same(a: &Boxes, b: &Boxes) -> bool {
    if a == b {
        return true;
    }
    let cuts = |axis: usize| {
        let ends = a
            .iter()
            .chain(b)
            .flat_map(|part| [part[axis], part[axis + 3]]);
        let mut ends: Vec<i64> = ends.collect();
        ends.sort_unstable();
        ends.dedup();
        ends.windows(2)
            .map(|pair| (pair[0] + pair[1]) / 2)
            .collect::<Vec<_>>()
    };
    let holds = |boxes: &Boxes, point: [i64; 3]| {
        let mut boxes = boxes.iter();
        boxes.any(|part| (0..3).all(|axis| (part[axis]..part[axis + 3]).contains(&point[axis])))
    };
    let (xs, ys, zs) = (cuts(0), cuts(1), cuts(2));
    xs.iter().all(|&x| {
        ys.iter().all(|&y| {
            zs.iter()
                .all(|&z| holds(a, [x, y, z]) == holds(b, [x, y, z]))
        })
    })
}

fn wrong(turn: Turn, by: impl Fn([f64; 3]) -> [f64; 3]) -> Vec<&'static str> {
    let states = blocks().flat_map(|block| block.states());
    let wrong = states.filter(|&state| {
        !same(
            &outline(state, &by),
            &outline(turn.state(state), |point| point),
        )
    });
    wrong.map(state_name).collect()
}

/// Blocks that stand off the middle and have no state for another side.
const FIXED: [&str; 7] = [
    "cake",
    "candle",
    "turtle_egg",
    "sniffer_egg",
    // A mirrored one would need the other half of a quarter turn.
    "pink_petals",
    "wildflowers",
    "leaf_litter",
];

#[test]
fn turned_and_mirrored_states_have_the_shape_turned_and_mirrored() {
    for wrong in [
        wrong(Turn::rotate(1), |[x, y, z]| [1.0 - z, y, x]),
        wrong(Turn::flip(Direction::East), |[x, y, z]| [1.0 - x, y, z]),
        wrong(Turn::flip(Direction::South), |[x, y, z]| [x, y, 1.0 - z]),
    ] {
        let mut wrong = wrong.into_iter();
        let is_fixed = |name: &str| {
            let block = name.split('[').next().unwrap_or(name);
            FIXED.iter().any(|fixed| block.ends_with(fixed))
        };
        assert_eq!(wrong.find(|name| !is_fixed(name)), None);
    }
}

#[test]
fn stairs_slabs_and_trapdoors_turn_upside_down() {
    let wrong = wrong(Turn::FlipY, |[x, y, z]| [x, 1.0 - y, z]);
    let mut wrong = wrong.into_iter();
    let turns = |name: &str| {
        ["_stairs[", "_slab[", "_trapdoor["]
            .iter()
            .any(|kind| name.contains(kind))
    };
    assert_eq!(wrong.find(|name| turns(name)), None);
}

/// What an outline doesn't show.
#[test]
fn full_blocks_and_signs_turn_too() {
    for (turn, from, to) in [
        (Turn::rotate(1), "oak_log[axis=x]", "oak_log[axis=z]"),
        (
            Turn::rotate(1),
            "furnace[facing=north,lit=true]",
            "furnace[facing=east,lit=true]",
        ),
        (
            Turn::rotate(1),
            "oak_sign[rotation=15,waterlogged=false]",
            "oak_sign[rotation=3,waterlogged=false]",
        ),
        (
            Turn::flip(Direction::East),
            "oak_sign[rotation=3,waterlogged=false]",
            "oak_sign[rotation=13,waterlogged=false]",
        ),
        (
            Turn::flip(Direction::South),
            "oak_sign[rotation=3,waterlogged=false]",
            "oak_sign[rotation=5,waterlogged=false]",
        ),
        (
            Turn::rotate(1),
            "crafter[crafting=false,orientation=up_north,triggered=false]",
            "crafter[crafting=false,orientation=up_east,triggered=false]",
        ),
        (
            Turn::flip(Direction::East),
            "chest[facing=north,type=left,waterlogged=false]",
            "chest[facing=north,type=right,waterlogged=false]",
        ),
        (
            Turn::FlipY,
            "hopper[enabled=true,facing=down]",
            "hopper[enabled=true,facing=down]",
        ),
    ] {
        let state = |name: &str| parse_state(&format!("minecraft:{name}")).expect("vanilla has it");
        assert_eq!(state_name(turn.state(state(from))), state_name(state(to)));
    }
}
