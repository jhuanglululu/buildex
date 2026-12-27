//! One section as the protocol sends it. All numbers are little-endian:
//!
//! ```text
//! "BXS1"
//! u16 state count, then each state as (u16 length, UTF-8), in order of first use
//! 4,096 x u16 state index      left out when there is one state
//! u16 biome count, then each biome as (u16 length, UTF-8), in order of first use
//! 64 x u16 biome index         left out when there is one biome
//! u32 length, then UTF-8 JSON {"<cell index>": data}
//! ```

use serde_json::{Map, Value, json};
use sha2::{Digest, Sha256};
use simc::data::{BiomeId, BlockEntityKind, Item};
use simc::nbt::{Compound, Tag};
use simc::proto::Registries;
use simc::world::{Cell, Section};

use crate::block::{Block, DataKind, state_name};
use crate::data::{Data, Sign, Stack};

/// The first 16 bytes of SHA-256, as hex.
pub fn hash(bytes: &[u8]) -> String {
    use std::fmt::Write;
    (Sha256::digest(bytes).iter().take(16)).fold(String::with_capacity(32), |mut text, byte| {
        write!(text, "{byte:02x}").expect("a string takes everything");
        text
    })
}

/// A section's bytes. Holes are air and plains.
pub fn encode(section: &Section<Cell<Block>>, registries: &Registries) -> Vec<u8> {
    let blocks = section.blocks();
    let block = |cell: &Cell<Block>| cell.as_block().cloned().unwrap_or(Block::AIR);
    let palette: Vec<Block> = blocks.palette().iter().map(block).collect();
    let slots: Vec<usize> = blocks.slots().collect();
    let mut bytes = b"BXS1".to_vec();
    names(&mut bytes, &slots, |slot| {
        state_name(palette[slot].state).to_owned()
    });

    let biomes = section.biomes();
    let biome_names: Vec<String> = (biomes.palette().iter())
        .map(|cell| biome_name(cell.unwrap_or(BiomeId::PLAINS), registries))
        .collect();
    // The format has one biome for each 4x4x4 blocks: that of their lowest corner.
    let every: Vec<usize> = biomes.slots().collect();
    let corners = (0..64).map(|quart| (quart >> 4, quart >> 2 & 3, quart & 3));
    let biome_slots: Vec<usize> = corners
        .map(|(y, z, x)| every[(y * 4) << 8 | (z * 4) << 4 | (x * 4)])
        .collect();
    names(&mut bytes, &biome_slots, |slot| biome_names[slot].clone());

    let shown: Vec<Option<Value>> = palette
        .iter()
        .map(|block| shown(block).map(Value::Object))
        .collect();
    let mut data = Map::new();
    if shown.iter().any(Option::is_some) {
        for (index, &slot) in slots.iter().enumerate() {
            if let Some(shown) = &shown[slot] {
                data.insert(index.to_string(), shown.clone());
            }
        }
    }
    let data = Value::Object(data).to_string();
    bytes.extend((data.len() as u32).to_le_bytes());
    bytes.extend(data.as_bytes());
    bytes
}

fn biome_name(biome: BiomeId, registries: &Registries) -> String {
    let name = registries.name(biome);
    name.map_or_else(|| "minecraft:plains".to_owned(), |name| name.to_string())
}

/// Two slots can have one name: blocks that differ only in their data.
fn names(bytes: &mut Vec<u8>, slots: &[usize], name: impl Fn(usize) -> String) {
    let mut used: Vec<String> = Vec::new();
    let mut local: Vec<Option<u16>> = Vec::new();
    let indices: Vec<u16> = (slots.iter())
        .map(|&slot| {
            if local.len() <= slot {
                local.resize(slot + 1, None);
            }
            *local[slot].get_or_insert_with(|| {
                let name = name(slot);
                let known = used.iter().position(|other| *other == name);
                known.unwrap_or_else(|| {
                    used.push(name);
                    used.len() - 1
                }) as u16
            })
        })
        .collect();
    bytes.extend((used.len() as u16).to_le_bytes());
    for name in &used {
        bytes.extend((name.len() as u16).to_le_bytes());
        bytes.extend(name.as_bytes());
    }
    if used.len() > 1 {
        bytes.extend(indices.iter().flat_map(|index| index.to_le_bytes()));
    }
}

