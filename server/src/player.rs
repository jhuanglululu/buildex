//! One player: what the client did, and what the protocol tells about it.

use std::collections::BTreeSet;
use std::sync::Arc;
use std::time::Instant;

use serde_json::{Map, Value, json};
use simc::blocks::{BlockBehavior, BlockUse, Click, Env, pick};
use simc::commands::CommandTreeView;
use simc::data::{Aabb, BlockHit, Direction, EquipmentSlot, Item, SectionPos};
use simc::entity::{Avatar, Pose};
use simc::physics::{Clip, ClipFluid, ClipShape, CollisionContext, clip, no_collision};
use simc::prelude::*;
use simc::proto::packets::play::clientbound::{SetTime, SystemChat};
use simc::proto::packets::play::serverbound::Serverbound;
use simc::proto::{
    ClientInfo, Hand, Joined, LoginSettings, MainHand, Registries, RespawnKeep, SoundSource,
    TeleportFlags, Text,
};
use simc::rand_core::OsRng;
use simc::survival::{Interactor, ItemFacts, ItemUser, entity_sound};
use simc::sync::input::{Dig, DigPhase, Placement};
use simc::sync::{
    Abilities, ChunkChange, ChunkEncoder, Event, Input, PlayLink, PlayerChores, Shown, ShownPacket,
    resend_placement,
};
use simc::ui::{Frame, Inventory, Ui};
use simc::world::{Layer, Patch, WorldHeight};

use crate::axiom;
use crate::block::Block;
use crate::chat;
use crate::data::Stack;
use crate::edit::{From, Place, Session};
use crate::force;
use crate::lights::Encoder;
use crate::protocol::Teleport;
use crate::section::appearance;
use crate::world::{MAIN, Main, World, Worlds};

/// A player below this height, which is under the lowest block there can be, is put back at the
/// start.
const LOWEST_Y: f64 = -80.0;
/// The mode a player joins in.
const GAME_MODE: GameMode = GameMode::Creative;
/// How far a player's view is followed to the block it is on.
const TARGET_DISTANCE: f64 = 128.0;
/// How far away the block can be that a player jumps to.
const JUMP_DISTANCE: f64 = 256.0;
/// A standing player's eyes above its feet.
pub const EYE_HEIGHT: f64 = 1.62;

/// What is the same for every player and every world.
pub struct Setting {
    pub registries: Arc<Registries>,
    pub login: LoginSettings,
    pub rules: BlockBehavior,
    /// For blocks alone.
    pub encoder: ChunkEncoder,
    /// For chunks, still without their light, which each world has for itself.
    pub dark: Encoder,
    /// What blocks that broke by themselves in this tick show to everyone near them. A world takes it
    /// at the end of its tick, before the next world's.
    pub broken: Vec<ShownPacket>,
}

impl Setting {
    /// Makes the changes of a use or a break on a branch, and what they lead to. Returns the positions
    /// that changed, or `None` if the world has no place for all of it and nothing happened.
    ///
    /// With `freezes`, only the blocks written react to what is beside them. A block without support
    /// stays as it is until somebody breaks it, or what `//force` placed would be gone at once.
    fn edit(
        &mut self,
        Place { world, branch }: Place,
        writes: &[(BlockPos, BlockState)],
        freezes: bool,
    ) -> Option<Vec<BlockPos>> {
        let mut edit = Patch::new();
        for &(position, state) in writes {
            edit.set(position, state.into());
        }
        if !edit.fits(&world.main) {
            return None;
        }
        // Nothing here happens later, so nobody reads the ticks.
        let (mut random, mut ticks) = (OsRng, Vec::new());
        let env = &mut Env::new(&mut random, &mut ticks);
        let view = world.view(branch).ok()?;
        let asked = edit.clone();
        let edited = world.view(branch).ok()?.with(&asked);
        let may_change = |position, block: &Block| {
            if block.custom.is_some() {
                // The rules would make a vanilla block of it.
                false
            } else if asked.get(position).is_some() {
                !force::is_loose(&self.rules, &edited, position)
            } else {
                !freezes && !force::is_loose(&self.rules, &view, position)
            }
        };
        let settled = (self.rules).settle(&view, &mut edit, may_change, env);
        world.change(branch, edit).ok()?;
        self.broken.extend(settled.shown_near());
        Some(settled.written)
    }
}

