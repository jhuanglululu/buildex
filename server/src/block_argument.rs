//! The block of a command: simc's argument, which knows vanilla's, with the custom blocks.

use std::sync::Arc;

use simc::commands::arguments::{
    ArgumentType, BlockStateArgument, block, suggest_into, suggest_resource,
};
use simc::commands::{CommandContext, CommandError, StringReader, Suggestions, SuggestionsBuilder};
use simc::data::CommandArgumentType;
use simc::proto::{ArgumentParser, Registries};

use crate::block::Block;
use crate::custom::{CustomBlock, CustomState, custom_blocks};

pub struct BlockArgument(BlockStateArgument<Block>);

/// A block by its name, with a part of its properties or without.
pub fn any_block(registries: &Arc<Registries>) -> BlockArgument {
    BlockArgument(block(registries.clone()))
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
        ArgumentType::<S>::can_merge(&self.0, &other.0)
    }

    fn parse(&self, reader: &mut StringReader) -> Result<Block, CommandError> {
        let text = reader.remaining().split(' ').next().unwrap_or_default();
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
        if custom_blocks().is_empty() {
            return ArgumentType::<S>::parser(&self.0);
        }
        // The client reads only vanilla's blocks. This one takes any text up to a space.
        ArgumentParser::Raw {
            kind: CommandArgumentType::SCORE_HOLDER,
            properties: vec![0],
        }
    }

    fn asks_server(&self) -> bool {
        !custom_blocks().is_empty()
    }
}