/// The data of a block entity: what the renderer draws, then what a commit takes. `None` for a
/// block without one.
pub fn shown(block: &Block) -> Option<Map<String, Value>> {
    let kind = block.state.block_entity_kind()?;
    let data = block.data.as_deref();
    let writable = DataKind::of(block.state);
    // Nothing here has power, opens or rings.
    let mut shown = Map::new();
    shown.insert(
        "clientSnbt".into(),
        json!(snbt(&Tag::from(client_tag(kind, data)))),
    );
    shown.insert("powered".into(), json!(false));
    let animation = match kind {
        BlockEntityKind::CHEST | BlockEntityKind::TRAPPED_CHEST | BlockEntityKind::ENDER_CHEST => {
            Some(json!({"kind": "chest", "openTarget": false}))
        }
        BlockEntityKind::SHULKER_BOX => Some(json!({"kind": "shulker", "openTarget": false})),
        BlockEntityKind::BELL => Some(json!({"kind": "bell", "shaking": false})),
        _ => None,
    };
    if let Some(animation) = animation {
        shown.insert("animation".into(), animation);
    }
    if kind == BlockEntityKind::SHELF {
        let items = match data {
            Some(Data::Shelf { items, .. }) => items.as_slice(),
            _ => &[],
        };
        let items = items.iter().enumerate();
        let items =
            items.filter_map(|(slot, item)| Some((slot.to_string(), appearance(item.as_ref()?))));
        shown.insert("shelfItems".into(), Value::Object(items.collect()));
    }
    if let Some(writable) = writable {
        shown.extend(Data::json(writable, data));
    }
    Some(shown)
}

/// The tag a vanilla server sends for the block entity.
fn client_tag(kind: BlockEntityKind, data: Option<&Data>) -> Compound {
    let empty_list = || Tag::from(Vec::<Tag>::new());
    match (kind, data) {
        // Vanilla doesn't send which books there are; the state shows the slots.
        (BlockEntityKind::CHISELED_BOOKSHELF, _) => Compound::new(),
        (BlockEntityKind::BANNER, data) => {
            let mut tag = match data {
                Some(data) => data.nbt(),
                None => Compound::from_iter([("patterns", empty_list())]),
            };
            tag.insert("components", Compound::new());
            tag
        }
        (_, Some(data)) => data.nbt(),
        (BlockEntityKind::SIGN | BlockEntityKind::HANGING_SIGN, None) => Sign::default().nbt(),
        (BlockEntityKind::SHELF, None) => Compound::from_iter([
            ("Items", empty_list()),
            ("align_items_to_bottom", Tag::from(false)),
        ]),
        (BlockEntityKind::CAMPFIRE, None) => Compound::from_iter([("Items", empty_list())]),
        _ => Compound::new(),
    }
}

