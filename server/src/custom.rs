//! Blocks that vanilla doesn't have. `blocks.json` names them, and each of their states looks like a
//! vanilla one.

use std::cmp::Reverse;
use std::collections::HashMap;
use std::fmt;
use std::ops::Range;
use std::path::Path;
use std::sync::OnceLock;

use serde::Deserialize;
use serde::de::{Deserializer, MapAccess, Visitor};
use serde_json::value::RawValue;
use simc::data::{BlockState, Ident};

use crate::block::{parse_state, state_name};

/// The file in the data folder that names the custom blocks.
const FILE: &str = "blocks.json";
/// The most states that all custom blocks have together.
const MOST: usize = 1 << 16;

static BLOCKS: OnceLock<CustomBlocks> = OnceLock::new();

/// All custom blocks of the server, sorted by name.
#[derive(Debug, Default)]
pub struct CustomBlocks {
    blocks: Vec<CustomBlock>,
    states: Vec<State>,
    by_name: HashMap<String, usize>,
}

#[derive(Debug)]
pub struct CustomBlock {
    pub name: Ident,
    /// Each property with its values, the default first. Sorted by name.
    pub properties: Vec<(String, Vec<String>)>,
    /// The numbers of its states. The last property changes first, so the first state is the default.
    states: Range<usize>,
}

#[derive(Debug)]
struct State {
    name: String,
    look: BlockState,
    block: usize,
}

/// A state of a custom block, by its number.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct CustomState(u16);

/// The custom blocks there are: none before [`set`].
pub fn custom_blocks() -> &'static [CustomBlock] {
    BLOCKS.get().map_or(&[], |all| &all.blocks)
}

/// Makes these the custom blocks of the server. Only the first call counts, as blocks refer to them.
pub fn set(blocks: CustomBlocks) {
    let _ = BLOCKS.set(blocks);
}

/// Reads the custom blocks from `file`, or from the data folder if that has any.
pub fn read(data: &Path, file: Option<&Path>) -> Result<CustomBlocks, String> {
    let path = file.map_or_else(|| data.join(FILE), Path::to_owned);
    if file.is_none() && !path.exists() {
        return Ok(CustomBlocks::default());
    }
    let text = std::fs::read_to_string(&path)
        .map_err(|error| format!("{} can't be read: {error}", path.display()))?;
    CustomBlocks::parse(&text).map_err(|problem| format!("{}: {problem}", path.display()))
}

impl CustomBlock {
    pub fn named(name: &str) -> Option<&'static CustomBlock> {
        let all = BLOCKS.get()?;
        Some(&all.blocks[*all.by_name.get(name)?])
    }

    /// The state with these properties. Those left out have their default. Fails with the name of a
    /// property whose value it doesn't have, or with `properties` for a property it doesn't have.
    pub fn state<'a>(
        &'static self,
        given: impl IntoIterator<Item = (&'a str, &'a str)>,
    ) -> Result<CustomState, &'static str> {
        let mut chosen = vec![0; self.properties.len()];
        for (name, value) in given {
            let place = self.properties.iter().position(|(known, _)| known == name);
            let place = place.ok_or("properties")?;
            let (name, values) = &self.properties[place];
            chosen[place] =
                (values.iter().position(|known| known == value)).ok_or(name.as_str())?;
        }
        let sizes = self.properties.iter().map(|(_, values)| values.len());
        let offset = sizes.zip(chosen).fold(0, |at, (size, i)| at * size + i);
        Ok(CustomState((self.states.start + offset) as u16))
    }

    /// Every state, the default first.
    pub fn states(&self) -> impl Iterator<Item = CustomState> + use<> {
        self.states.clone().map(|state| CustomState(state as u16))
    }
}

