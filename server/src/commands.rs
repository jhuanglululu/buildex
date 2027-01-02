//! What players can type.

use std::sync::Arc;

use simc::commands::arguments::Coordinates;
use simc::commands::arguments::{
    ArgumentType, block_pos, greedy_string, integer, suggest, suggest_into, time, vec3, word,
};
use simc::commands::{
    ArgKey, CommandContext, CommandDispatcher, CommandError, StringReader, Suggestions,
    SuggestionsBuilder,
};
use simc::data::{CommandArgumentType, Direction, Rotation, Vec3};
use simc::proto::{ArgumentParser, Registries};

use crate::block::Block;
use crate::block_argument::any_block;
use crate::data::DYES;
use crate::edit::{Command as Edit, Mask, property_names};
use crate::flat::Kind;
use crate::protocol::{Site, Teleport};
use crate::regions::Target;
use crate::selection::Adjust;

/// What a command reads while it is typed.
#[derive(Clone)]
pub struct Source {
    pub at: Vec3,
    pub rotation: Rotation,
    pub names: Arc<Names>,
}

/// The names to suggest.
pub struct Names {
    worlds: Vec<String>,
    worktrees: Vec<String>,
    regions: Vec<String>,
    /// Without the last changes, which can only be shown and hidden.
    stored: Vec<String>,
    /// Those of them that a player can save under: not what scripts saved on worktrees.
    plain: Vec<String>,
    /// All tags with a `#`.
    tags: Vec<String>,
    /// Those that a player can set, with a `#`.
    manual: Vec<String>,
}

impl Names {
    pub fn new(site: &Site, worlds: &[String]) -> Names {
        let regions = site.regions.list(&site.world);
        let stored = regions.iter().filter(|region| !region.is_last_change());
        let stored: Vec<String> = stored.map(|region| region.name.clone()).collect();
        let plain = stored.iter().filter(|name| !name.contains('+'));
        let hashed = |tags: Vec<String>| {
            let mut tags: Vec<String> = tags.into_iter().map(|tag| format!("#{tag}")).collect();
            tags.sort();
            tags.dedup();
            tags
        };
        Names {
            worlds: worlds.to_vec(),
            worktrees: site.world.worktrees.keys().cloned().collect(),
            plain: plain.cloned().collect(),
            stored,
            tags: hashed(
                regions
                    .iter()
                    .flat_map(|region| region.all_tags())
                    .collect(),
            ),
            manual: hashed(
                regions
                    .iter()
                    .flat_map(|region| region.tags.clone())
                    .collect(),
            ),
            regions: regions.into_iter().map(|region| region.name).collect(),
        }
    }
}

#[derive(Clone)]
pub enum Command {
    Edit(Edit),
    Size,
    ToggleDiff,
    Feedback(String),
    SelectRegion(String),
    View(String),
    Leave,
    Worktrees,
    Region(Region),
    /// Go into the region of this name.
    Enter(String),
    Teleport(Teleport),
    /// Go somewhere without a word.
    Fly(Vec3),
    /// Go from creative to spectator mode, or back.
    SwitchMode,
    /// Open a scratch, or close it and take back what is in it.
    Scratch,
    /// Close the scratch and keep what is in it.
    ApplyScratch,
    Time(Time),
    World(World),
    Memory,
}

/// Times are in ticks.
#[derive(Clone, Copy)]
pub enum Time {
    Say,
    Set(i32),
    Add(i32),
}

#[derive(Clone)]
pub enum World {
    List,
    Go(String),
    Create { name: String, kind: Kind },
}

#[derive(Clone)]
pub enum Region {
    Put {
        name: String,
        tags: Vec<String>,
        color: Option<String>,
    },
    List {
        tag: Option<String>,
        page: usize,
    },
    Here {
        page: usize,
    },
    Rule {
        show: bool,
        target: Target,
    },
    Tag {
        name: String,
        add: Vec<String>,
        remove: Vec<String>,
    },
    Remove(Target),
}