/// A worktree that a player sees, and where the player was before.
pub struct View {
    pub worktree: String,
    pub from: (Vec3, Rotation),
}

/// Where a player is in a world.
pub struct Spot {
    pub position: Vec3,
    pub rotation: Rotation,
    pub view: Option<View>,
}

#[derive(simc::PlayerChores)]
pub struct Player {
    #[chores]
    pub link: PlayLink,
    pub avatar: Avatar,
    inventory: Inventory,
    ui: Ui,
    pub view: Option<View>,
    /// The worktree whose blocks the client was sent.
    pub sent: Option<String>,
    /// The time of day that the client was sent.
    time: Option<i64>,
    /// How fast the player flies, which Axiom can change.
    pub flying_speed: f32,
    pub commands: CommandTreeView,
    /// The packets about commands since the last tick.
    pub typed: Vec<Serverbound>,
    pub axiom: axiom::Link,
    /// The sections that the client may show wrong, to send again.
    pub wrong: BTreeSet<SectionPos>,
    info: ClientInfo,
    joined: Instant,
}

impl Player {
    pub fn join(
        joined: Joined,
        id: EntityId,
        world: &World,
        setting: &Setting,
    ) -> Result<Player, ConnError> {
        let start = world.kind().start();
        let dimension = world.dimension();
        let login = dimension.login(id, GAME_MODE, joined.online_mode, &setting.login);
        let avatar = Avatar::new(id, &joined, start, GAME_MODE);
        let info = joined.client_info;
        let mut player = Player {
            info,
            link: PlayLink::new(joined.conn),
            avatar,
            inventory: Inventory::new(),
            ui: Ui::new(),
            view: None,
            sent: None,
            time: None,
            flying_speed: Abilities::of(GAME_MODE).flying_speed,
            commands: CommandTreeView::new(),
            typed: Vec::new(),
            axiom: axiom::Link::default(),
            wrong: BTreeSet::new(),
            joined: Instant::now(),
        };
        player.join_world(&login, start, Rotation::ZERO)?;
        Ok(player)
    }

    /// Takes the player to another world, to a spot there or to its start.
    pub fn enter(
        &mut self,
        world: &World,
        spot: Option<Spot>,
        setting: &Setting,
    ) -> Result<(), ConnError> {
        let Spot {
            position,
            rotation,
            view,
        } = spot.unwrap_or_else(|| Spot {
            position: world.kind().start(),
            rotation: Rotation::ZERO,
            view: None,
        });
        self.view = view;
        // The client forgets all that it was sent of the other world.
        self.sent = None;
        self.time = None;
        self.wrong.clear();
        self.ui.reset();
        let entity = &mut self.avatar.entity;
        entity.body.place_at(position, rotation);
        let keep = RespawnKeep::ATTRIBUTE_MODIFIERS | RespawnKeep::ENTITY_DATA;
        let respawn = world.dimension().respawn(entity.game_mode(), keep);
        let distance = setting.login.view_distance as u32;
        self.enter_world(&respawn, position, rotation, distance)?;
        self.axiom.entered_world(&mut self.link.conn)
    }

    /// Where the player is, to come back to. It sees `main` from now on.
    pub fn take_spot(&mut self) -> Spot {
        Spot {
            position: self.position(),
            rotation: self.rotation(),
            view: self.view.take(),
        }
    }

    pub fn name(&self) -> &str {
        &self.avatar.row.profile.name
    }

