//! The protocol of the client mod Axiom, as AxiomPaper speaks it: what a client asks for, as values
//! for the game loop, and the answers. Nothing here knows of worlds.

use simc::data::{BlockPos, BlockState, SectionPos, Vec3};
use simc::nbt::Compound;
use simc::prelude::*;
use simc::proto::codec::{Rest, Str, VarInt};
use simc::proto::packets::play::serverbound::CustomPayload;
use simc::proto::{Channel, channel::REGISTER};
use simc::world::{BlockContainer, BlockLayout, Layout};
use zstd::bulk::Compressor;

pub mod wire;

pub use wire::KEEP;
use wire::{END, Parsed, Reader, Unpacker, Writer};

/// The version of the protocol, which client and server must share.
const VERSION: i32 = 10;
const HELLO: Channel<i64> = Channel::new("axiom:hello");
const GOODBYE: Channel<String, Str> = Channel::new("axiom:goodbye");
const WORLD_PROPERTIES: Channel<i32, VarInt> = Channel::new("axiom:register_world_properties");
/// The ticks after joining until the client is greeted.
const GREETED_AFTER: u32 = 20;
/// The largest piece of a packet that comes through the tunnel, and the largest whole one, unpacked.
const MOST_PIECE: usize = 31_000;
const MOST_TUNNELED: usize = 2 << 20;
/// Where the answer to a request for blocks is cut.
const MOST_ANSWER: usize = (1 << 20) - 64;
/// How many sections of blocks a client may write each second.
const SECTIONS_PER_SECOND: i32 = 1024;
const TICKS_PER_SECOND: i32 = 20;
const FULL_ALLOWANCE: i32 = SECTIONS_PER_SECOND * TICKS_PER_SECOND;
/// The most blocks, and the most sections, that a request may name.
const MOST_ASKED: usize = 1024;

/// What a client may send.
const CHANNELS: [&str; 11] = [
    "axiom:tunnel",
    HELLO.id(),
    "axiom:set_gamemode",
    "axiom:set_fly_speed",
    "axiom:teleport",
    "axiom:set_world_time",
    "axiom:set_no_physical_trigger",
    "axiom:request_chunk_data",
    "axiom:request_entity_data",
    "axiom:set_block",
    "axiom:set_buffer",
];
/// What there is nothing for here.
const DENIED: [&str; 7] = [
    "axiom.entity.*",
    "axiom.blueprint.*",
    "axiom.annotation.*",
    "axiom.build_dangerous.*",
    "axiom.tool.biome_painter",
    "axiom.player.gamemode.survival",
    "axiom.player.gamemode.adventure",
];

/// What a client asks for. A world is named by its dimension's key.
#[derive(Debug)]
pub enum Message {
    GameMode(GameMode),
    FlySpeed(f32),
    Teleport {
        world: String,
        to: Vec3,
        rotation: Rotation,
    },
    Time {
        world: String,
        time: i32,
    },
    /// Blocks placed or broken by hand.
    Place(Place),
    /// A part of an edit with a tool.
    Draw(Drawn),
    /// An edit of biomes.
    Biomes,
    Request(Request),
    /// The data of entities, for the request of this number. [`Link::read`] answers it itself.
    Entities(i64),
    /// It can't use Axiom here, or sent what can't be read: a line that says why.
    Refused(String),
}

#[derive(Debug)]
pub struct Place {
    pub blocks: Vec<(BlockPos, BlockState)>,
    /// Where nothing may react to the blocks, or `None` if nothing may at all.
    pub reacts_except: Option<Vec<BlockPos>>,
    /// The click that the client wants an answer to.
    pub sequence: i32,
}

#[derive(Debug)]
pub struct Drawn {
    pub world: String,
    /// The parts of one edit share it.
    pub operation: Uuid,
    pub sections: Vec<Section>,
}