impl CustomState {
    fn get(self) -> &'static State {
        &BLOCKS.get().expect("a state comes from them").states[usize::from(self.0)]
    }

    /// `rpg:lamp[lit=true]`, with every property.
    pub fn name(self) -> &'static str {
        &self.get().name
    }

    /// Its properties as `lit=true`, sorted.
    pub fn properties(self) -> impl Iterator<Item = &'static str> {
        let inside = self.name().split_once('[').map_or("", |(_, rest)| rest);
        let pairs = inside.trim_end_matches(']').split(',');
        pairs.filter(|pair| !pair.is_empty())
    }

    pub fn look(self) -> BlockState {
        self.get().look
    }

    pub fn block(self) -> &'static CustomBlock {
        &custom_blocks()[self.get().block]
    }

    /// The state of the same block that looks like `look`. Of several it is the one that has most
    /// properties as this one.
    pub fn looking_like(self, look: BlockState) -> Option<CustomState> {
        if self.look() == look {
            return Some(self);
        }
        let shared = |other: &CustomState| {
            let pairs = self.properties().zip(other.properties());
            pairs.filter(|(a, b)| a == b).count()
        };
        let looking = self.block().states().filter(|state| state.look() == look);
        looking.min_by_key(|state| (Reverse(shared(state)), state.name()))
    }
}

/// The entries of a JSON object in their order. A key that is there twice is kept twice.
#[derive(Debug)]
struct Entries<T>(Vec<(String, T)>);

impl<T> Default for Entries<T> {
    fn default() -> Entries<T> {
        Entries(Vec::new())
    }
}

impl<'de, T: Deserialize<'de>> Deserialize<'de> for Entries<T> {
    fn deserialize<D: Deserializer<'de>>(source: D) -> Result<Entries<T>, D::Error> {
        struct Object<T>(std::marker::PhantomData<T>);
        impl<'de, T: Deserialize<'de>> Visitor<'de> for Object<T> {
            type Value = Entries<T>;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("an object")
            }

            fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Entries<T>, A::Error> {
                let mut entries = Vec::new();
                while let Some(entry) = map.next_entry()? {
                    entries.push(entry);
                }
                Ok(Entries(entries))
            }
        }
        source.deserialize_map(Object(std::marker::PhantomData))
    }
}

/// A block as the file has it.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Definition {
    #[serde(default)]
    properties: Entries<Vec<String>>,
    looks_like: Looks,
}

#[derive(Deserialize)]
#[serde(
    untagged,
    expecting = "looks_like must be a vanilla state, or an object from properties to vanilla states"
)]
enum Looks {
    Same(String),
    Each(Entries<String>),
}

impl CustomBlocks {
    /// Reads the text of a `blocks.json`. An error names the block and what to change.
    pub fn parse(text: &str) -> Result<CustomBlocks, String> {
        let entries: Entries<Box<RawValue>> = serde_json::from_str(text)
            .map_err(|error| format!("it isn't a JSON object of blocks: {error}"))?;
        let mut entries = entries.0;
        entries.sort_by(|(a, _), (b, _)| a.cmp(b));
        let mut all = CustomBlocks::default();
        for (name, definition) in entries {
            (all.add(&name, definition.get())).map_err(|problem| format!("{name}: {problem}"))?;
        }
        Ok(all)
    }

