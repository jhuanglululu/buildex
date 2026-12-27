//! What a script can write in a block beside its state: banner patterns, head profiles, the items
//! of shelves and chiseled bookshelves, and sign text. It is JSON in the protocol and NBT in saves
//! and packets.

use std::sync::LazyLock;

use serde_json::{Map, Value, json};
use simc::data::{BlockState, Item, registry};
use simc::nbt::{Compound, Tag};
use simc::prelude::ItemStack;
use simc::proto::{Registries, Text};

use crate::block::DataKind;
use crate::error::Error;

pub const DYES: [&str; 16] = [
    "white",
    "orange",
    "magenta",
    "light_blue",
    "yellow",
    "lime",
    "pink",
    "gray",
    "light_gray",
    "cyan",
    "purple",
    "blue",
    "brown",
    "green",
    "red",
    "black",
];
const MAX_PATTERNS: usize = 16;
const MAX_TEXTURE: usize = 4096;
const MAX_LINE: usize = 256;
const BOOKS: [Item; 5] = [
    Item::BOOK,
    Item::WRITABLE_BOOK,
    Item::WRITTEN_BOOK,
    Item::ENCHANTED_BOOK,
    Item::KNOWLEDGE_BOOK,
];
/// The item components that only change a look. No other is taken.
const COMPONENTS: [&str; 7] = [
    "minecraft:profile",
    "minecraft:dyed_color",
    "minecraft:enchantment_glint_override",
    "minecraft:item_model",
    "minecraft:banner_patterns",
    "minecraft:base_color",
    "minecraft:pot_decorations",
];

/// The names of vanilla's banner patterns, sorted.
pub static BANNER_PATTERNS: LazyLock<Vec<&'static str>> = LazyLock::new(|| {
    let patterns =
        registry::synchronized("minecraft:banner_pattern").expect("vanilla has patterns");
    let mut names = patterns.entries().to_vec();
    names.sort_unstable();
    names
});

/// The data of a block that has some. A block without any, or with the data it is placed with, has
/// no `Data`.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
#[expect(
    clippy::large_enum_variant,
    reason = "every block that has one shares it by an Arc"
)]
pub enum Data {
    Banner(Vec<Pattern>),
    Head {
        texture: Option<String>,
        player: Option<String>,
    },
    Shelf {
        items: Vec<Option<Stack>>,
        align_to_bottom: bool,
    },
    Bookshelf {
        items: Vec<Option<Stack>>,
        last_slot: i32,
    },
    Sign(Sign),
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Pattern {
    pub pattern: String,
    pub color: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Stack {
    pub item: Item,
    pub count: i32,
    pub components: Map<String, Value>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Hash)]
pub struct Sign {
    pub front: Side,
    pub back: Side,
    pub waxed: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Side {
    pub lines: [String; 4],
    pub color: String,
    pub glowing: bool,
}

impl Default for Side {
    fn default() -> Side {
        Side {
            lines: Default::default(),
            color: "black".to_owned(),
            glowing: false,
        }
    }
}

impl Stack {
    /// What an item stack looks like saved, or nothing for an empty one.
    pub fn of(stack: &ItemStack, registries: &Registries) -> Option<Stack> {
        let nbt = stack.to_nbt(registries).ok()?;
        (!stack.is_empty()).then(|| Stack {
            item: stack.item(),
            count: stack.count(),
            components: components_from_nbt(nbt.get("components")),
        })
    }
}

type Parsed<T> = std::result::Result<T, String>;

fn slots(kind: DataKind) -> usize {
    if kind == DataKind::Shelf { 3 } else { 6 }
}

fn namespaced(name: &str) -> String {
    if name.contains(':') {
        name.to_owned()
    } else {
        format!("minecraft:{name}")
    }
}

impl Data {
    /// The data a commit gives a block of `kind`, `None` when it is what the block is placed with.
    /// The error is a sentence for the client.
    pub fn from_json(kind: DataKind, value: &Map<String, Value>) -> Parsed<Option<Data>> {
        let is_sign = ["front", "back", "waxed"]
            .iter()
            .any(|key| value.contains_key(*key));
        if is_sign != (kind == DataKind::Sign) {
            return Err(if is_sign {
                "Fields front, back and waxed are only taken by signs.".into()
            } else {
                "Sign data takes front, back and waxed.".into()
            });
        }
        let data = match kind {
            DataKind::Sign => Data::Sign(sign(value)?),
            DataKind::Banner => banner(value)?,
            DataKind::Head => head(value)?,
            DataKind::Shelf | DataKind::Bookshelf => storage(kind, value)?,
        };
        Ok(data.unless_empty())
    }

