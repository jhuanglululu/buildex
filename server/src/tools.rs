//! What players do with Axiom, in the branch they see.

use std::collections::HashSet;

use simc::blocks::Env;
use simc::data::BlockState;
use simc::prelude::*;
use simc::proto::Hand;
use simc::rand_core::OsRng;
use simc::sync::input::UseItem;
use simc::world::{BlockLayout, Layout, Patch, PatchCell, PatchSection, Section, SectionReader};

use crate::axiom::{self, Answer, Drawn, KEEP, Message, Request};
use crate::block::{Block, DataKind};
use crate::chat;
use crate::data::Data;
use crate::edit::{Place, Session};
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
        let is_here = |key: &str| key == setting.dimension.key().as_str();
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
                let patch = as_patch(&drawn, &view);
                let place = Place { world, branch };
                match session.draw(patch, drawn.operation, place) {
                    Ok(changed) => return Ok(changed),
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

/// The block that a client writes over another. A client that changes only the state of a sign, or
/// writes it again, doesn't say what is on it, so that stays.
fn over(before: Option<&Block>, state: BlockState, data: Option<Data>) -> Block {
    let kind = DataKind::of(state);
    match before {
        Some(before) if data.is_none() && kind.is_some() && DataKind::of(before.state) == kind => {
            Block {
                state,
                data: before.data.clone(),
            }
        }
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
        let may_change = |position, _: &Block| {
            !written.contains(&position)
                && !except.contains(&position)
                && !force::is_loose(&setting.rules, &view, position)
        };
        let settled = (setting.rules).settle(&view, &mut edit, may_change, env);
        setting.broken.extend(settled.shown_near());
    }
    !edit.is_empty() && world.change(branch, edit).is_ok()
}

/// The blocks of an edit with a tool, over what the branch shows.
fn as_patch(drawn: &Drawn, view: &Worlds) -> Patch<Block> {
    let mut reader = SectionReader::new(view);
    Patch::from_sections(drawn.sections.iter().map(|section| {
        let cells = section.states.try_map(|_, state| {
            Ok::<_, std::convert::Infallible>(match *state {
                KEEP => PatchCell::Keep,
                state => PatchCell::Block(state.into()),
            })
        });
        let Ok(mut cells) = cells;
        let has_data = |state: &BlockState| *state != KEEP && DataKind::of(*state).is_some();
        if section.states.palette().iter().any(has_data) {
            for (index, state) in section.states.iter().enumerate() {
                let Some(kind) = DataKind::of(*state) else {
                    continue;
                };
                let given = section.data.iter().find(|(at, _)| *at == index);
                let data = given.and_then(|(_, nbt)| Data::from_nbt(kind, nbt));
                let position = section.at.block(index);
                let block = match given {
                    Some(_) => Block::new(*state, data),
                    None => over(reader.peek(position), *state, None),
                };
                cells.set(index, PatchCell::Block(block));
            }
        }
        let biomes = Section::<PatchCell<Block>>::empty().biomes().clone();
        (
            section.at,
            PatchSection::Masked(Section::from_parts(cells, biomes)),
        )
    }))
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
    let sections: Vec<_> = (request.sections.iter())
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
