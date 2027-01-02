//! The block of a command: simc's argument, which knows vanilla's, with the custom blocks.

use std::collections::HashMap;
use std::sync::{Arc, LazyLock};

use simc::commands::arguments::{
    ArgumentType, BlockStateArgument, block, suggest_into, suggest_resource,
};
use simc::commands::{CommandContext, CommandError, StringReader, Suggestions, SuggestionsBuilder};
use simc::data::CommandArgumentType;
use simc::proto::{ArgumentParser, Registries};

use crate::block::Block;
use crate::custom::{CustomBlock, CustomState, custom_blocks};

// Numeric IDs and metadata from FAWE 2.16.1's block registry, with current state names.
// These are pre-flattening IDs, unrelated to the current protocol's state numbers.
static LEGACY: LazyLock<HashMap<&'static str, &'static str>> = LazyLock::new(|| {
    include_str!("legacy.tsv")
        .lines()
        .map(|line| line.split_once('\t').unwrap())
        .collect()
});

pub fn legacy(text: &str) -> Option<&'static str> {
    if let Some((id, meta)) = text.split_once(':') {
        if meta.parse::<u8>().ok()? > 15 {
            return None;
        }
        id.parse::<u8>().ok()?;
        return LEGACY.get(text).copied();
    }
    let id = text.parse::<u8>().ok()?;
    LEGACY
        .get(format!("{id}:0").as_str())
        .copied()
        .or(match id {
            50 => Some("torch"),
            54 => Some("chest"),
            61 => Some("furnace"),
            62 => Some("furnace[lit=true]"),
            65 => Some("ladder"),
            68 => Some("oak_wall_sign"),
            75 => Some("redstone_torch[lit=false]"),
            76 => Some("redstone_torch"),
            90 => Some("nether_portal"),
            130 => Some("ender_chest"),
            146 => Some("trapped_chest"),
            177 => Some("white_wall_banner"),
            _ => None,
        })
}

pub struct BlockArgument(BlockStateArgument<Block>, bool);

impl BlockArgument {
    pub fn replacement(mut self) -> Self {
        self.1 = true;
        self
    }
}

/// A block by its name, with a part of its properties or without.
pub fn any_block(registries: &Arc<Registries>) -> BlockArgument {
    BlockArgument(block(registries.clone()), false)
}

/// The custom block that a text starts with, and whether its properties follow.
fn custom(text: &str) -> Option<(&'static CustomBlock, bool)> {
    let (name, properties) = text
        .split_once('[')
        .map_or((text, false), |(name, _)| (name, true));
    Some((CustomBlock::named(name)?, properties))
}

impl<S> ArgumentType<S> for BlockArgument {
    type Value = Block;

    fn can_merge(&self, other: &Self) -> bool {
        self.1 == other.1 && ArgumentType::<S>::can_merge(&self.0, &other.0)
    }

    fn parse(&self, reader: &mut StringReader) -> Result<Block, CommandError> {
        if self.1 && reader.remaining().starts_with('^') {
            reader.set_cursor(reader.cursor() + 1);
        }
        let text = reader.remaining().split(' ').next().unwrap_or_default();
        if let Some(name) = legacy(text) {
            let block = Block::parse(&format!("minecraft:{name}"))
                .ok_or_else(|| CommandError::custom(format!("Unknown block {text}")))?;
            reader.set_cursor(reader.cursor() + text.len());
            return Ok(block);
        }
        let Some((block, _)) = custom(text) else {
            return ArgumentType::<S>::parse(&self.0, reader);
        };
        let Some(found) = Block::parse(text) else {
            let name = &block.name;
            return Err(CommandError::custom(format!("{name} has no state {text}")));
        };
        // A name that was read is ASCII.
        let end = reader.cursor() + text.len();
        reader.set_cursor(end);
        Ok(found)
    }

    fn list_suggestions(
        &self,
        context: &CommandContext<S>,
        mut builder: SuggestionsBuilder,
    ) -> Suggestions {
        if let Some((block, true)) = custom(builder.remaining()) {
            suggest_into(block.states().map(CustomState::name), &mut builder);
            return builder.build();
        }
        let names = custom_blocks().iter().map(|block| block.name.as_str());
        let own = suggest_resource(names, builder.clone());
        let vanilla = self.0.list_suggestions(context, builder);
        if own.is_empty() {
            return vanilla;
        }
        // A client is sent the first thousand, which vanilla's blocks alone fill.
        let all = [own.list(), vanilla.list()].concat();
        Suggestions::new(own.range(), all)
    }

    fn examples(&self) -> Vec<String> {
        ArgumentType::<S>::examples(&self.0)
    }

    fn parser(&self) -> ArgumentParser {
        // Vanilla's block parser rejects numeric IDs and the ^ prefix before sending.
        ArgumentParser::Raw {
            kind: CommandArgumentType::SCORE_HOLDER,
            properties: vec![0],
        }
    }

    fn asks_server(&self) -> bool {
        true
    }
}