    /// The branch the player sees and changes.
    pub fn branch(&self) -> &str {
        self.view.as_ref().map_or(MAIN, |view| &view.worktree)
    }

    pub fn position(&self) -> Vec3 {
        self.avatar.entity.body.position()
    }

    pub fn rotation(&self) -> Rotation {
        self.avatar.entity.body.rotation()
    }

    pub fn eye(&self) -> Vec3 {
        self.avatar.entity.body.eye(self.avatar.look.pose)
    }

    /// Where the player's edits start from.
    pub fn stands(&self) -> From {
        let looks = direction(self.rotation());
        From {
            at: self.position().block_pos(),
            facing: Direction::approximate_nearest(looks),
        }
    }

    pub fn say(&mut self, content: Text) -> Result<(), ConnError> {
        self.link.conn.send(&SystemChat {
            content,
            overlay: false,
        })
    }

    /// Shows the client the time of day, if it shows another.
    pub fn show_time(&mut self, time: i64) -> Result<(), ConnError> {
        if self.time.replace(time) == Some(time) {
            return Ok(());
        }
        self.link.conn.send(&SetTime::stopped(time))
    }

    /// Shows the client its game mode, whether it flies and how fast, if it knows them otherwise. For
    /// after the tab list, from which a client takes whether it is a spectator.
    pub fn show_abilities(&mut self) -> Result<(), ConnError> {
        let abilities = Abilities {
            flying_speed: self.flying_speed,
            ..self.avatar.entity.abilities()
        };
        self.link.abilities.send(abilities, &mut self.link.conn)
    }

    /// Reads what the client sent. `bodies` are the boxes of all players, by entity id, which no
    /// block can be placed in. Returns whether it changed the world.
    pub fn read(
        &mut self,
        world: &mut World,
        session: &mut Session,
        setting: &mut Setting,
        bodies: &[(EntityId, Aabb)],
    ) -> Result<bool, ConnError> {
        let mut changed = false;
        self.axiom.tick(&mut self.link.conn)?;
        while let Some(event) = self.next_input()? {
            match event {
                Event::Did(input) => {
                    changed |= self.apply(input, world, session, setting, bodies)?
                }
                Event::Other(packet) if is_command(&packet) => self.typed.push(*packet),
                Event::Other(packet) if matches!(*packet, Serverbound::Raw(_)) => {
                    if let Serverbound::Raw(raw) = &*packet
                        && let Some(message) = self.axiom.read(raw, &mut self.link.conn)?
                    {
                        changed |= self.use_axiom(message, world, session, setting)?;
                    }
                }
                Event::Other(packet) => self.read_inventory(&packet, setting),
                // It can be a stack that simc doesn't read, which the client shows already.
                Event::Refused(refused) => self.ui.refused(&refused),
            }
        }
        if self.position().y < LOWEST_Y {
            self.teleport(world.kind().start(), self.rotation())?;
        }
        Ok(changed)
    }

    fn apply(
        &mut self,
        input: Input,
        world: &mut World,
        session: &mut Session,
        setting: &mut Setting,
        bodies: &[(EntityId, Aabb)],
    ) -> Result<bool, ConnError> {
        self.avatar.mirror(&input);
        match input {
            // Players may go anywhere, at any speed.
            Input::Moved(moved) => self.avatar.entity.body.follow(&moved),
            Input::Dig(dig) => return self.dig(&dig, world, session, setting),
            Input::Place(placement) => {
                return self.click(&placement, world, session, setting, bodies);
            }
            Input::Use(used) => self.put_on(used.hand)?,
            // No item is used for longer here, but the client doesn't know.
            Input::ReleaseUse => self.ui.client_took_all(),
            Input::PickBlock { pos, .. } => self.pick_block(pos, world),
            Input::Settings(settings) => self.info = settings.information,
            Input::Select(slot) => self.inventory.client_selected(slot),
            Input::SwapHands => self.inventory.swap_hands(),
            Input::Drop { .. } if self.is_spectator() => self.ui.client_took_all(),
            Input::Drop { whole_stack } => {
                // What is dropped is gone.
                let _ = self.inventory.drop_held(whole_stack);
            }
            // The avatar did what there is to do, or nothing here reacts to it.
            _ => {}
        }
        Ok(false)
    }