/// The blocks to write in a section, with [`KEEP`] where there are none.
#[derive(Debug)]
pub struct Section {
    pub at: SectionPos,
    pub states: BlockContainer<BlockState>,
    /// The data of blocks, by the index in the section.
    pub data: Vec<(usize, Compound)>,
}

/// Blocks a client wants to know, beyond those it was sent.
#[derive(Debug)]
pub struct Request {
    id: i64,
    pub world: String,
    /// Whether it wants the data of the blocks in the sections too.
    pub with_data: bool,
    /// Blocks it wants the data of.
    pub blocks: Vec<BlockPos>,
    pub sections: Vec<SectionPos>,
}

/// What one client and the server told each other.
#[derive(Default)]
pub struct Link {
    ticks: u32,
    /// The number the client has to repeat.
    greeting: Option<i64>,
    is_active: bool,
    /// The pieces of a tunneled packet that isn't whole yet.
    pieces: Option<Vec<u8>>,
    /// How many sections the client may write now, times [`TICKS_PER_SECOND`].
    allowance: i32,
    told_of_biomes: bool,
}

type Sent = Result<(), ConnError>;

fn send(conn: &mut Conn<Play>, channel: &'static str, body: &Writer) -> Sent {
    Channel::<Vec<u8>, Rest>::new(channel).send(&body.0, conn)
}

impl Link {
    /// Greets the client when it is time. One without Axiom passes over it.
    pub fn tick(&mut self, conn: &mut Conn<Play>) -> Sent {
        self.ticks = self.ticks.saturating_add(1);
        if self.ticks == GREETED_AFTER {
            // Zero is no number to Axiom.
            let greeting = Uuid::new_v4().as_u64_pair().0.cast_signed() | 1;
            self.greeting = Some(greeting);
            let channels = CHANNELS
                .iter()
                .map(|name| Ident::from_static(name).expect("valid Axiom channel"))
                .collect();
            REGISTER.send(&channels, conn)?;
            return HELLO.send(&greeting, conn);
        }
        if self.is_active {
            let before = self.allowance / TICKS_PER_SECOND;
            self.allowance = FULL_ALLOWANCE.min(self.allowance + SECTIONS_PER_SECOND);
            let more = self.allowance / TICKS_PER_SECOND - before;
            if more > 0 {
                return allow(conn, more);
            }
        }
        Ok(())
    }

    /// Tells the client that it is in another world.
    pub fn entered_world(&self, conn: &mut Conn<Play>) -> Sent {
        if !self.is_active {
            return Ok(());
        }
        // There are no properties to set.
        WORLD_PROPERTIES.send(&0, conn)
    }

    /// Reads a packet, if it is one of Axiom's. `None` when there is nothing left to do.
    pub fn read(
        &mut self,
        packet: &CustomPayload,
        conn: &mut Conn<Play>,
    ) -> Result<Option<Message>, ConnError> {
        let channel = packet.channel.as_str();
        let mut body = Reader(&packet.data);
        if !channel.starts_with("axiom:") {
            return Ok(None);
        }
        if channel == HELLO.id() {
            return self.answer_hello(&mut body, conn);
        }
        if !self.is_active {
            return Ok(None);
        }
        let read = if channel == "axiom:tunnel" {
            self.read_piece(body.0)
        } else {
            self.read_message(channel, body)
        };
        let message = read.unwrap_or_else(|problem| {
            let what = channel.trim_start_matches("axiom:");
            Some(Message::Refused(format!(
                "Axiom's {what} can't be read: {problem}"
            )))
        });
        if let Some(Message::Entities(id)) = message {
            // There are none that it could change.
            let mut body = Writer::default();
            body.i64(id).bool(true).varint(0);
            send(conn, "axiom:response_entity_data", &body)?;
            return Ok(None);
        }
        Ok(message)
    }