    /// The fields a commit takes, which sections show for every block of `kind`.
    pub fn json(kind: DataKind, data: Option<&Data>) -> Map<String, Value> {
        let value = match (kind, data) {
            (_, Some(Data::Banner(patterns))) => {
                let patterns: Vec<Value> = (patterns.iter())
                    .map(|layer| json!([layer.pattern, layer.color]))
                    .collect();
                json!({ "patterns": patterns })
            }
            (DataKind::Banner, _) => json!({"patterns": []}),
            (_, Some(Data::Head { texture, player })) => {
                json!({"texture": texture, "player": player})
            }
            (DataKind::Head, _) => json!({"texture": null, "player": null}),
            (
                _,
                Some(Data::Shelf {
                    items,
                    align_to_bottom,
                }),
            ) => json!({"items": stacks(items), "align_items_to_bottom": align_to_bottom}),
            (DataKind::Shelf, _) => {
                json!({"items": [null, null, null], "align_items_to_bottom": false})
            }
            (_, Some(Data::Bookshelf { items, last_slot })) => {
                json!({"items": stacks(items), "last_interacted_slot": last_slot})
            }
            (DataKind::Bookshelf, _) => {
                json!({"items": [null, null, null, null, null, null], "last_interacted_slot": -1})
            }
            (_, Some(Data::Sign(sign))) => sign.json(),
            (DataKind::Sign, _) => Sign::default().json(),
        };
        match value {
            Value::Object(fields) => fields,
            _ => unreachable!("each arm makes an object"),
        }
    }

    /// The state the block has with this data: a chiseled bookshelf shows which slots hold a book.
    pub fn state(kind: DataKind, state: BlockState, data: Option<&Data>) -> BlockState {
        if kind != DataKind::Bookshelf {
            return state;
        }
        let holds = |slot: usize| match data {
            Some(Data::Bookshelf { items, .. }) => items[slot].is_some(),
            _ => false,
        };
        (0..6).fold(state, |state, slot| {
            let property = format!("slot_{slot}_occupied");
            let value = if holds(slot) { "true" } else { "false" };
            state
                .with(property.as_str(), value)
                .expect("a chiseled bookshelf has six slots")
        })
    }

    fn unless_empty(self) -> Option<Data> {
        let empty = match &self {
            Data::Banner(patterns) => patterns.is_empty(),
            Data::Head { texture, player } => texture.is_none() && player.is_none(),
            Data::Shelf {
                items,
                align_to_bottom,
            } => !align_to_bottom && items.iter().all(Option::is_none),
            Data::Bookshelf { items, last_slot } => {
                *last_slot == -1 && items.iter().all(Option::is_none)
            }
            Data::Sign(sign) => *sign == Sign::default(),
        };
        (!empty).then_some(self)
    }

