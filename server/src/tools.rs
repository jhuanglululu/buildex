//! What players do with Axiom, in the branch they see.

use std::collections::{HashMap, HashSet};

use simc::blocks::Env;
use simc::data::BlockState;
use simc::nbt::Compound;
use simc::prelude::*;
use simc::proto::Hand;
use simc::rand_core::OsRng;
use simc::sync::input::UseItem;
use simc::world::{BlockLayout, Layout, Patch, PatchCell, PatchSection, Section, SectionReader};

use crate::axiom::{self, Answer, Drawn, KEEP, Message, Request};
use crate::block::{Block, DataKind};
use crate::chat;
use crate::data::Data;
use crate::edit::{Drew, Place, Session};
use crate::force;
use crate::player::{Player, Setting};
use crate::world::{World, Worlds};

impl Player {
    /// Does what the player's Axiom asks for. Returns whether it changed the world.
    pub fn use_axiom(
        &mut self,
        message: Message,
        world: &mut World,
        session: &mut Session,
        setting: &mut Setting,
    ) -> Result<bool, ConnError> {
        // What was sent before the player came here is for another world.
        let here = world.dimension();
        let is_here = |key: &str| key == here.key().as_str();
        match message {
            Message::GameMode(mode) => self.set_mode(mode)?,
            Message::FlySpeed(speed) => {
                let mut abilities = self.avatar.entity.set_may_fly(true);
                abilities.flying_speed = speed;
                self.link.conn.send(&abilities)?;
            }
            Message::Teleport {
                world,
                to,
                rotation,
            } if is_here(&world) => self.teleport(to, rotation)?,
            Message::Time { world: key, time } if is_here(&key) => {
                world.time = i64::from(time);
                return Ok(true);
            }
            Message::Place(placed) => {
                let branch = self.branch();
                let changed = place(&placed, Place { world, branch }, session.freezes, setting);
                let click = UseItem {
                    hand: Hand::MainHand,
                    sequence: placed.sequence,
                    rotation: None,
                    held: false,
                };
                let positions = placed.blocks.iter().map(|(position, _)| *position);
                self.link.acks.ack_use(&click, positions);
                return Ok(changed);
            }
            Message::Draw(drawn) if is_here(&drawn.world) => {
                let branch = self.branch();
                let Ok(view) = world.view(branch) else {
                    return Ok(false);
                };
                let (patch, problem) = as_patch(&drawn, &view);
                let outcome = session.draw(patch, &drawn, Place { world, branch });
                if let Some(problem) = problem {
                    let line = format!("A block was placed without its data: {problem}");
                    self.say(chat::failed(line))?;
                }
                match outcome {
                    Ok(Drew::Written(changed)) => return Ok(changed),
                    Ok(Drew::Held(line)) => {
                        // The client may show it already.
                        let sections = drawn.sections.iter().map(|section| section.at);
                        self.wrong.extend(sections);
                        if let Some(line) = line {
                            self.say(chat::held(&line))?;
                        }
                    }
                    Err(problem) => self.say(chat::failed(problem))?,
                }
            }
            Message::Request(request) => {
                let view = world.view(self.branch()).ok();
                let view = view.filter(|_| is_here(&request.world));
                answer(&request, view.as_ref()).send(&mut self.link.conn)?;
            }
            Message::Refused(line) => self.say(chat::failed(line))?,
            Message::Teleport { .. }
            | Message::Time { .. }
            | Message::Draw(_)
            | Message::Biomes
            | Message::Entities(_) => {}
        }
        Ok(false)
    }
}

/// The block that a client writes over another. A client knows only how blocks look and, when it changes
/// the state of a sign or writes it again, doesn't say what is on it. So a custom block that is written
/// as what it looks like stays, and so does the data of a block of the same kind.
fn over(before: Option<&Block>, state: BlockState, data: Option<Data>) -> Block {
    let kind = DataKind::of(state);
    match before {
        Some(before) if before.custom.is_some() && before.state == state => before.clone(),
        Some(before) if data.is_none() && kind.is_some() && before.data_kind() == kind => Block {
            data: before.data.clone(),
            ..state.into()
        },
        _ => Block::new(state, data),
    }
}

