//! What clients of the protocol are told about block states: the catalog of every block, and the
//! lighting of a state.

use std::borrow::Cow;
use std::collections::BTreeMap;
use std::sync::LazyLock;

use serde_json::{Map, Value, json};
use simc::data::{
    Block, BlockPos, BlockShape, BlockState, Direction, SupportType, VoxelShape, registry,
};

use crate::block::{blocks, state_name};
use crate::custom::{CustomBlock, CustomState, custom_blocks};
use crate::data::BANNER_PATTERNS;
use crate::section::hash;

pub struct Catalog {
    pub hash: String,
    pub blocks: Value,
}

/// The same as long as the server runs, so it is made once.
pub static CATALOG: LazyLock<Catalog> = LazyLock::new(|| {
    let mut tags: Vec<Vec<&str>> = Vec::new();
    for tag in registry::tags("minecraft:block").map_or(&[][..], |tags| tags.tags()) {
        for &block in tag.entries() {
            let block = usize::from(block);
            if tags.len() <= block {
                tags.resize(block + 1, Vec::new());
            }
            tags[block].push(tag.name());
        }
    }
    let vanilla = blocks().map(|block| {
        let mut tags = tags
            .get(usize::from(block.id()))
            .cloned()
            .unwrap_or_default();
        tags.sort_unstable();
        (block.name(), entry(block, &tags))
    });
    let own = custom_blocks().iter();
    let own = own.map(|block| (block.name.as_str(), custom_entry(block)));
    let mut entries: Vec<(&str, Value)> = vanilla.chain(own).collect();
    entries.sort_by_key(|(name, _)| *name);
    let blocks: Value = entries.into_iter().map(|(_, entry)| entry).collect();
    let content = json!({"blocks": blocks, "banner_patterns": *BANNER_PATTERNS});
    Catalog {
        hash: hash(content.to_string().as_bytes()),
        blocks,
    }
});

fn entry(block: Block, tags: &[&str]) -> Value {
    let mut properties: BTreeMap<&str, Vec<&str>> = BTreeMap::new();
    for state in block.states() {
        for (name, value) in state.properties() {
            let values = properties.entry(name).or_default();
            if !values.contains(&value) {
                values.push(value);
            }
        }
    }
    properties
        .values_mut()
        .for_each(|values| values.sort_unstable());
    json!({
        "id": block.name(),
        "default_state": state_name(block.default_state()),
        "properties": properties,
        "tags": tags,
        "sturdy": summary(named(block), sturdy),
        "cover": summary(named(block), cover),
    })
}

/// The names of a block's states, with their looks.
fn named(block: Block) -> impl Iterator<Item = (&'static str, BlockState)> {
    block.states().map(|state| (state_name(state), state))
}

fn custom_entry(block: &'static CustomBlock) -> Value {
    let properties: BTreeMap<&str, Vec<&str>> = (block.properties.iter())
        .map(|(name, values)| {
            let mut values: Vec<&str> = values.iter().map(String::as_str).collect();
            values.sort_unstable();
            (name.as_str(), values)
        })
        .collect();
    let states = || block.states().map(|state| (state.name(), state.look()));
    let looks: BTreeMap<&str, &str> = states()
        .map(|(name, look)| (name, state_name(look)))
        .collect();
    json!({
        "id": block.name.as_str(),
        "default_state": block.states().next().map(CustomState::name),
        "properties": properties,
        "tags": [],
        "sturdy": summary(states(), sturdy),
        "cover": summary(states(), cover),
        "looks_like": looks,
    })
}

/// `all` or `none` when that is the mask of every state, otherwise the mask of each.
fn summary<'a>(
    states: impl Iterator<Item = (&'a str, BlockState)>,
    mask: impl Fn(BlockState) -> String,
) -> Value {
    let masks: BTreeMap<&str, String> = states.map(|(name, look)| (name, mask(look))).collect();
    if masks.values().all(|mask| !mask.contains('-')) {
        json!("all")
    } else if masks.values().all(|mask| !mask.contains('x')) {
        json!("none")
    } else {
        json!(masks)
    }
}