    /// The block entity's fields, as vanilla saves them and sends them to clients.
    pub fn nbt(&self) -> Compound {
        match self {
            Data::Banner(patterns) => {
                let layers: Vec<Tag> = (patterns.iter())
                    .map(|layer| {
                        Tag::from(Compound::from_iter([
                            ("pattern", layer.pattern.as_str()),
                            ("color", layer.color.as_str()),
                        ]))
                    })
                    .collect();
                Compound::from_iter([("patterns", layers)])
            }
            Data::Head { texture, player } => {
                let mut profile = Compound::new();
                if let Some(player) = player {
                    profile.insert("name", player.as_str());
                }
                if let Some(texture) = texture {
                    let property =
                        Compound::from_iter([("name", "textures"), ("value", texture.as_str())]);
                    profile.insert("properties", vec![Tag::from(property)]);
                }
                Compound::from_iter([("profile", profile)])
            }
            Data::Shelf {
                items,
                align_to_bottom,
            } => {
                let mut nbt = items_nbt(items);
                nbt.insert("align_items_to_bottom", *align_to_bottom);
                nbt
            }
            Data::Bookshelf { items, last_slot } => {
                let mut nbt = items_nbt(items);
                nbt.insert("last_interacted_slot", *last_slot);
                nbt
            }
            Data::Sign(sign) => sign.nbt(),
        }
    }

    /// Reads what a client sent, which may hold what no block here has: components of items that change
    /// more than a look are left out, and the text of signs loses its format. The error is a sentence
    /// for the client.
    pub fn from_client(kind: DataKind, mut nbt: Compound) -> Parsed<Option<Data>> {
        for side in ["front_text", "back_text"] {
            if let Some(Tag::Compound(side)) = nbt.get_mut(side) {
                let plain = list(side, "messages").iter().map(|line| {
                    let text = Text::from_nbt(line.clone());
                    Tag::from(text.map_or_else(String::new, |text| text.to_plain_string()))
                });
                let plain: Vec<Tag> = plain.collect();
                side.insert("messages", plain);
            }
        }
        let mut data = Data::from_nbt(kind, &nbt);
        if let Some(Data::Shelf { items, .. } | Data::Bookshelf { items, .. }) = &mut data {
            for stack in items.iter_mut().flatten() {
                let components = std::mem::take(&mut stack.components).into_iter();
                let looks = components.filter(|(key, value)| {
                    check_components(&Map::from_iter([(key.clone(), value.clone())])).is_ok()
                });
                stack.components = looks.collect();
            }
        }
        match data {
            Some(data) => Data::from_json(kind, &Data::json(kind, Some(&data))),
            None => Ok(None),
        }
    }

    /// Reads what [`nbt`](Self::nbt) made. Anything else in the tag is left out.
    pub fn from_nbt(kind: DataKind, nbt: &Compound) -> Option<Data> {
        let data = match kind {
            DataKind::Banner => {
                let layers = list(nbt, "patterns").iter().filter_map(Tag::as_compound);
                let patterns = layers.filter_map(|layer| {
                    Some(Pattern {
                        pattern: layer.get("pattern")?.as_str()?.to_owned(),
                        color: layer.get("color")?.as_str()?.to_owned(),
                    })
                });
                Data::Banner(patterns.collect())
            }
            DataKind::Head => {
                let profile = nbt.get("profile")?.as_compound()?;
                let mut properties =
                    (list(profile, "properties").iter()).filter_map(Tag::as_compound);
                let texture = properties.find(|property| {
                    property.get("name").and_then(Tag::as_str) == Some("textures")
                });
                let text = |tag: Option<&Tag>| tag.and_then(Tag::as_str).map(str::to_owned);
                Data::Head {
                    texture: text(texture.and_then(|property| property.get("value"))),
                    player: text(profile.get("name")),
                }
            }
            DataKind::Shelf | DataKind::Bookshelf => {
                let mut items = vec![None; slots(kind)];
                for stack in list(nbt, "Items").iter().filter_map(Tag::as_compound) {
                    let slot = stack.get("Slot").and_then(Tag::as_i32)?;
                    let Some(place) = usize::try_from(slot)
                        .ok()
                        .and_then(|slot| items.get_mut(slot))
                    else {
                        continue;
                    };
                    *place = Some(Stack {
                        item: Item::from_name(stack.get("id")?.as_str()?)?,
                        count: stack.get("count").and_then(Tag::as_i32).unwrap_or(1),
                        components: components_from_nbt(stack.get("components")),
                    });
                }
                if kind == DataKind::Shelf {
                    let align = nbt.get("align_items_to_bottom").and_then(Tag::as_i32);
                    Data::Shelf {
                        items,
                        align_to_bottom: align.unwrap_or(0) != 0,
                    }
                } else {
                    let last = nbt.get("last_interacted_slot").and_then(Tag::as_i32);
                    Data::Bookshelf {
                        items,
                        last_slot: last.unwrap_or(-1),
                    }
                }
            }
            DataKind::Sign => Data::Sign(Sign {
                front: Side::from_nbt(nbt.get("front_text")),
                back: Side::from_nbt(nbt.get("back_text")),
                waxed: nbt.get("is_waxed").and_then(Tag::as_i32).unwrap_or(0) != 0,
            }),
        };
        data.unless_empty()
    }
}

fn list<'a>(nbt: &'a Compound, key: &str) -> &'a [Tag] {
    match nbt.get(key) {
        Some(Tag::List(list)) => list,
        _ => &[],
    }
}