    /// Reads the creative inventory. Its client never sends a click on a slot: it moves the items
    /// itself and says what is in each slot afterwards.
    fn read_inventory(&mut self, packet: &Serverbound, setting: &Setting) {
        // What is thrown out of the window is gone.
        let inventory = &mut self.inventory;
        let _ = self.ui.creative_slot(
            packet,
            self.avatar.entity.game_mode(),
            inventory,
            &setting.registries,
        );
        let name = &self.avatar.row.profile.name;
        let _ = self.ui.read_book(packet, name, &mut self.inventory);
    }

    pub fn teleport(&mut self, to: Vec3, rotation: Rotation) -> Result<(), ConnError> {
        let body = &mut self.avatar.entity.body;
        let teleport = body.teleport_player(to, rotation, &mut self.link.teleports);
        self.link.conn.send(&teleport)
    }

    /// Takes the player to a place without stopping it or turning it.
    pub fn fly(&mut self, to: Vec3) -> Result<(), ConnError> {
        let rotation = self.rotation();
        self.avatar.entity.body.place_at(to, rotation);
        let mut teleport = self.link.teleports.teleport(to);
        teleport.relative = teleport.relative
            | TeleportFlags::DELTA_X
            | TeleportFlags::DELTA_Y
            | TeleportFlags::DELTA_Z;
        self.link.conn.send(&teleport)
    }

    pub fn is_spectator(&self) -> bool {
        self.avatar.entity.game_mode() == GameMode::Spectator
    }

    /// Goes from creative to spectator mode, which flies through blocks and which the others don't
    /// see, or back.
    pub fn switch_mode(&mut self) -> Result<(), ConnError> {
        let (mode, name) = if self.is_spectator() {
            (GameMode::Creative, "Creative")
        } else {
            (GameMode::Spectator, "Spectator")
        };
        self.set_mode(mode);
        self.say(chat::done(format!("{name} mode")))
    }

    pub fn set_mode(&mut self, mode: GameMode) {
        self.avatar.set_game_mode(mode);
        (self.avatar.entity).set_hidden(mode == GameMode::Spectator);
    }

    /// Takes the player to stand with the eyes at a place, if there is room.
    pub fn go(&mut self, to: Teleport, world: &World) -> Result<(), ConnError> {
        let view = world.view(self.branch());
        if view.is_ok_and(|view| is_blocked(&view, world.main.height(), to.eye)) {
            return self.say(chat::failed("Teleport target is blocked"));
        }
        let mut rotation = self.rotation();
        rotation.yaw = to.yaw.unwrap_or(rotation.yaw);
        rotation.pitch = to.pitch.unwrap_or(rotation.pitch);
        let [x, y, z] = to.eye;
        self.teleport(Vec3::new(x, feet(y), z), rotation)
    }

    /// Takes the player to the side it sees of the block it looks at: onto a floor, in front of a
    /// wall, or under a ceiling.
    pub fn jump(&mut self, world: &World) -> Result<(), ConnError> {
        let Some(hit) = self.target(world, JUMP_DISTANCE) else {
            return self.say(chat::failed("No block in sight"));
        };
        let Ok(view) = world.view(self.branch()) else {
            return Ok(());
        };
        let beside = hit.pos.relative(hit.face);
        let below = beside.relative(Direction::Down);
        // The blocks to stand on or in, the best first.
        let places = match hit.face {
            Direction::Up => vec![hit.pos],
            Direction::Down => vec![below],
            _ => vec![beside, below],
        };
        let mut feet = places.into_iter().map(|pos| {
            let shape = view.peek(pos).map(|block| block.state.collision_shape());
            let top = shape.and_then(|shape| shape.bounds());
            let top = top.map_or(0.0, |bounds| bounds.max().y);
            let middle = |side: i32| f64::from(side) + 0.5;
            Vec3::new(middle(pos.x), f64::from(pos.y) + top, middle(pos.z))
        });
        let fits = |feet: &Vec3| {
            let body = Aabb::entity(*feet, 0.6, 1.8);
            no_collision(&view, &body, &CollisionContext::default())
        };
        match feet.find(fits) {
            Some(feet) => self.teleport(feet, self.rotation()),
            None => self.say(chat::failed("No room there")),
        }
    }