/// How an item looks, in the fields the renderer reads.
pub fn appearance(stack: &Stack) -> Value {
    let component = |name: &str| stack.components.get(&format!("minecraft:{name}"));
    let glint = component("enchantment_glint_override").and_then(Value::as_bool);
    let profile = component("profile");
    let textures: Vec<&Value> = (profile.and_then(|profile| profile.get("properties")))
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|property| property.get("name").and_then(Value::as_str) == Some("textures"))
        .filter_map(|property| property.get("value"))
        .collect();
    let mut shown = Map::new();
    shown.insert("textures".into(), json!(textures));
    let name = profile.and_then(|profile| {
        profile
            .get("name")
            .or(Some(profile).filter(|p| p.is_string()))
    });
    if let Some(name) = name {
        shown.insert("profile".into(), name.clone());
    }
    let sherds: Vec<String> = component("pot_decorations").map_or(Vec::new(), |sides| {
        let side = |side| {
            let item = sides.get(side)?;
            item.get("id").unwrap_or(item).as_str().map(str::to_owned)
        };
        (["back", "left", "right", "front"].into_iter())
            .map(|name| side(name).unwrap_or_default())
            .collect()
    });
    shown.insert("sherds".into(), json!(sherds));
    let model = component("item_model").and_then(Value::as_str);
    shown.insert(
        "itemModel".into(),
        json!(model.unwrap_or(stack.item.name())),
    );
    shown.insert("modelRemoved".into(), json!(false));
    let shines = [
        Item::DEBUG_STICK,
        Item::ENCHANTED_BOOK,
        Item::ENCHANTED_GOLDEN_APPLE,
        Item::END_CRYSTAL,
        Item::EXPERIENCE_BOTTLE,
        Item::NETHER_STAR,
        Item::WRITTEN_BOOK,
    ];
    shown.insert(
        "glint".into(),
        json!(glint.unwrap_or(shines.contains(&stack.item))),
    );
    if let Some(color) = component("dyed_color") {
        shown.insert("dyedColor".into(), color.clone());
    }
    let potions = [
        Item::POTION,
        Item::SPLASH_POTION,
        Item::LINGERING_POTION,
        Item::TIPPED_ARROW,
    ];
    if potions.contains(&stack.item) {
        // The color of a potion of nothing.
        shown.insert("potionColor".into(), json!(0x38_5D_C6));
    }
    shown.insert("damage".into(), json!(0));
    shown.insert(
        "maxDamage".into(),
        json!(stack.item.max_damage().unwrap_or(0)),
    );
    shown.insert("count".into(), json!(stack.count));
    shown.insert("broken".into(), json!(false));
    shown.insert("chargeType".into(), json!("none"));
    let patterns = component("banner_patterns").cloned().unwrap_or(json!([]));
    shown.insert("bannerPatterns".into(), patterns);
    if let Some(color) = component("base_color") {
        shown.insert("baseColor".into(), color.clone());
    }
    let dyed: &[&str] = if component("dyed_color").is_some() {
        &["minecraft:dyed_color"]
    } else {
        &[]
    };
    shown.insert("componentTypes".into(), json!(dyed));
    if stack.item.name().ends_with("_spear") {
        shown.insert("kineticForwardMovement".into(), json!(0.38));
    }
    Value::Object(shown)
}

/// A tag as `Tag.toString` writes it.
pub fn snbt(tag: &Tag) -> String {
    match tag {
        Tag::Byte(value) => format!("{value}b"),
        Tag::Short(value) => format!("{value}s"),
        Tag::Int(value) => value.to_string(),
        Tag::Long(value) => format!("{value}L"),
        Tag::Float(value) => format!("{value:?}f"),
        Tag::Double(value) => format!("{value:?}d"),
        Tag::String(text) => quoted(text),
        Tag::List(list) => {
            let items: Vec<String> = list.iter().map(snbt).collect();
            format!("[{}]", items.join(","))
        }
        Tag::Compound(compound) => {
            let fields: Vec<String> = (compound.iter())
                .map(|(key, value)| format!("{}:{}", key_text(key), snbt(value)))
                .collect();
            format!("{{{}}}", fields.join(","))
        }
        // No data here has arrays.
        Tag::ByteArray(_) | Tag::IntArray(_) | Tag::LongArray(_) => "[]".to_owned(),
    }
}

fn key_text(key: &str) -> String {
    let plain = |c: char| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.' | '+');
    if !key.is_empty() && key.chars().all(plain) {
        key.to_owned()
    } else {
        quoted(key)
    }
}

/// In single quotes when a double quote comes first in the text, as vanilla does.
fn quoted(text: &str) -> String {
    let quote = match text.find(['"', '\'']) {
        Some(at) if text[at..].starts_with('"') => '\'',
        _ => '"',
    };
    let mut result = String::from(quote);
    for character in text.chars() {
        if character == quote || character == '\\' {
            result.push('\\');
        }
        result.push(character);
    }
    result.push(quote);
    result
}