    fn answer_hello(
        &mut self,
        body: &mut Reader,
        conn: &mut Conn<Play>,
    ) -> Result<Option<Message>, ConnError> {
        let mut read = || -> Parsed<(i32, i64)> {
            let version = body.varint()?;
            // The versions of the client's data and protocol are those of the server, or it
            // couldn't have joined.
            body.varint()?;
            body.varint()?;
            Ok((version, body.read::<i64>()?))
        };
        let refusal = match read() {
            Ok((VERSION, greeting)) if self.greeting == Some(greeting) => None,
            Ok((VERSION, _)) => Some("Axiom answered another greeting".to_owned()),
            Ok((version, _)) if version < VERSION => {
                Some("Axiom is too old here, update it".to_owned())
            }
            Ok(_) => Some("Axiom is too new for this server".to_owned()),
            Err(problem) => Some(format!("Axiom's hello can't be read: {problem}")),
        };
        self.greeting = None;
        if let Some(line) = refusal {
            GOODBYE.send(&line, conn)?;
            return Ok(Some(Message::Refused(line)));
        }
        let mut enable = Writer::default();
        enable
            .bool(true)
            // The versions of what follows, and of blueprints.
            .u8(0)
            .varint(2)
            .i32(MOST_PIECE as i32)
            .i32(MOST_TUNNELED as i32)
            // No blocks with custom data, and none that don't turn.
            .varint(0)
            .varint(0)
            .strings(&CHANNELS);
        send(conn, "axiom:enable", &enable)?;
        self.is_active = true;
        self.allowance = FULL_ALLOWANCE;
        allow(conn, SECTIONS_PER_SECOND)?;
        let mut restrictions = Writer::default();
        restrictions
            // Axiom 6.2.1 encodes the axiom.default permission as axiom.* on the wire.
            .strings(&["axiom.*"])
            .strings(&DENIED)
            // Reach has no limit, and there are no plots.
            .i32(-1)
            .varint(0);
        send(conn, "axiom:restrictions", &restrictions)?;
        self.entered_world(conn)?;
        Ok(None)
    }

    /// Reads a piece of a packet that is too large for one, and the packet with its last piece.
    fn read_piece(&mut self, piece: &[u8]) -> Parsed<Option<Message>> {
        let (&flags, piece) = piece.split_first().ok_or("a piece is empty")?;
        let (is_first, is_last) = (flags & 1 != 0, flags & 2 != 0);
        if is_first {
            self.pieces = Some(Vec::new());
        }
        // After a piece that was refused the rest of its packet means nothing.
        let Some(pieces) = &mut self.pieces else {
            return Ok(None);
        };
        // Packing never makes a packet much larger.
        if pieces.len() + piece.len() > MOST_TUNNELED + MOST_PIECE {
            self.pieces = None;
            return Err("it is too large".to_owned());
        }
        pieces.extend(piece);
        if !is_last {
            return Ok(None);
        }
        let whole = self.pieces.take().unwrap_or_default();
        let mut body = Reader(&whole);
        let channel = body.string()?;
        let size = usize::try_from(body.read::<i32>()?).unwrap_or(usize::MAX);
        let is_packed = body.read::<u8>()? & 1 != 0;
        if size > MOST_TUNNELED {
            return Err("it is too large".to_owned());
        }
        if !is_packed {
            return self.read_message(channel, body);
        }
        let unpacked = zstd::bulk::decompress(body.0, size).map_err(|error| error.to_string())?;
        self.read_message(channel, Reader(&unpacked))
    }