    fn reaches(&self, position: BlockPos) -> bool {
        let Avatar { entity, look, .. } = &self.avatar;
        (entity.body).within_block_interaction_range(look.pose, position, 1.0)
    }

    fn holds_axe(&self) -> bool {
        let held = self.inventory.main_hand();
        held.is_some_and(|held| held.item() == Item::WOODEN_AXE)
    }

    /// Selects a block with the axe. With a block in the off hand, that fills the selection. Returns
    /// whether it changed the world.
    fn select(
        &mut self,
        second: bool,
        at: BlockPos,
        world: &mut World,
        session: &mut Session,
    ) -> Result<bool, ConnError> {
        let block = self
            .inventory
            .off_hand()
            .and_then(|held| held.item().block());
        let chosen = match block {
            Some(block) => {
                let branch = self.branch();
                let place = Place { world, branch };
                session.choose_to_fill(second, at, &block.default_state().into(), place)
            }
            None => session.choose(second, at, world),
        };
        match chosen {
            Some(Ok(line)) => self.say(chat::done(line))?,
            Some(Err(problem)) => self.say(chat::failed(problem))?,
            None => return Ok(false),
        }
        Ok(block.is_some())
    }

    /// Breaks a block. For a dig that is refused, the ack puts the client's block back.
    fn dig(
        &mut self,
        dig: &Dig,
        world: &mut World,
        session: &mut Session,
        setting: &mut Setting,
    ) -> Result<bool, ConnError> {
        if dig.phase != DigPhase::Start || self.is_spectator() || !self.reaches(dig.pos) {
            return Ok(false);
        }
        if self.holds_axe() {
            return self.select(false, dig.pos, world, session);
        }
        let tool = self.inventory.main_hand().and_then(ItemFacts::tool);
        if tool.is_some_and(|tool| !tool.can_destroy_blocks_in_creative) {
            // A sword: the client broke nothing.
            return Ok(false);
        }
        let branch = self.branch();
        let Ok(view) = world.view(branch) else {
            return Ok(false);
        };
        // In creative mode the other half of a door goes too.
        let mode = if session.freezes {
            GameMode::Survival
        } else {
            GAME_MODE
        };
        let mut broken = setting.rules.destroy(&view, dig.pos, mode);
        if writes_custom(&view, &broken.writes) {
            // It may look like half a door, but it goes alone and stays when another goes.
            broken = (setting.rules).destroy(&view, dig.pos, GameMode::Survival);
        }
        let place = Place { world, branch };
        let Some(changed) = setting.edit(place, &broken.writes, session.freezes) else {
            return Ok(false);
        };
        (self.user()).finish_break(&broken, changed, &mut OsRng)?;
        Ok(true)
    }