impl Sign {
    fn json(&self) -> Value {
        let side = |side: &Side| json!({"lines": side.lines, "color": side.color, "glowing": side.glowing});
        json!({"front": side(&self.front), "back": side(&self.back), "waxed": self.waxed})
    }

    /// Every line is a plain string, so no line has a style, click or hover event.
    pub fn nbt(&self) -> Compound {
        let side = |side: &Side| {
            let messages: Vec<Tag> = (side.lines.iter())
                .map(|line| Tag::from(line.as_str()))
                .collect();
            Tag::from(Compound::from_iter([
                ("messages", Tag::from(messages)),
                ("color", Tag::from(side.color.as_str())),
                ("has_glowing_text", Tag::from(side.glowing)),
            ]))
        };
        Compound::from_iter([
            ("front_text", side(&self.front)),
            ("back_text", side(&self.back)),
            ("is_waxed", Tag::from(self.waxed)),
        ])
    }
}

impl Side {
    fn from_nbt(tag: Option<&Tag>) -> Side {
        let Some(nbt) = tag.and_then(Tag::as_compound) else {
            return Side::default();
        };
        let mut side = Side::default();
        for (line, message) in side.lines.iter_mut().zip(list(nbt, "messages")) {
            *line = message.as_str().unwrap_or_default().to_owned();
        }
        if let Some(color) = nbt.get("color").and_then(Tag::as_str) {
            side.color = color.to_owned();
        }
        side.glowing = nbt
            .get("has_glowing_text")
            .and_then(Tag::as_i32)
            .unwrap_or(0)
            != 0;
        side
    }
}

fn items_nbt(items: &[Option<Stack>]) -> Compound {
    let stacks: Vec<Tag> = (items.iter().enumerate())
        .filter_map(|(slot, stack)| {
            let stack = stack.as_ref()?;
            let mut nbt = Compound::from_iter([
                ("Slot", Tag::from(slot as i8)),
                ("id", Tag::from(stack.item.name())),
                ("count", Tag::from(stack.count)),
            ]);
            if !stack.components.is_empty() {
                let components = Value::Object(stack.components.clone());
                nbt.insert("components", component_nbt(&components).ok()?);
            }
            Some(Tag::from(nbt))
        })
        .collect();
    Compound::from_iter([("Items", stacks)])
}

fn stacks(items: &[Option<Stack>]) -> Value {
    let stacks = items.iter().map(|stack| match stack {
        None => Value::Null,
        Some(stack) if stack.components.is_empty() => {
            json!({"id": stack.item.name(), "count": stack.count})
        }
        Some(stack) => {
            json!({"id": stack.item.name(), "count": stack.count, "components": stack.components})
        }
    });
    Value::Array(stacks.collect())
}