    fn read_message(&mut self, channel: &str, mut body: Reader) -> Parsed<Option<Message>> {
        let body = &mut body;
        Ok(Some(match channel {
            "axiom:set_gamemode" => match body.read::<u8>()? {
                1 => Message::GameMode(GameMode::Creative),
                3 => Message::GameMode(GameMode::Spectator),
                _ => Message::Refused("Only creative and spectator mode here".to_owned()),
            },
            "axiom:set_fly_speed" => {
                let speed = body.read::<f32>()?;
                if !speed.is_finite() {
                    return Err("the speed is no number".to_owned());
                }
                Message::FlySpeed(speed.clamp(-1.0, 1.0))
            }
            "axiom:teleport" => {
                let world = body.string()?.to_owned();
                let to = body.read::<Vec3>()?;
                let (yaw, pitch) = (body.read::<f32>()?, body.read::<f32>()?);
                let is_near = [to.x, to.y, to.z].iter().all(|side| side.abs() < 3e7);
                if !is_near || !yaw.is_finite() || !pitch.is_finite() {
                    return Err("it leads nowhere".to_owned());
                }
                Message::Teleport {
                    world,
                    to,
                    rotation: Rotation { yaw, pitch },
                }
            }
            "axiom:set_world_time" => {
                let world = body.string()?.to_owned();
                let time = if body.read::<bool>()? {
                    Some(body.read::<i32>()?)
                } else {
                    None
                };
                // Whether time goes on is no question here: it stands still.
                let Some(time) = time else {
                    return Ok(None);
                };
                Message::Time { world, time }
            }
            "axiom:set_block" => Message::Place(read_place(body)?),
            "axiom:set_buffer" => self.read_buffer(body)?,
            "axiom:request_chunk_data" => Message::Request(read_request(body)?),
            "axiom:request_entity_data" => Message::Entities(body.read::<i64>()?),
            _ => return Ok(None),
        }))
    }

    fn read_buffer(&mut self, body: &mut Reader) -> Parsed<Message> {
        let world = body.string()?.to_owned();
        let operation = body.read::<Uuid>()?;
        match body.read::<u8>()? {
            0 => {}
            1 if self.told_of_biomes => return Ok(Message::Biomes),
            1 => {
                self.told_of_biomes = true;
                return Ok(Message::Refused(
                    "Axiom can't change biomes here".to_owned(),
                ));
            }
            kind => return Err(format!("there is no buffer of kind {kind}")),
        }
        // As AxiomPaper, it bears a second more than it allowed.
        let most = (self.allowance + FULL_ALLOWANCE) / TICKS_PER_SECOND;
        let mut unpacker = Unpacker::new()?;
        let mut sections = Vec::new();
        while let Some(at) = body.section_pos()? {
            if sections.len() as i32 >= most {
                return Err("it writes more than the server allowed".to_owned());
            }
            let states = body.states()?;
            let count = body.len(5)?;
            if count > BlockLayout::ENTRIES {
                return Err("a section has data for more blocks than it holds".to_owned());
            }
            let data = (0..count).map(|_| {
                let packed = usize::from(body.read::<u16>()?);
                let (x, y, z) = (packed & 15, packed >> 4 & 15, packed >> 8 & 15);
                Ok((BlockLayout::index(x, y, z), body.data(&mut unpacker)?))
            });
            sections.push(Section {
                at,
                states,
                data: data.collect::<Parsed<_>>()?,
            });
        }
        let left = body.varint()?.clamp(0, SECTIONS_PER_SECOND);
        let after = self.allowance - sections.len() as i32 * TICKS_PER_SECOND;
        self.allowance = after.min(left * TICKS_PER_SECOND);
        Ok(Message::Draw(Drawn {
            world,
            operation,
            sections,
        }))
    }
}

/// Lets the client write more sections.
fn allow(conn: &mut Conn<Play>, more: i32) -> Sent {
    let mut body = Writer::default();
    body.varint(more).varint(SECTIONS_PER_SECOND);
    send(conn, "axiom:update_available_dispatch_sends", &body)
}

fn read_place(body: &mut Reader) -> Parsed<Place> {
    let count = body.len(9)?;
    let blocks = (0..count).map(|_| Ok((body.block_pos()?, body.state()?)));
    let blocks = blocks.collect::<Parsed<_>>()?;
    let reacts_except = if body.read::<bool>()? {
        let count = body.len(8)?;
        Some(
            (0..count)
                .map(|_| body.block_pos())
                .collect::<Parsed<_>>()?,
        )
    } else {
        None
    };
    // Why it was placed, whether it broke something, the click, and the hand.
    body.varint()?;
    body.read::<bool>()?;
    body.bytes(8 + 1 + 3 * 4 + 2)?;
    body.varint()?;
    Ok(Place {
        blocks,
        reacts_except,
        sequence: body.varint()?,
    })
}