    fn click(
        &mut self,
        placement: &Placement,
        world: &mut World,
        session: &mut Session,
        setting: &mut Setting,
        bodies: &[(EntityId, Aabb)],
    ) -> Result<bool, ConnError> {
        let (avatar, teleports) = (&self.avatar, &self.link.teleports);
        let hands = [self.inventory.main_hand(), self.inventory.off_hand()];
        let others = (bodies.iter()).filter(|(id, _)| *id != avatar.entity.body.id());
        let mut in_the_way: Vec<Aabb> = others.map(|(_, bounds)| *bounds).collect();
        let interactor = Interactor::of(avatar, hands[0], world.main.height());
        let Some(mut context) =
            interactor.click(placement, avatar, teleports, hands, &mut in_the_way)
        else {
            return self.refuse(placement, world, setting);
        };
        if self.holds_axe() {
            // The client clicks with the other hand too when this one did nothing.
            let changed = placement.hand == Hand::MainHand
                && self.select(true, placement.pos, world, session)?;
            self.refuse(placement, world, setting)?;
            return Ok(changed);
        }
        // In creative mode a player eats cake without being hungry.
        context.can_eat = true;
        let (mut random, mut ticks) = (OsRng, Vec::new());
        let env = &mut Env::new(&mut random, &mut ticks);
        let branch = self.branch();
        let Ok(view) = world.view(branch) else {
            return Ok(false);
        };
        if is_custom(&view, placement.pos) {
            // Somebody who sneaks doesn't use the block, but can place another beside it.
            context.secondary_use = true;
        }
        let rules = &setting.rules;
        let forced = if session.forces && rules.use_block(&view, &context, env).is_none() {
            force::place(rules, world, branch, &context, env)
        } else {
            None
        };
        let click = match forced {
            Some(placed) => Click::Item(placed.used),
            None => rules.use_item_on(&view, &[], &context, env),
        };
        let used = match click {
            Click::Block(BlockUse::Changed(used)) | Click::Item(used) => used,
            // The ack takes back what the client expected of these.
            Click::Block(BlockUse::Screen | BlockUse::Server) | Click::Nothing => return Ok(false),
        };
        if writes_custom(&view, &used.writes) {
            return self.refuse(placement, world, setting);
        }
        let place = Place { world, branch };
        let Some(changed) = setting.edit(place, &used.writes, session.freezes) else {
            return self.refuse(placement, world, setting);
        };
        // Nothing lies on the ground here, so what blocks drop is gone.
        let hand = placement.hand;
        let _ = (self.user()).finish(used, changed, hand, &mut OsRng, |_, _, _| Vec::new())?;
        Ok(true)
    }