fn mask(bits: impl IntoIterator<Item = bool>) -> String {
    bits.into_iter()
        .map(|set| if set { 'x' } else { '-' })
        .collect()
}

/// Which sides are a full square.
fn sturdy(state: BlockState) -> String {
    let faces = [
        Direction::North,
        Direction::East,
        Direction::South,
        Direction::West,
        Direction::Up,
        Direction::Down,
    ];
    mask(faces.map(|face| state.face_sturdy(face, SupportType::Full)))
}

/// Which parts of a wall below the block it covers: the post, north, east, south and west. They
/// are the shapes `WallBlock.isCovered` tests.
fn cover(state: BlockState) -> String {
    const TO: &[f64] = &[0.0, 0.5625];
    const MIDDLE: &[f64] = &[0.4375, 0.5625];
    const FROM: &[f64] = &[0.4375, 1.0];
    static STRIPS: [VoxelShape; 5] = [
        strip(MIDDLE, MIDDLE),
        strip(MIDDLE, TO),
        strip(FROM, MIDDLE),
        strip(MIDDLE, FROM),
        strip(TO, MIDDLE),
    ];
    // Bamboo and the like stand off the middle of their block, by an amount that comes from the
    // position. The plugin reads them at the origin.
    let mut shape = Cow::Borrowed(state.collision_shape());
    if state.offset_moves(BlockShape::Collision) {
        shape = Cow::Owned(shape.move_by(state.offset(BlockPos::new(0, 0, 0))));
    }
    mask(
        STRIPS
            .each_ref()
            .map(|strip| shape.face_covers(Direction::Down, strip)),
    )
}

/// A box of full height.
const fn strip(xs: &'static [f64], zs: &'static [f64]) -> VoxelShape {
    VoxelShape::from_static(xs, &[0.0, 1.0], zs, &[1])
}

/// How a state takes part in lighting, and the boxes players collide with, as captures list it.
///
/// simc has no shade brightness, emissive rendering or dynamic shapes, so the blocks that differ
/// from the rule are named here, from the 26.3 sources (`getShadeBrightness`, `Blocks.java`).
pub fn light(state: BlockState) -> Value {
    let name = state.block().name().trim_start_matches("minecraft:");
    let dynamic = matches!(
        name,
        "moving_piston"
            | "bamboo"
            | "scaffolding"
            | "powder_snow"
            | "pointed_dripstone"
            | "sulfur_spike"
    ) || name.ends_with("shulker_box");
    let full = state.is_collision_shape_full_block();
    let see_through = name == "glass"
        || name == "tinted_glass"
        || name == "barrier"
        || name.ends_with("_stained_glass")
        || name.ends_with("copper_grate");
    let layers = state.properties().find(|(name, _)| *name == "layers");
    let shade = match name {
        _ if see_through => 1.0,
        "mud" | "soul_sand" => 0.2,
        "snow" => {
            if layers == Some(("layers", "8")) {
                0.2
            } else {
                1.0
            }
        }
        _ if full => 0.2,
        _ => 1.0,
    };
    let active = state
        .properties()
        .any(|property| property == ("sculk_sensor_phase", "active"));
    let mut light = Map::new();
    light.insert(
        "shade_brightness".into(),
        if dynamic { Value::Null } else { json!(shade) },
    );
    light.insert(
        "collision_full".into(),
        if dynamic { Value::Null } else { json!(full) },
    );
    light.insert("solid_render".into(), json!(state.is_solid_render()));
    light.insert("light_dampening".into(), json!(state.light_dampening()));
    light.insert("light_emission".into(), json!(state.light_emission()));
    light.insert(
        "emissive_rendering".into(),
        json!(name == "magma_block" || active),
    );
    light.insert("dynamic_shape".into(), json!(dynamic));
    let collision = state.collision_shape().boxes().map(|part| {
        let (low, high) = (part.min(), part.max());
        json!([low.x, low.y, low.z, high.x, high.y, high.z])
    });
    light.insert("collision".into(), collision.collect());
    Value::Object(light)
}