fn banner(value: &Map<String, Value>) -> Parsed<Data> {
    only(value, &["patterns"], "Banner data takes patterns only.")?;
    let shape = || "Field patterns takes [pattern, color] pairs.".to_owned();
    let layers = match value.get("patterns") {
        None | Some(Value::Null) => return Err("Missing field patterns.".into()),
        Some(layers) => layers.as_array().ok_or("Field patterns must be a list.")?,
    };
    if layers.len() > MAX_PATTERNS {
        return Err("Field patterns holds at most 16 entries.".into());
    }
    let mut patterns = Vec::new();
    for layer in layers {
        let Some([pattern, color]) = layer.as_array().map(Vec::as_slice) else {
            return Err(shape());
        };
        let (Some(pattern), Some(color)) = (pattern.as_str(), color.as_str()) else {
            return Err(shape());
        };
        let known = namespaced(pattern);
        if BANNER_PATTERNS.binary_search(&known.as_str()).is_err() {
            return Err(format!("Unknown banner pattern: {pattern}"));
        }
        let dye = color.to_ascii_lowercase();
        if !DYES.contains(&dye.as_str()) {
            return Err(format!("Unknown banner color: {color}"));
        }
        patterns.push(Pattern {
            pattern: known,
            color: dye,
        });
    }
    Ok(Data::Banner(patterns))
}

fn head(value: &Map<String, Value>) -> Parsed<Data> {
    only(
        value,
        &["texture", "player"],
        "Head data takes texture and player only.",
    )?;
    let field = |name: &str, max: usize| match value.get(name) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(text)) => {
            if text.trim().is_empty() || text.encode_utf16().count() > max {
                return Err(format!("Field {name} must be 1–{max} characters."));
            }
            Ok(Some(text.clone()))
        }
        Some(_) => Err(format!("Field {name} must be a string.")),
    };
    Ok(Data::Head {
        texture: field("texture", MAX_TEXTURE)?,
        player: field("player", 16)?,
    })
}

fn storage(kind: DataKind, value: &Map<String, Value>) -> Parsed<Data> {
    let shape = || "Invalid shelf data fields or slot count.".to_owned();
    let extra = if kind == DataKind::Shelf {
        "align_items_to_bottom"
    } else {
        "last_interacted_slot"
    };
    only(value, &["items", extra], &shape())?;
    let list = value
        .get("items")
        .and_then(Value::as_array)
        .ok_or_else(shape)?;
    if list.len() > slots(kind) {
        return Err(shape());
    }
    let mut items = Vec::new();
    for item in list {
        items.push(match item {
            Value::Null => None,
            Value::Object(item) => Some(stack(kind, item)?),
            _ => return Err("Shelf items take id and count only.".into()),
        });
    }
    items.resize(slots(kind), None);
    if kind == DataKind::Shelf {
        let align_to_bottom = match value.get(extra) {
            None => false,
            Some(align) => align
                .as_bool()
                .ok_or("align_items_to_bottom must be boolean.")?,
        };
        return Ok(Data::Shelf {
            items,
            align_to_bottom,
        });
    }
    let last_slot = match value.get(extra) {
        None => -1,
        Some(slot) => (slot.as_i64())
            .filter(|slot| (-1..=5).contains(slot))
            .ok_or("last_interacted_slot must be -1..5.")? as i32,
    };
    Ok(Data::Bookshelf { items, last_slot })
}