/// The length of a list of what a client asks for.
fn asked(body: &mut Reader) -> Parsed<usize> {
    let count = body.len(8)?;
    if count > MOST_ASKED {
        return Err(format!("it asks for more than {MOST_ASKED} at once"));
    }
    Ok(count)
}

fn read_request(body: &mut Reader) -> Parsed<Request> {
    let id = body.read::<i64>()?;
    let world = body.string()?.to_owned();
    let with_data = body.read::<bool>()?;
    let count = asked(body)?;
    let blocks = (0..count)
        .map(|_| body.block_pos())
        .collect::<Parsed<_>>()?;
    let count = asked(body)?;
    let sections = (0..count).filter_map(|_| body.section_pos().transpose());
    Ok(Request {
        id,
        world,
        with_data,
        blocks,
        sections: sections.collect::<Parsed<_>>()?,
    })
}

/// The answer to a [`Request`]: first the data of blocks, then sections.
pub struct Answer {
    id: i64,
    /// The packets that are full, without their ends.
    full: Vec<(Writer, bool)>,
    body: Writer,
    /// Whether the data of blocks is over in the last packet.
    has_sections: bool,
    /// Made for the first block with data.
    packer: Option<Compressor<'static>>,
}

impl Answer {
    pub fn new(request: &Request) -> Answer {
        let mut answer = Answer {
            id: request.id,
            full: Vec::new(),
            body: Writer::default(),
            has_sections: false,
            packer: None,
        };
        answer.body.i64(answer.id);
        answer
    }

    /// Adds what `write` writes, in a packet of its own if the last one has no room for it.
    fn add(&mut self, write: impl FnOnce(&mut Writer)) {
        let mut entry = Writer::default();
        write(&mut entry);
        if self.body.0.len() + entry.0.len() > MOST_ANSWER {
            let full = std::mem::take(&mut self.body);
            self.full.push((full, self.has_sections));
            self.body.i64(self.id);
            if self.has_sections {
                self.body.block_pos(END);
            }
        }
        self.body.0.extend(entry.0);
    }

    /// Adds the data of a block, or leaves it out if it has no form in a packet.
    pub fn data(&mut self, at: BlockPos, data: &Compound) {
        debug_assert!(!self.has_sections, "the data of blocks comes first");
        let mut entry = Writer::default();
        entry.block_pos(at);
        let written = match &mut self.packer {
            Some(packer) => entry.data(data, packer),
            none => wire::packer().and_then(|packer| entry.data(data, none.insert(packer))),
        };
        if written.is_ok() {
            self.add(|body| body.0.extend(entry.0));
        }
    }

    /// Adds a section with these blocks, or one of air.
    pub fn section<T>(
        &mut self,
        at: SectionPos,
        blocks: Option<&BlockContainer<T>>,
        state: impl Fn(&T) -> BlockState,
    ) {
        if !std::mem::replace(&mut self.has_sections, true) {
            self.body.block_pos(END);
        }
        self.add(|entry| {
            entry.section_pos(at).bool(blocks.is_some());
            if let Some(blocks) = blocks {
                entry.states(blocks, state);
            }
        });
    }

    pub fn send(self, conn: &mut Conn<Play>) -> Sent {
        let last = (self.body, self.has_sections);
        let count = self.full.len();
        for (index, (mut body, has_sections)) in self.full.into_iter().chain([last]).enumerate() {
            if !has_sections {
                body.block_pos(END);
            }
            body.block_pos(END).bool(index == count);
            send(conn, "axiom:response_chunk_data", &body)?;
        }
        Ok(())
    }
}