pub type Dispatcher = CommandDispatcher<Source, Command>;
type Context = CommandContext<Source>;
type Ran = Result<Command, CommandError>;

const POSITION: ArgKey<Coordinates> = ArgKey::new("position");
const BLOCK: ArgKey<Block> = ArgKey::new("block");
const FROM: ArgKey<Block> = ArgKey::new("from");
const COUNT: ArgKey<i32> = ArgKey::new("count");
const DEGREES: ArgKey<i32> = ArgKey::new("degrees");
const DIRECTION: ArgKey<String> = ArgKey::new("direction");
const NAME: ArgKey<String> = ArgKey::new("name");
const REST: ArgKey<String> = ArgKey::new("rest");
const PAGE: ArgKey<i32> = ArgKey::new("page");
const TIME: ArgKey<i32> = ArgKey::new("time");
/// The times with a name, as vanilla has them.
const TIMES: [(&str, i32); 4] = [
    ("day", 1000),
    ("noon", 6000),
    ("night", 13000),
    ("midnight", 18000),
];
const DIRECTIONS: [&str; 6] = ["north", "east", "south", "west", "up", "down"];

fn wrong<T>(message: String) -> Result<T, CommandError> {
    Err(CommandError::custom(message))
}

/// Suggests for the last word of a text of several.
fn last_word<I>(builder: SuggestionsBuilder, words: I) -> Suggestions
where
    I: IntoIterator,
    I::Item: AsRef<str>,
{
    let before = builder.remaining().rfind(' ').map_or(0, |at| at + 1);
    // Positions are UTF-16 units.
    let before = builder.remaining()[..before].encode_utf16().count();
    let mut builder = builder.create_offset(builder.start() + before);
    suggest_into(words, &mut builder);
    builder.build()
}

fn target(text: &str) -> Target {
    match text.strip_prefix('#') {
        Some(tag) => Target::Tag(tag.to_owned()),
        None if text == "all" => Target::All,
        None => Target::Name(unquoted(text).to_owned()),
    }
}

/// The name of a region: any text up to a space, since Brigadier's words can't hold a `:`. Quotes
/// around it, which Brigadier's own strings need for that, are left out.
struct RegionName;

impl ArgumentType<Source> for RegionName {
    type Value = String;

    fn can_merge(&self, _: &Self) -> bool {
        true
    }

    fn parse(&self, reader: &mut StringReader) -> Result<String, CommandError> {
        let start = reader.remaining();
        let text = start.split(' ').next().unwrap_or_default().to_owned();
        // Positions are UTF-16 units.
        reader.set_cursor(reader.cursor() + text.encode_utf16().count());
        Ok(unquoted(&text).to_owned())
    }

    fn parser(&self) -> ArgumentParser {
        // The client has no parser for this. Its one for score holders takes any text up to a space.
        ArgumentParser::Raw {
            kind: CommandArgumentType::SCORE_HOLDER,
            properties: vec![0],
        }
    }
}

fn unquoted(text: &str) -> &str {
    let inner = text
        .strip_prefix('"')
        .and_then(|text| text.strip_suffix('"'));
    inner.unwrap_or(text)
}

fn put(context: &Context) -> Ran {
    let (mut tags, mut color) = (Vec::new(), None);
    for word in context.try_get(REST).unwrap_or_default().split_whitespace() {
        if let Some(tag) = word.strip_prefix('#') {
            tags.push(tag.to_owned());
        } else if color.is_none() && DYES.contains(&word) {
            color = Some(word.to_owned());
        } else {
            return wrong(format!("Give #tags and one color, not {word}"));
        }
    }
    let name = context.get(NAME);
    Ok(Command::Region(Region::Put { name, tags, color }))
}

