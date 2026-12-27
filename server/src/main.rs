//! A Minecraft server for Buildex: the protocol of the Paper plugin, with worlds to visit.
//!
//! `cargo run --release` starts it. README.md says what the arguments are.

use std::error::Error;
use std::net::Ipv4Addr;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use buildex_server::commands::dispatcher;
use buildex_server::custom;
use buildex_server::game::{Game, Guests};
use buildex_server::memory::{Counting, Records};
use buildex_server::player::Setting;
use buildex_server::saving::{Writer, load_all};
use buildex_server::socket::listen;
use simc::blocks::BlockBehavior;
use simc::data::BiomeId;
use simc::light::LightEngine;
use simc::proto::{Dimension, JoinConfig, LoginSettings, RegistriesBuilder};
use simc::safety::{Limit, Over, Rate, Safety};
use simc::sync::ChunkEncoder;
use simc::tokio::{Logins, Runtime, Shutdown};

/// How many commands a player may run. More than simc's 20 and 4, as people build and fly with them
/// here, and only those who were let in can join.
const COMMANDS: Limit<Rate> = Limit {
    max: Rate {
        at_once: 60,
        per_second: 20,
    },
    over: Over::Default,
};

#[global_allocator]
static ALLOCATOR: Counting = Counting;

struct Arguments {
    online_mode: bool,
    /// Whether other computers can join.
    public: bool,
    /// Who may join. Everybody when nobody is named.
    guests: Vec<String>,
    port: u16,
    protocol_port: u16,
    data: PathBuf,
    /// The file of custom blocks, if it isn't the one in the data folder.
    blocks: Option<PathBuf>,
}

impl Arguments {
    fn read() -> Result<Arguments, Box<dyn Error + Send + Sync>> {
        let mut arguments = Arguments {
            online_mode: true,
            public: false,
            guests: Vec::new(),
            port: 25565,
            protocol_port: 25570,
            data: "run".into(),
            blocks: None,
        };
        let mut words = std::env::args().skip(1);
        while let Some(word) = words.next() {
            let mut value = || words.next().ok_or(format!("{word} needs a value"));
            let port = |text: String| {
                text.parse()
                    .map_err(|error| format!("{text} isn't a port: {error}"))
            };
            match word.as_str() {
                "--offline" => arguments.online_mode = false,
                "--public" => arguments.public = true,
                "--allow" => arguments.guests.push(value()?),
                "--port" => arguments.port = port(value()?)?,
                "--protocol-port" => arguments.protocol_port = port(value()?)?,
                "--data" => arguments.data = value()?.into(),
                "--blocks" => arguments.blocks = Some(value()?.into()),
                _ => return Err(format!("unknown argument {word}").into()),
            }
        }
        if arguments.public && !arguments.online_mode {
            // Players who aren't checked can call themselves anything.
            return Err("--public and --offline don't go together".into());
        }
        if arguments.public && arguments.guests.is_empty() {
            // Whoever joins can change the whole world.
            return Err("--public needs an --allow PLAYER for each player who may join".into());
        }
        Ok(arguments)
    }
}

fn main() -> Result<(), Box<dyn Error + Send + Sync>> {
    let arguments = Arguments::read()?;
    custom::set(custom::read(&arguments.data, arguments.blocks.as_deref())?);

    let (registries, tags) = RegistriesBuilder::vanilla().build();
    let records = Records::create(&arguments.data)?;
    let loaded = records.during("load", "", || load_all(&arguments.data, &registries));
    let (worlds, folders) = loaded?;
    let dimension = Dimension::overworld();
    let engine = LightEngine::new(&dimension, &registries)?;
    let setting = Setting {
        encoder: ChunkEncoder::new(&dimension, &registries, BiomeId::PLAINS)?,
        dark: ChunkEncoder::lit(&dimension, &registries, BiomeId::PLAINS, engine)?,
        rules: BlockBehavior::new(&registries, &tags)?,
        login: LoginSettings::default(),
        broken: Vec::new(),
        registries: registries.clone(),
    };
    let commands = dispatcher(&registries);
    let tags = tags.to_network(&registries)?;

    let runtime = Runtime::new()?;
    let shutdown = Shutdown::on_ctrl_c(runtime.handle());
    let config = JoinConfig {
        online_mode: arguments.online_mode,
        safety: Arc::new(Safety {
            commands: COMMANDS,
            // A large edit with Axiom comes as thousands of packets.
            packets_per_second: Some(4000),
            read_bytes: Rate {
                at_once: 64 << 20,
                per_second: 32 << 20,
            },
            ..Safety::default()
        }),
        ..JoinConfig::new(registries)
    };
    let host = if arguments.public {
        Ipv4Addr::UNSPECIFIED
    } else {
        Ipv4Addr::LOCALHOST
    };
    let mut logins = Logins::bind(runtime.handle(), (host, arguments.port), config)?;
    let (protocol, calls) = listen(runtime.handle(), arguments.protocol_port)?;
    println!("Players: {}", logins.server().local_addr());
    println!("Buildex: ws://{protocol}/buildex");

    let mut game = Game::new(
        worlds,
        setting,
        commands,
        Writer::new(arguments.data, folders, records.clone()),
        records,
        Guests(arguments.guests),
    );
    game.run(&mut logins, &tags, &calls, || shutdown.requested());

    let Game {
        mut scenes, writer, ..
    } = game;
    let worlds = scenes.values();
    let saved = writer.finish(worlds.map(|scene| (&scene.site, &scene.crowd.rules)));
    let players = scenes.values_mut();
    let conns = players
        .flat_map(|scene| scene.crowd.players.values_mut())
        .map(|player| &mut player.link.conn);
    let left = logins.close_all(conns, "The server is closing.", Duration::from_secs(5));
    if left > 0 {
        eprintln!("{left} connections didn't close in time");
    }
    saved.map_err(|error| error.to_string().into())
}