    /// What a use reads and changes of the player.
    fn user(&mut self) -> ItemUser<'_> {
        ItemUser {
            entity: &mut self.avatar.entity,
            inventory: &mut self.inventory,
            acks: &mut self.link.acks,
            conn: &mut self.link.conn,
        }
    }

    /// Puts on the armor in a hand. No other item does anything here without a block.
    fn put_on(&mut self, hand: Hand) -> Result<(), ConnError> {
        let Some(equipped) = self
            .inventory
            .equip_from(hand, self.avatar.entity.game_mode())
        else {
            self.ui.client_took_all();
            return Ok(());
        };
        let body = &self.avatar.entity.body;
        let players = SoundSource::Players;
        let sound =
            (equipped.sound).map(|sound| entity_sound(body, sound, players, 1.0, 1.0, &mut OsRng));
        (self.avatar.entity).send_shown(Shown::to_all(sound), &mut self.link.conn)
    }

    /// Shows the client again what is where it clicked.
    fn refuse(
        &mut self,
        placement: &Placement,
        world: &World,
        setting: &Setting,
    ) -> Result<bool, ConnError> {
        self.ui.client_took(self.inventory.slot_of(placement.hand));
        if let Ok(view) = world.view(self.branch()) {
            resend_placement(&view, &setting.encoder, placement, &mut self.link.conn)?;
        }
        Ok(false)
    }

    /// Puts the block's item in the player's hand: the stack it has, or a new one.
    fn pick_block(&mut self, position: BlockPos, world: &World) {
        if !self.reaches(position) {
            return;
        }
        let view = world.view(self.branch()).ok();
        // No item places a custom block.
        let block = view.and_then(|view| view.peek(position).map(|block| block.into_owned()));
        let state = block.filter(|block| block.custom.is_none());
        if let Some(picked) = state.and_then(|block| pick(block.state)) {
            self.inventory.pick(picked, self.avatar.entity.game_mode());
        }
    }

    /// Sends what the tick changed for this player in `world`, except for the entities.
    pub fn update(
        &mut self,
        world: &Worlds,
        changes: &[ChunkChange],
        encoder: &Encoder,
        now: Instant,
    ) -> Result<(), ConnError> {
        (self.inventory).equip(&mut self.avatar.entity.client.equipment);
        let frame = Frame::<()>::inventory(&mut self.inventory);
        // No menu is ever open, so no stack is left over from one.
        let _ = self.ui.present(frame, &mut self.link.conn)?;
        let chunk = self.position().chunk();
        self.send_changes(world, changes, chunk, encoder)?;
        self.finish_chores(world, now, encoder)
    }

    /// The block the player looks at, up to `distance` away.
    fn target(&self, world: &World, distance: f64) -> Option<BlockHit> {
        let (eye, way) = (self.eye(), direction(self.rotation()));
        let far = |from: f64, way: f64| from + way * distance;
        let ray = Clip {
            from: eye,
            to: Vec3::new(far(eye.x, way.x), far(eye.y, way.y), far(eye.z, way.z)),
            shape: ClipShape::Outline,
            fluid: ClipFluid::None,
            ctx: CollisionContext::default(),
        };
        clip(&world.view(self.branch()).ok()?, &ray)
    }

    /// The player as the protocol lists it.
    pub fn seen(&self, world: &World) -> Value {
        let (eye, feet, rotation) = (self.eye(), self.position(), self.rotation());
        let mut seen = json!({
            "name": self.name(),
            "eye": [eye.x, eye.y, eye.z],
            "yaw": rotation.yaw,
            "pitch": rotation.pitch,
            "feet": [feet.x, feet.y, feet.z],
        });
        if let Some(hit) = self.target(world, TARGET_DISTANCE)
            && let Ok(view) = world.view(self.branch())
            && let Some(block) = view.peek(hit.pos)
        {
            seen["target"] = json!({
                "at": [hit.pos.x, hit.pos.y, hit.pos.z],
                "face": hit.face.name(),
                "state": block.name(),
            });
        }
        seen
    }

    /// The player's entity record in a capture. The server doesn't know how far a swing or a step
    /// is, or where the body turns, so the player stands still and looks straight ahead.
    pub fn captured(&self, registries: &Registries) -> Value {
        let Avatar {
            entity, row, look, ..
        } = &self.avatar;
        let (feet, rotation) = (self.position(), self.rotation());
        let pose = match look.pose {
            Pose::Crouching => "SNEAKING",
            _ => "STANDING",
        };
        let arm = match self.info.main_hand {
            MainHand::Left => "LEFT",
            MainHand::Right => "RIGHT",
        };
        let (mut equipment, mut appearances) = (Map::new(), Map::new());
        for (slot, name) in [
            (EquipmentSlot::MainHand, "HAND"),
            (EquipmentSlot::OffHand, "OFF_HAND"),
            (EquipmentSlot::Feet, "FEET"),
            (EquipmentSlot::Legs, "LEGS"),
            (EquipmentSlot::Chest, "CHEST"),
            (EquipmentSlot::Head, "HEAD"),
        ] {
            if let Some(stack) = Stack::of(entity.client.equipment.get(slot), registries) {
                equipment.insert(name.to_owned(), json!(stack.item.name()));
                appearances.insert(name.to_owned(), appearance(&stack));
            }
        }
        let textures = row
            .profile
            .properties
            .iter()
            .filter(|property| property.name == "textures");
        let textures: Vec<&str> = textures.map(|property| property.value.as_str()).collect();
        json!({
            "id": row.profile.id,
            "type": "minecraft:player",
            "name": self.name(),
            "x": feet.x,
            "y": feet.y,
            "z": feet.z,
            "yaw": rotation.yaw,
            "pitch": rotation.pitch,
            "bodyYaw": rotation.yaw,
            "pose": pose,
            "snbt": "{}",
            "textures": textures,
            "equipment": equipment,
            "riding": false,
            "mainArm": arm,
            "equipmentAppearance": appearances,
            "playerAppearance": {"skinLayers": self.info.skin_parts.bits()},
            "animation": {
                "age": (self.joined.elapsed().as_millis() / 50) as f32,
                "attackTime": 0.0,
                "attackArm": arm,
                "swinging": false,
                "swingTime": 0,
                "usingItem": false,
                "useTicks": 0.0,
                "useDuration": 0.0,
                "useAnimation": "NONE",
                "useHand": "MAIN_HAND",
                "swimAmount": 0.0,
                "fallFlyingTicks": 0.0,
                "crouching": look.pose == Pose::Crouching,
                "swimming": false,
                "fallFlying": false,
                "velocity": [0.0, 0.0, 0.0],
            },
        })
    }
}