fn tag(context: &Context) -> Ran {
    let (mut add, mut remove) = (Vec::new(), Vec::new());
    for word in context.get(REST).split_whitespace() {
        if let Some(tag) = word.strip_prefix('+') {
            add.push(tag.to_owned());
        } else if let Some(tag) = word.strip_prefix('-') {
            remove.push(tag.to_owned());
        } else {
            return wrong(format!("Give +tag or -tag, not {word}"));
        }
    }
    let name = context.get(NAME);
    Ok(Command::Region(Region::Tag { name, add, remove }))
}

fn list(context: &Context) -> Ran {
    let text = context.try_get(REST).unwrap_or_default();
    let mut words = text.split_whitespace().peekable();
    let tag = words
        .next_if(|word| word.starts_with('#'))
        .map(|tag| tag[1..].to_owned());
    let page = words.next().map_or(Ok(1), str::parse);
    match (page, words.next()) {
        (Ok(page), None) if page > 0 => Ok(Command::Region(Region::List { tag, page })),
        _ => wrong(format!("Give one #tag and a page, not {text}")),
    }
}

fn teleport(context: &Context) -> Ran {
    let text = context.get(REST);
    let numbers: Vec<Option<f64>> = text
        .split_whitespace()
        .map(|word| word.parse().ok())
        .collect();
    let (eye, angles) = match numbers[..] {
        [Some(x), Some(y), Some(z)] => ([x, y, z], [None; 2]),
        [Some(x), Some(y), Some(z), yaw, pitch] => ([x, y, z], [yaw, pitch]),
        _ => return wrong("Give x y z and maybe a yaw and a pitch".to_owned()),
    };
    if !eye.iter().all(|value| value.abs() < 3e7) {
        return wrong("That is too far away".to_owned());
    }
    let [yaw, pitch] = angles.map(|angle| angle.filter(|angle| angle.is_finite()));
    Ok(Command::Teleport(Teleport {
        eye,
        yaw: yaw.map(|yaw| yaw as f32),
        pitch: pitch.map(|pitch| pitch.clamp(-90.0, 90.0) as f32),
    }))
}