    fn add(&mut self, name: &str, definition: &str) -> Result<(), String> {
        let id = Ident::new(name).map_err(|error| error.to_string())?;
        if !name.contains(':') || id.namespace() == "minecraft" {
            return Err("give it a namespace of its own, as in better_ores:jade_ore".into());
        }
        if self.by_name.contains_key(name) {
            return Err("it is there twice; remove one".into());
        }
        let Definition {
            properties: Entries(mut properties),
            looks_like,
        } = serde_json::from_str(definition).map_err(|error| error.to_string())?;
        properties.sort_by(|(a, _), (b, _)| a.cmp(b));
        check_properties(&properties)?;
        let sizes = properties.iter().map(|(_, values)| values.len());
        let count = sizes.fold(1, usize::saturating_mul);
        let start = self.states.len();
        if count > MOST - start {
            return Err(format!(
                "all custom blocks have at most {MOST} states together; take properties or values \
                 out"
            ));
        }
        let looks = Look::all(looks_like, &properties)?;
        for number in 0..count {
            let mut rest = number;
            let mut values: Vec<(&str, &str)> = Vec::with_capacity(properties.len());
            for (property, all) in properties.iter().rev() {
                values.push((property, &all[rest % all.len()]));
                rest /= all.len();
            }
            values.reverse();
            let pairs: Vec<String> = (values.iter())
                .map(|(property, value)| format!("{property}={value}"))
                .collect();
            let look = looks.iter().find(|look| look.matches(&values));
            let look = look.ok_or_else(|| {
                let pairs = pairs.join(",");
                format!("the state {pairs} has no look; add a key for it to looks_like")
            })?;
            let name = if pairs.is_empty() {
                name.to_owned()
            } else {
                format!("{name}[{}]", pairs.join(","))
            };
            self.states.push(State {
                name,
                look: look.state,
                block: self.blocks.len(),
            });
        }
        self.by_name.insert(name.to_owned(), self.blocks.len());
        self.blocks.push(CustomBlock {
            name: id,
            properties,
            states: start..start + count,
        });
        Ok(())
    }
}

/// `properties` are sorted.
fn check_properties(properties: &[(String, Vec<String>)]) -> Result<(), String> {
    let check = |what: &str, word: &str| {
        let allowed = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_';
        if word.is_empty() || !word.chars().all(allowed) {
            return Err(format!("{what} \"{word}\" must be of a-z, 0-9 and _"));
        }
        Ok(())
    };
    if let Some(two) = properties.windows(2).find(|two| two[0].0 == two[1].0) {
        return Err(format!(
            "the property {} is there twice; remove one",
            two[0].0
        ));
    }
    for (name, values) in properties {
        check("the property", name)?;
        if values.is_empty() {
            return Err(format!("the property {name} has no values; give it some"));
        }
        for (i, value) in values.iter().enumerate() {
            check(&format!("the value of {name}"), value)?;
            if values[..i].contains(value) {
                return Err(format!("the property {name} has {value} twice; remove one"));
            }
        }
    }
    Ok(())
}

/// What the states with some values look like.
struct Look {
    values: Vec<(String, String)>,
    state: BlockState,
}

impl Look {
    fn all(looks: Looks, properties: &[(String, Vec<String>)]) -> Result<Vec<Look>, String> {
        let entries = match looks {
            Looks::Same(state) => {
                return Ok(vec![Look {
                    values: Vec::new(),
                    state: vanilla(&state)?,
                }]);
            }
            Looks::Each(Entries(entries)) => entries,
        };
        let look = |(key, state): (String, String)| {
            let values = (key.split(','))
                .map(|pair| {
                    let (name, value) = pair.split_once('=').ok_or_else(|| {
                        format!(
                            "the key \"{key}\" of looks_like must be property=value pairs with \
                             commas between them"
                        )
                    })?;
                    let known = properties.iter().find(|(known, _)| known == name);
                    if !known.is_some_and(|(_, values)| values.iter().any(|one| one == value)) {
                        return Err(format!(
                            "the key \"{key}\" of looks_like has {pair}, which isn't in properties"
                        ));
                    }
                    Ok((name.to_owned(), value.to_owned()))
                })
                .collect::<Result<_, String>>()?;
            let state = vanilla(&state)?;
            Ok(Look { values, state })
        };
        entries.into_iter().map(look).collect()
    }

    fn matches(&self, values: &[(&str, &str)]) -> bool {
        let mut wanted = self.values.iter();
        wanted.all(|(name, value)| values.contains(&(name.as_str(), value.as_str())))
    }
}

fn vanilla(name: &str) -> Result<BlockState, String> {
    parse_state(name).ok_or_else(|| {
        format!(
            "it looks like {name}, which isn't a vanilla state; give one such as {}",
            state_name(BlockState::OAK_LOG)
        )
    })
}