/// Places blocks in exactly the states that the client chose. Returns whether it did.
fn place(
    placed: &axiom::Place,
    Place { world, branch }: Place,
    freezes: bool,
    setting: &mut Setting,
) -> bool {
    let Ok(view) = world.view(branch) else {
        return false;
    };
    let mut edit = Patch::new();
    let mut written = HashSet::new();
    for &(position, state) in &placed.blocks {
        if let Some(before) = world.main.peek(position).and_then(|_| view.peek(position)) {
            edit.set(position, over(Some(&before), state, None));
            written.insert(position);
        }
    }
    if let Some(except) = placed.reacts_except.as_ref().filter(|_| !freezes) {
        let except: HashSet<&BlockPos> = except.iter().collect();
        let (mut random, mut ticks) = (OsRng, Vec::new());
        let env = &mut Env::new(&mut random, &mut ticks);
        let may_change = |position, block: &Block| {
            block.custom.is_none()
                && !written.contains(&position)
                && !except.contains(&position)
                && !force::is_loose(&setting.rules, &view, position)
        };
        let settled = (setting.rules).settle(&view, &mut edit, may_change, env);
        setting.broken.extend(settled.shown_near());
    }
    !edit.is_empty() && world.change(branch, edit).is_ok()
}

/// The blocks of an edit with a tool, over what the branch shows, and what is wrong with the data of
/// the first that had to go without.
fn as_patch(drawn: &Drawn, view: &Worlds) -> (Patch<Block>, Option<String>) {
    let mut reader = SectionReader::new(view);
    let mut problem = None;
    let patch = Patch::from_sections(drawn.sections.iter().map(|section| {
        let cells = section.states.try_map(|_, state| {
            Ok::<_, std::convert::Infallible>(match *state {
                KEEP => PatchCell::Keep,
                state => PatchCell::Block(state.into()),
            })
        });
        let Ok(mut cells) = cells;
        let has_data = |state: &BlockState| *state != KEEP && DataKind::of(*state).is_some();
        let has_custom = view.peek_section(section.at).is_some_and(|section| {
            let mut blocks = section.blocks().palette().iter();
            blocks.any(|cell| cell.as_block().is_some_and(|block| block.custom.is_some()))
        });
        if has_custom || section.states.palette().iter().any(has_data) {
            let given: HashMap<usize, &Compound> =
                (section.data.iter().map(|(index, nbt)| (*index, nbt))).collect();
            for (index, state) in section.states.iter().enumerate() {
                let kind = DataKind::of(*state);
                if *state == KEEP || (kind.is_none() && !has_custom) {
                    continue;
                }
                let before = reader.peek(section.at.block(index));
                let keeps =
                    before.is_some_and(|block| block.custom.is_some() && block.state == *state);
                let data = kind.zip(given.get(&index)).filter(|_| !keeps);
                let block = match data {
                    Some((kind, nbt)) => {
                        let data = Data::from_client(kind, (*nbt).clone());
                        let data = data.unwrap_or_else(|wrong| {
                            problem.get_or_insert(wrong);
                            None
                        });
                        Block::new(*state, data)
                    }
                    None => over(before, *state, None),
                };
                cells.set(index, PatchCell::Block(block));
            }
        }
        let biomes = Section::<PatchCell<Block>>::empty().biomes().clone();
        (
            section.at,
            PatchSection::Masked(Section::from_parts(cells, biomes)),
        )
    }));
    (patch, problem)
}

/// What a client asks for, as the branch shows it. Without a branch there is nothing.
fn answer(request: &Request, view: Option<&Worlds>) -> Answer {
    let mut answer = Answer::new(request);
    let Some(view) = view else {
        return answer;
    };
    let mut told = HashSet::new();
    for &position in &request.blocks {
        if let Some(block) = view.peek(position)
            && let Some(data) = &block.data
            && told.insert(position)
        {
            answer.data(position, &data.nbt());
        }
    }
    let mut asked = HashSet::new();
    let sections: Vec<_> = (request.sections.iter())
        .filter(|at| asked.insert(**at))
        .filter_map(|at| Some((*at, view.peek_section(*at)?)))
        .collect();
    let block = |cell: &simc::world::Cell<Block>| cell.as_block().cloned().unwrap_or(Block::AIR);
    if request.with_data {
        for (at, section) in &sections {
            let blocks = section.blocks();
            let has_data = |cell| block(cell).data.is_some();
            if !blocks.palette().iter().any(has_data) {
                continue;
            }
            for index in 0..BlockLayout::ENTRIES {
                let position = at.block(index);
                if let Some(data) = block(blocks.get(index)).data
                    && told.insert(position)
                {
                    answer.data(position, &data.nbt());
                }
            }
        }
    }
    for (at, section) in &sections {
        let blocks = section.blocks();
        let is_air = (blocks.palette().iter()).all(|cell| block(cell).state.is_air());
        answer.section(*at, (!is_air).then_some(blocks), |cell| block(cell).state);
    }
    answer
}