pub fn dispatcher(registries: &Arc<Registries>) -> Dispatcher {
    let mut commands = Dispatcher::new();
    edits(&mut commands, registries);
    let c = &commands;

    let view = c
        .argument(NAME, word())
        .suggests(|context, builder| suggest(&context.source().names.worktrees, builder))
        .executes(|context| Ok(Command::View(context.get(NAME))));
    let worktree = c
        .literal("worktree")
        .then(c.literal("view").then(view))
        .then(c.literal("leave").executes(|_| Ok(Command::Leave)))
        .then(c.literal("list").executes(|_| Ok(Command::Worktrees)));

    let go = c
        .argument(NAME, word())
        .suggests(|context, builder| suggest(&context.source().names.worlds, builder))
        .executes(|context| Ok(Command::World(World::Go(context.get(NAME)))));
    let create = |kind: Kind| {
        move |context: &Context| {
            let name = context.get(NAME);
            Ok(Command::World(World::Create { name, kind }))
        }
    };
    let created = c
        .argument(NAME, word())
        .executes(create(Kind::Flat))
        .then(c.literal(Kind::Void.name()).executes(create(Kind::Void)));
    let world = c
        .literal("world")
        .executes(|_| Ok(Command::World(World::List)))
        .then(c.literal("create").then(created))
        .then(go);

    let named = |names: fn(&Names) -> &Vec<String>| {
        c.argument(NAME, RegionName)
            .suggests(move |context, builder| suggest(names(&context.source().names), builder))
    };
    let stored = || named(|names| &names.stored);
    let saved = named(|names| &names.plain);
    let options = c
        .argument(REST, greedy_string())
        .suggests(|context, builder| {
            let tags = context.source().names.manual.iter().map(String::as_str);
            last_word(builder, tags.chain(DYES))
        })
        .executes(put);
    let filter = c
        .argument(REST, greedy_string())
        .suggests(|context, builder| last_word(builder, &context.source().names.tags))
        .executes(list);
    let changes = c
        .argument(REST, greedy_string())
        .suggests(|context, builder| {
            let tags = &context.source().names.manual;
            let signed = |sign: char| tags.iter().map(move |tag| format!("{sign}{}", &tag[1..]));
            last_word(builder, signed('+').chain(signed('-')))
        })
        .executes(tag);
    let rule = |name: &'static str, show: bool| {
        let target = c
            .argument(REST, greedy_string())
            .suggests(|context, builder| {
                let names = &context.source().names;
                let all = std::iter::once("all");
                let named = names.regions.iter().chain(&names.tags).map(String::as_str);
                last_word(builder, all.chain(named))
            })
            .executes(move |context| {
                let target = target(context.get(REST).trim());
                Ok(Command::Region(Region::Rule { show, target }))
            });
        c.literal(name).then(target)
    };
    let here = |page: usize| Ok(Command::Region(Region::Here { page }));
    let here_page = c
        .argument(PAGE, integer(1, i32::MAX))
        .executes(move |context| here(context.get(PAGE) as usize));
    let removed = c
        .argument(REST, greedy_string())
        .suggests(|context, builder| {
            let names = &context.source().names;
            last_word(builder, names.stored.iter().chain(&names.tags))
        })
        .executes(|context| {
            let target = target(context.get(REST).trim());
            Ok(Command::Region(Region::Remove(target)))
        });
    let region = c
        .literal("region")
        .then(c.literal("put").then(saved.executes(put).then(options)))
        .then(c.literal("list").executes(list).then(filter))
        .then(rule("show", true))
        .then(rule("hide", false))
        .then(c.literal("tag").then(stored().then(changes)))
        .then(c.literal("here").executes(move |_| here(1)).then(here_page))
        .then(c.literal("remove").then(removed))
        .then(
            c.literal("tp")
                .then(stored().executes(|context| Ok(Command::Enter(context.get(NAME))))),
        );
    let to = c
        .literal("buildex:tp")
        .then(c.argument(REST, greedy_string()).executes(teleport));

    let fly = || {
        c.argument(POSITION, vec3(true)).executes(|context| {
            let Source { at, rotation, .. } = *context.source();
            let to = context.get(POSITION).position(at, rotation);
            if ![to.x, to.y, to.z].iter().all(|side| side.abs() < 3e7) {
                return wrong("That is too far away".to_owned());
            }
            Ok(Command::Fly(to))
        })
    };
    // A client reads real selectors only with an operator's permission level, so `@s` is a word.
    let fly = (c.literal("tp").then(fly())).then(c.literal("@s").then(fly()));
    let mode = c.literal("gm").executes(|_| Ok(Command::SwitchMode));
    let apply = c.literal("apply");
    let token = c
        .argument(NAME, word())
        .executes(|context| Ok(Command::Edit(Edit::ApplyHeld(context.get(NAME)))));
    let axiom = c.literal("axiom").then(apply.then(token));
    let memory = c.literal("memory").executes(|_| Ok(Command::Memory));
    let ticks = |run: fn(i32) -> Time| {
        c.argument(TIME, time(0, i32::MAX))
            .executes(move |context| Ok(Command::Time(run(context.get(TIME)))))
    };
    let mut set = c.literal("set").then(ticks(Time::Set));
    for (name, at) in TIMES {
        set = set.then(
            c.literal(name)
                .executes(move |_| Ok(Command::Time(Time::Set(at)))),
        );
    }
    let time = c
        .literal("time")
        .executes(|_| Ok(Command::Time(Time::Say)))
        .then(set)
        .then(c.literal("add").then(ticks(Time::Add)));

    commands.register(fly);
    commands.register(mode);
    commands.register(axiom);
    commands.register(memory);
    commands.register(time);
    commands.register(world);
    commands.register(worktree);
    commands.register(region);
    commands.register(to);
    commands
}