fn stack(kind: DataKind, value: &Map<String, Value>) -> Parsed<Stack> {
    only(
        value,
        &["id", "count", "components"],
        "Unsupported shelf item field.",
    )?;
    let unknown = || "Unknown shelf item or invalid count.".to_owned();
    let id = value
        .get("id")
        .and_then(Value::as_str)
        .ok_or_else(unknown)?;
    let item = Item::from_name(&namespaced(id))
        .filter(|item| *item != Item::AIR)
        .ok_or_else(unknown)?;
    let count = match value.get("count") {
        None => 1,
        Some(count) => count
            .as_i64()
            .ok_or("Shelf counts and slots must be integers.")?,
    };
    let most = if kind == DataKind::Shelf { 99 } else { 1 };
    if !(1..=most).contains(&count) {
        return Err(unknown());
    }
    if kind == DataKind::Bookshelf && !BOOKS.contains(&item) {
        return Err("Chiseled bookshelf slots require books.".into());
    }
    let components = match value.get("components") {
        None => Map::new(),
        Some(Value::Object(components)) => components.clone(),
        Some(_) => return Err("Item components must be an object.".into()),
    };
    check_components(&components)?;
    Ok(Stack {
        item,
        count: count as i32,
        components,
    })
}

fn only(value: &Map<String, Value>, keys: &[&str], message: &str) -> Parsed<()> {
    if value.keys().all(|key| keys.contains(&key.as_str())) {
        Ok(())
    } else {
        Err(message.to_owned())
    }
}

fn check_components(components: &Map<String, Value>) -> Parsed<()> {
    let size = Value::Object(components.clone()).to_string().len();
    if size > 16_384
        || !components
            .keys()
            .all(|key| COMPONENTS.contains(&key.as_str()))
    {
        return Err("Unsupported or oversized visual item components.".into());
    }
    for (key, value) in components {
        let valid = match key.as_str() {
            "minecraft:dyed_color" => value
                .as_i64()
                .is_some_and(|color| (0..=0xFF_FFFF).contains(&color)),
            "minecraft:enchantment_glint_override" => value.is_boolean(),
            "minecraft:item_model" | "minecraft:base_color" => value.is_string(),
            "minecraft:pot_decorations" => value.as_object().is_some_and(pot_decorations),
            "minecraft:banner_patterns" => value.as_array().is_some_and(|list| list.len() <= 16),
            _ => match value.as_object() {
                Some(profile) => only(
                    profile,
                    &["name", "properties"],
                    "Item profiles take name and properties only.",
                )
                .map(|()| true)?,
                None => value.is_string(),
            },
        };
        if !valid {
            return Err(format!("Invalid visual component: {key}"));
        }
    }
    component_nbt(&Value::Object(components.clone())).map(|_| ())
}

/// Each side is an item id or `{id, count}`.
fn pot_decorations(sides: &Map<String, Value>) -> bool {
    sides.iter().all(|(side, value)| {
        let id = match value {
            Value::Object(stack) => {
                let count = stack.get("count").is_none_or(|count| {
                    count
                        .as_i64()
                        .is_some_and(|count| (1..=99).contains(&count))
                });
                if !count || only(stack, &["id", "count"], "").is_err() {
                    return false;
                }
                stack.get("id").and_then(Value::as_str)
            }
            value => value.as_str(),
        };
        ["back", "left", "right", "front"].contains(&side.as_str())
            && id.is_some_and(|id| {
                Item::from_name(&namespaced(id)).is_some_and(|item| item != Item::AIR)
            })
    })
}

fn component_nbt(value: &Value) -> Parsed<Tag> {
    Ok(match value {
        Value::Null => return Err("Invalid visual item component value.".into()),
        Value::Bool(value) => Tag::from(*value),
        Value::String(text) => Tag::from(text.as_str()),
        Value::Number(number) => (number.as_i64())
            .and_then(|number| i32::try_from(number).ok())
            .map(Tag::from)
            .ok_or("Visual component numbers must be 32-bit integers.")?,
        Value::Array(values) => {
            let tags = values
                .iter()
                .map(component_nbt)
                .collect::<Parsed<Vec<Tag>>>()?;
            if tags.windows(2).any(|pair| pair[0].id() != pair[1].id()) {
                return Err("Visual component lists require one element type.".into());
            }
            Tag::from(tags)
        }
        Value::Object(fields) => {
            let mut compound = Compound::new();
            for (key, value) in fields {
                compound.insert(key.as_str(), component_nbt(value)?);
            }
            Tag::from(compound)
        }
    })
}

