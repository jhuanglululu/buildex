//! The block type of every store, patch, save and packet: a vanilla state, with the data a script
//! can write, or a state of a custom block.

use std::collections::HashMap;
use std::sync::{Arc, LazyLock};

use simc::data::{Block as Kind, BlockEntityKind, BlockState, Ident, Properties};
use simc::nbt::Compound;
use simc::proto::{LoadError, Registries, SavedBlock};
use simc::world::{ClientBlock, ClientBlockEntity};

use crate::custom::{CustomBlock, CustomState};
use crate::data::Data;

/// A block. `data` is `None` when the block is as if it was just placed, so two blocks are equal
/// exactly when they look the same and have the same name.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Block {
    /// How it looks to clients, light and shapes. For a vanilla block that is what it is.
    pub state: BlockState,
    /// What it is, if vanilla doesn't have it. Such a block has no data.
    pub custom: Option<CustomState>,
    pub data: Option<Arc<Data>>,
}

impl Block {
    pub const AIR: Block = Block {
        state: BlockState::AIR,
        custom: None,
        data: None,
    };

    pub fn new(state: BlockState, data: Option<Data>) -> Block {
        Block {
            state,
            custom: None,
            data: data.map(Arc::new),
        }
    }

    /// The block of a name like [`name`](Self::name)'s. Properties can be left out or be in any order.
    pub fn parse(name: &str) -> Option<Block> {
        let (id, properties) = name.split_once('[').unwrap_or((name, "]"));
        let Some(block) = CustomBlock::named(id) else {
            return parse_state(name).map(Block::from);
        };
        let pairs = properties.strip_suffix(']')?.split(',');
        let pairs: Option<Vec<(&str, &str)>> = (pairs.filter(|pair| !pair.is_empty()))
            .map(|pair| pair.split_once('='))
            .collect();
        block.state(pairs?).ok().map(Block::from)
    }

    /// `rpg:lamp[lit=true]`: its state with every property.
    pub fn name(&self) -> &'static str {
        (self.custom).map_or_else(|| state_name(self.state), CustomState::name)
    }

    /// Whether nothing is there. A custom block that looks like air is something.
    pub fn is_air(&self) -> bool {
        self.custom.is_none() && self.state.is_air()
    }

    /// Whether both are states of one block.
    pub fn is_same_kind(&self, other: &Block) -> bool {
        match (self.custom, other.custom) {
            (None, None) => self.state.block() == other.state.block(),
            (Some(one), Some(other)) => std::ptr::eq(one.block(), other.block()),
            _ => false,
        }
    }

    /// The data that a script can read and write here, if any.
    pub fn data_kind(&self) -> Option<DataKind> {
        (self.custom.is_none())
            .then(|| DataKind::of(self.state))
            .flatten()
    }
}

impl From<BlockState> for Block {
    fn from(state: BlockState) -> Block {
        Block::new(state, None)
    }
}

impl From<CustomState> for Block {
    fn from(custom: CustomState) -> Block {
        Block {
            state: custom.look(),
            custom: Some(custom),
            data: None,
        }
    }
}

impl ClientBlock for Block {
    fn client_state(&self) -> BlockState {
        self.state
    }

    fn block_entity(&self) -> Option<ClientBlockEntity> {
        let kind = self.state.block_entity_kind()?;
        Some(match &self.data {
            Some(data) => ClientBlockEntity::new(kind, data.nbt()),
            None => ClientBlockEntity::empty(kind),
        })
    }

    fn same_block_entity(&self, other: &Self) -> bool {
        self.state.block_entity_kind() == other.state.block_entity_kind() && self.data == other.data
    }
}

impl SavedBlock for Block {
    const IDS: &'static [&'static str] = <BlockState as SavedBlock>::IDS;

    fn save(&self, registries: &Registries) -> (Ident, Properties, Option<Compound>) {
        if let Some(custom) = self.custom {
            let properties = (custom.properties())
                .filter_map(|pair| pair.split_once('='))
                .collect();
            return (custom.block().name.clone(), properties, None);
        }
        let (id, properties, entity) = self.state.save(registries);
        (
            id,
            properties,
            self.data.as_ref().map(|data| data.nbt()).or(entity),
        )
    }

    fn load(
        id: &Ident,
        properties: &Properties,
        entity: Option<&Compound>,
        registries: &Registries,
    ) -> Result<Block, LoadError> {
        if let Some(block) = CustomBlock::named(id.as_str()) {
            let state = block.state(properties.iter());
            return (state.map(Block::from)).map_err(|field| LoadError::InvalidField { field });
        }
        let state = BlockState::load(id, properties, None, registries)?;
        let data = match (DataKind::of(state), entity) {
            (Some(kind), Some(entity)) => Data::from_nbt(kind, entity),
            _ => None,
        };
        Ok(Block::new(state, data))
    }
}

/// The blocks whose data a script can read and write.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DataKind {
    Banner,
    Head,
    Shelf,
    Bookshelf,
    Sign,
}

impl DataKind {
    pub fn of(state: BlockState) -> Option<DataKind> {
        Some(match state.block_entity_kind()? {
            BlockEntityKind::BANNER => DataKind::Banner,
            BlockEntityKind::SKULL => DataKind::Head,
            BlockEntityKind::SHELF => DataKind::Shelf,
            BlockEntityKind::CHISELED_BOOKSHELF => DataKind::Bookshelf,
            BlockEntityKind::SIGN | BlockEntityKind::HANGING_SIGN => DataKind::Sign,
            _ => return None,
        })
    }
}

/// Every state's full name by its id, and back.
struct Names {
    by_id: Vec<Box<str>>,
    by_name: HashMap<Box<str>, BlockState>,
}

static NAMES: LazyLock<Names> = LazyLock::new(|| {
    let states: Vec<BlockState> = blocks().flat_map(Kind::states).collect();
    let size = states.iter().map(|state| state.id() as usize + 1).max();
    let mut by_id = vec![Box::default(); size.unwrap_or(0)];
    let mut by_name = HashMap::with_capacity(states.len());
    for state in states {
        let properties: Vec<String> = state
            .properties()
            .map(|(name, value)| format!("{name}={value}"))
            .collect();
        let block = state.block().name();
        let name = if properties.is_empty() {
            block.to_owned()
        } else {
            format!("{block}[{}]", properties.join(","))
        };
        by_id[state.id() as usize] = name.clone().into_boxed_str();
        by_name.insert(name.into_boxed_str(), state);
    }
    Names { by_id, by_name }
});

/// Every block, by id.
pub fn blocks() -> impl Iterator<Item = Kind> {
    (0..).map_while(Kind::from_id)
}

/// `minecraft:oak_stairs[facing=north,half=bottom,shape=straight,waterlogged=false]`.
pub fn state_name(state: BlockState) -> &'static str {
    &NAMES.by_id[state.id() as usize]
}

/// The state of a name like [`state_name`]'s. Properties can be left out or be in any order.
pub fn parse_state(name: &str) -> Option<BlockState> {
    if let Some(state) = NAMES.by_name.get(name) {
        return Some(*state);
    }
    if !name.starts_with("minecraft:") {
        return None;
    }
    let Some((block, properties)) = name.split_once('[') else {
        return BlockState::from_name(name, &[]);
    };
    let properties: Option<Vec<(&str, &str)>> = (properties.strip_suffix(']')?.split(','))
        .map(|property| property.split_once('='))
        .collect();
    BlockState::from_name(block, &properties?)
}