fn is_custom(blocks: &impl Layer<Block = Block>, position: BlockPos) -> bool {
    let block = blocks.peek(position);
    block.is_some_and(|block| block.custom.is_some())
}

/// Whether one of the writes is where a custom block is.
fn writes_custom(blocks: &impl Layer<Block = Block>, writes: &[(BlockPos, BlockState)]) -> bool {
    (writes.iter()).any(|(position, _)| is_custom(blocks, *position))
}

/// Whether a packet runs or completes a command.
fn is_command(packet: &Serverbound) -> bool {
    simc::commands::input(packet).is_some()
}

/// Where a player with this rotation looks, one block long.
fn direction(rotation: Rotation) -> Vec3 {
    let (yaw, pitch) = (
        f64::from(rotation.yaw).to_radians(),
        f64::from(rotation.pitch).to_radians(),
    );
    Vec3::new(
        -yaw.sin() * pitch.cos(),
        -pitch.sin(),
        yaw.cos() * pitch.cos(),
    )
}

/// The feet of a player whose eyes are at `eye`, to a millionth of a block: eyes given as feet
/// plus eye height give back the same feet.
fn feet(eye: f64) -> f64 {
    ((eye - EYE_HEIGHT) * 1e6).round() / 1e6
}

/// Whether a block, or the end of the world, is where a player with these eyes would stand.
pub fn is_blocked(
    blocks: &impl Layer<Block = Block>,
    height: WorldHeight,
    [x, y, z]: [f64; 3],
) -> bool {
    let feet = Vec3::new(x, feet(y), z).block_pos();
    let head = BlockPos::new(feet.x, feet.y + 1, feet.z);
    if feet.y < height.min_y() || head.y > height.max_y() {
        return true;
    }
    !is_passable(blocks, feet) || !is_passable(blocks, head)
}

/// The eye height nearest to `y` in the column of `x` and `z` where a player can stand.
pub fn nearest_standing(main: &Main, [x, y, z]: [f64; 3]) -> Option<f64> {
    let (low, high) = (main.height().min_y(), main.height().max_y());
    let target = Vec3::new(x, feet(y), z).block_pos();
    let near = target.y.clamp(low, high);
    let at = |y| is_passable(main, BlockPos::new(target.x, y, target.z));
    (0..=high - low)
        .flat_map(|away| [near - away, near + away])
        .find(|&feet| feet > low && feet < high && at(feet) && at(feet + 1) && !at(feet - 1))
        .map(|feet| f64::from(feet) + EYE_HEIGHT)
}

fn is_passable(blocks: &impl Layer<Block = Block>, position: BlockPos) -> bool {
    let block = blocks.peek(position);
    block.is_none_or(|block| block.state.collision_shape().is_empty())
}