fn components_from_nbt(tag: Option<&Tag>) -> Map<String, Value> {
    let Some(components) = tag.and_then(Tag::as_compound) else {
        return Map::new();
    };
    (components.iter())
        .map(|(key, value)| {
            let value = match key {
                "minecraft:enchantment_glint_override" => json!(value.as_i32() != Some(0)),
                _ => json_of(value),
            };
            (key.to_owned(), value)
        })
        .collect()
}

fn json_of(tag: &Tag) -> Value {
    match tag {
        Tag::String(text) => json!(text),
        Tag::List(list) => list.iter().map(json_of).collect(),
        Tag::Compound(compound) => {
            let fields = compound
                .iter()
                .map(|(key, value)| (key.to_owned(), json_of(value)));
            Value::Object(fields.collect())
        }
        number => json!(number.as_i32()),
    }
}

fn sign(value: &Map<String, Value>) -> Parsed<Sign> {
    if let Some(key) =
        (value.keys()).find(|key| !["front", "back", "waxed"].contains(&key.as_str()))
    {
        return Err(format!("Sign data takes front, back and waxed, not {key}."));
    }
    Ok(Sign {
        front: side(value, "front")?,
        back: side(value, "back")?,
        waxed: boolean(value, "waxed", "waxed")?,
    })
}

fn side(sign: &Map<String, Value>, name: &str) -> Parsed<Side> {
    let Some(Value::Object(side)) = sign.get(name) else {
        return Err(format!(
            "Field {name} must be an object with lines, color and glowing."
        ));
    };
    if let Some(key) =
        (side.keys()).find(|key| !["lines", "color", "glowing"].contains(&key.as_str()))
    {
        return Err(format!(
            "Field {name} takes lines, color and glowing, not {key}."
        ));
    }
    let list = side
        .get("lines")
        .and_then(Value::as_array)
        .filter(|lines| lines.len() == 4);
    let list =
        list.ok_or_else(|| format!("Field {name}.lines must be a list of exactly 4 strings."))?;
    let mut lines: [String; 4] = Default::default();
    for (i, (line, value)) in lines.iter_mut().zip(list).enumerate() {
        let text = value.as_str();
        let text =
            text.ok_or_else(|| format!("Line {} of {name} must be a plain string.", i + 1))?;
        if let Some(problem) = line_problem(text) {
            return Err(format!("Line {} of {name} {problem}.", i + 1));
        }
        *line = text.to_owned();
    }
    let color = side
        .get("color")
        .and_then(Value::as_str)
        .filter(|color| DYES.contains(color));
    let color = color.ok_or_else(|| {
        let got = side
            .get("color")
            .map_or("nothing".to_owned(), Value::to_string);
        format!(
            "Field {name}.color must be one of {}; got {got}.",
            DYES.join(", ")
        )
    })?;
    Ok(Side {
        lines,
        color: color.to_owned(),
        glowing: boolean(side, "glowing", &format!("{name}.glowing"))?,
    })
}

fn boolean(object: &Map<String, Value>, key: &str, name: &str) -> Parsed<bool> {
    let value = object.get(key).and_then(Value::as_bool);
    value.ok_or_else(|| format!("Field {name} must be true or false."))
}

fn line_problem(line: &str) -> Option<String> {
    if line.chars().count() > MAX_LINE {
        return Some(format!("is longer than {MAX_LINE} characters"));
    }
    line.chars().find_map(|character| match character {
        '§' => Some("holds the formatting sign §".to_owned()),
        character if character.is_control() => Some(format!(
            "holds the control character U+{:04X}",
            character as u32
        )),
        _ => None,
    })
}

/// The error of a commit whose data at `position` is wrong.
pub fn invalid(position: &str, problem: &str) -> Error {
    Error::new(
        "invalid_data",
        format!("Invalid block-entity data at {position}: {problem}"),
    )
}