/// The commands typed with two slashes: the client takes one off.
fn edits(commands: &mut Dispatcher, registries: &Arc<Registries>) {
    let c = &*commands;
    let corner = |name: &'static str, second: bool| {
        let run = move |context: &Context| {
            let Source { at, rotation, .. } = *context.source();
            let position = context.try_get(POSITION);
            let at = position.map(|position| position.block_pos(at, rotation));
            Ok(Command::Edit(Edit::Corner { second, at }))
        };
        c.literal(name)
            .executes(run)
            .then(c.argument(POSITION, block_pos()).executes(run))
    };
    let to_block = || c.argument(BLOCK, any_block(registries));
    let set = to_block().executes(|context| Ok(Command::Edit(Edit::Set(context.get(BLOCK)))));
    let replace = c.argument(FROM, any_block(registries)).then(
        c.argument(BLOCK, any_block(registries).replacement())
            .executes(|context| {
                let raw = |i: usize| context.nodes()[i].range().get(context.input());
                let mask = Mask::Block(context.get(FROM), property_names(raw(1)));
                let keep = raw(2).strip_prefix('^').map(property_names);
                Ok(Command::Edit(Edit::Replace(mask, context.get(BLOCK), keep)))
            }),
    );
    let mut extra = Vec::new();
    let enc = || Ok(Command::Edit(Edit::Encapsulate(Mask::Existing)));
    for name in ["/enc", "/encapsulate"] {
        extra.push(
            c.literal(name)
                .executes(move |_| enc())
                .then(c.literal("#existing").executes(move |_| enc()))
                .then(to_block().executes(|context| {
                    let keys = property_names(context.nodes()[1].range().get(context.input()));
                    Ok(Command::Edit(Edit::Encapsulate(Mask::Block(
                        context.get(BLOCK),
                        keys,
                    ))))
                })),
        );
    }
    for op in [
        Adjust::Expand,
        Adjust::Contract,
        Adjust::Outset,
        Adjust::Inset,
        Adjust::Shift,
    ] {
        extra.push(
            c.literal(&op.name()[1..]).then(
                c.argument(REST, greedy_string())
                    .suggests(|_, builder| last_word(builder, DIRECTIONS))
                    .executes(move |context| {
                        Ok(Command::Edit(Edit::Adjust(op, context.get(REST))))
                    }),
            ),
        );
    }
    let given_direction = |context: &Context| match context.try_get(DIRECTION) {
        None => Ok(None),
        Some(name) => match Direction::from_name(&name) {
            None => wrong(format!("No direction {name}")),
            found => Ok(found),
        },
    };
    let direction = || {
        c.argument(DIRECTION, word())
            .suggests(|_, builder| suggest(DIRECTIONS, builder))
    };
    let along = |name: &'static str, edit: fn(i32, Option<Direction>) -> Edit| {
        let run = move |context: &Context| {
            let direction = given_direction(context)?;
            let count = context.try_get(COUNT).unwrap_or(1);
            Ok(Command::Edit(edit(count, direction)))
        };
        let count = c.argument(COUNT, integer(1, 1000)).executes(run);
        let count = count.then(direction().executes(run));
        let cmd = c.literal(name).executes(run).then(count);
        if name != "/move" {
            return cmd;
        }
        let shifted = move |context: &Context| {
            Ok(Command::Edit(Edit::Move {
                count: context.try_get(COUNT).unwrap_or(1),
                direction: given_direction(context)?,
                select: true,
            }))
        };
        let by = c.argument(COUNT, integer(1, 1000)).executes(shifted);
        cmd.then(
            c.literal("-s")
                .executes(shifted)
                .then(by.then(direction().executes(shifted))),
        )
    };
    let flip = move |context: &Context| {
        let direction = given_direction(context)?;
        Ok(Command::Edit(Edit::Flip(direction)))
    };
    let rotate = c
        .argument(DEGREES, integer(-270, 270))
        .suggests(|_, builder| suggest(["90", "180", "270"], builder))
        .executes(|context| {
            let degrees = context.get(DEGREES);
            if degrees % 90 != 0 {
                return wrong("Give 90, 180 or 270".to_owned());
            }
            Ok(Command::Edit(Edit::Rotate(degrees / 90)))
        });
    let paste = |skips_air: bool, select: bool| {
        move |_: &Context| {
            Ok(Command::Edit(Edit::Paste {
                mask: skips_air.then_some(Mask::Existing),
                select,
            }))
        }
    };
    let masked = |copy: bool| {
        c.literal("-m")
            .then(c.argument(REST, greedy_string()).executes(move |context| {
                let mask = Some(Mask::parse(&context.get(REST)).map_err(CommandError::custom)?);
                Ok(Command::Edit(if copy {
                    Edit::Copy(mask)
                } else {
                    Edit::Paste {
                        mask,
                        select: false,
                    }
                }))
            }))
    };
    let select = |extends: bool| move |_: &Context| Ok(Command::Edit(Edit::Select { extends }));
    let steps = |name: &'static str, edit: fn(i32) -> Edit| {
        let run = move |context: &Context| {
            let count = context.try_get(COUNT).unwrap_or(1);
            Ok(Command::Edit(edit(count)))
        };
        let count = c.argument(COUNT, integer(1, 1000)).executes(run);
        c.literal(name).executes(run).then(count)
    };
    let mut all = vec![
        c.literal("/diff").executes(|_| Ok(Command::ToggleDiff)),
        c.literal("/feedback").then(
            c.argument(REST, greedy_string())
                .executes(|ctx| Ok(Command::Feedback(ctx.get(REST)))),
        ),
        c.literal("/size").executes(|_| Ok(Command::Size)),
        corner("/pos1", false),
        corner("/pos2", true),
        c.literal("/set").then(set),
        c.literal("/replace").then(replace),
        along("/stack", |count, direction| Edit::Stack {
            count,
            direction,
        }),
        along("/move", |count, direction| Edit::Move {
            count,
            direction,
            select: false,
        }),
        c.literal("/sel")
            .executes(|_| Ok(Command::Edit(Edit::Deselect)))
            .then(
                c.literal("region").then(
                    c.argument(NAME, RegionName)
                        .suggests(|context, builder| {
                            suggest(&context.source().names.regions, builder)
                        })
                        .executes(|context| Ok(Command::SelectRegion(context.get(NAME)))),
                ),
            )
            .then(
                c.literal("changed")
                    .executes(|_| Ok(Command::Edit(Edit::SelectChanged))),
            )
            .then(c.literal("cuboid").executes(select(false)))
            .then(c.literal("expand").executes(select(true))),
        c.literal("/copy")
            .executes(|_| Ok(Command::Edit(Edit::Copy(None))))
            .then(masked(true)),
        c.literal("/paste")
            .then(masked(false))
            .executes(paste(false, false))
            .then(c.literal("-a").executes(paste(true, false)))
            .then(c.literal("-s").executes(paste(false, true))),
        c.literal("/rotate").then(rotate),
        c.literal("/flip")
            .executes(flip)
            .then(direction().executes(flip)),
        steps("/undo", Edit::Undo),
        steps("/redo", Edit::Redo),
        c.literal("/scratch")
            .executes(|_| Ok(Command::Scratch))
            .then(c.literal("apply").executes(|_| Ok(Command::ApplyScratch))),
    ];
    let simple = [("/cut", Edit::Cut), ("/preview", Edit::TogglePreview)];
    for (name, edit) in simple {
        all.push(
            c.literal(name)
                .executes(move |_| Ok(Command::Edit(edit.clone()))),
        );
    }
    for command in all.into_iter().chain(extra) {
        commands.register(command);
    }
}
