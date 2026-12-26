//! One player: what the client did, and what the protocol tells about it.

use std::sync::Arc;
use std::time::Instant;

use serde_json::{Map, Value, json};
use simc::blocks::{BlockBehavior, BlockUse, Click, Env, Gift, ItemCost, ItemUsed, pick};
use simc::commands::{CommandInput, SuggestionRequest, input};
use simc::data::{Aabb, Direction, EquipmentSlot, Item};
use simc::entity::{Avatar, DEFAULT_SWING, Pose};
use simc::physics::{Clip, ClipFluid, ClipShape, CollisionContext, clip};
use simc::prelude::*;
use simc::proto::packets::play::clientbound::{SetTime, SystemChat};
use simc::proto::packets::play::serverbound::Serverbound;
use simc::proto::{
    ClientInfo, Dimension, Hand, Joined, LoginSettings, MainHand, Registries, SoundSource, Text,
};
use simc::rand_core::OsRng;
use simc::survival::{Interactor, ItemFacts, entity_sound};
use simc::sync::input::{Dig, DigPhase, Placement};
use simc::sync::{
    ChunkChange, ChunkEncoder, Event, Input, PlayLink, PlayerChores, Shown, ShownPacket,
    resend_placement,
};
use simc::ui::{Frame, Inventory, Ui};
use simc::world::Patch;

use crate::block::{Block, state_name};
use crate::chat;
use crate::data::Stack;
use crate::edit::{From, Session};
use crate::protocol::Teleport;
use crate::section::appearance;
use crate::world::{Main, Worlds};

const SPAWN: Vec3 = Vec3::new(0.5, -60.0, 0.5);
/// A player below this height, which is under the lowest block there can be, is put back at the
/// start.
const LOWEST_Y: f64 = -80.0;
const GAME_MODE: GameMode = GameMode::Creative;
const NOON: i64 = 6000;
/// How far a player's view is followed to the block it is on.
const TARGET_DISTANCE: f64 = 128.0;
/// A standing player's eyes above its feet.
pub const EYE_HEIGHT: f64 = 1.62;

/// What is the same for every player, beside the blocks.
pub struct Setting {
    pub registries: Arc<Registries>,
    pub dimension: Dimension,
    pub login: LoginSettings,
    pub rules: BlockBehavior,
    pub encoder: ChunkEncoder,
    /// What blocks that broke by themselves in this tick show to everyone near them.
    pub broken: Vec<ShownPacket>,
}

impl Setting {
    /// Makes the changes of a use or a break, and what they lead to. Returns the positions that
    /// changed, or `None` if the world has no place for all of it and nothing happened.
    fn edit(
        &mut self,
        main: &mut Main,
        writes: &[(BlockPos, BlockState)],
    ) -> Option<Vec<BlockPos>> {
        let writes: Vec<(BlockPos, Block)> = writes
            .iter()
            .map(|&(position, state)| (position, state.into()))
            .collect();
        // Nothing here happens later, so nobody reads the ticks.
        let (mut random, mut ticks) = (OsRng, Vec::new());
        let env = &mut Env::new(&mut random, &mut ticks);
        let settled = self.rules.edit(main, &writes, |_, _| true, env)?;
        self.broken.extend(settled.shown_near());
        Some(settled.written)
    }
}

/// A worktree that a player sees, and where the player was before.
pub struct View {
    pub worktree: String,
    pub from: (Vec3, Rotation),
}

/// The layers over `main` that a client was sent.
#[derive(Clone, Default)]
pub struct Sent {
    pub worktree: Option<String>,
    pub preview: Option<Arc<Patch<Block>>>,
}

#[derive(simc::PlayerChores)]
pub struct Player {
    #[chores]
    pub link: PlayLink,
    pub avatar: Avatar,
    inventory: Inventory,
    ui: Ui,
    pub session: Session,
    pub view: Option<View>,
    pub sent: Sent,
    /// The commands typed since the last tick.
    pub typed: Vec<String>,
    pub suggestion: SuggestionRequest,
    info: ClientInfo,
    joined: Instant,
}

impl Player {
    pub fn join(joined: Joined, id: EntityId, setting: &Setting) -> Result<Player, ConnError> {
        let login = (setting.dimension).login(id, GAME_MODE, joined.online_mode, &setting.login);
        let avatar = Avatar::new(id, &joined, SPAWN, GAME_MODE);
        let info = joined.client_info;
        let mut player = Player {
            info,
            link: PlayLink::new(joined.conn),
            avatar,
            inventory: Inventory::new(),
            ui: Ui::new(),
            session: Session::default(),
            view: None,
            sent: Sent::default(),
            typed: Vec::new(),
            suggestion: SuggestionRequest::default(),
            joined: Instant::now(),
        };
        player.join_world(&login, SPAWN, Rotation::ZERO)?;
        player.link.conn.send(&SetTime::stopped(NOON))?;
        Ok(player)
    }

    pub fn name(&self) -> &str {
        &self.avatar.row.profile.name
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

    /// Reads what the client sent. `bodies` are the boxes of all players, by entity id, which no
    /// block can be placed in. Returns whether it changed the world.
    pub fn read(
        &mut self,
        main: &mut Main,
        setting: &mut Setting,
        bodies: &[(EntityId, Aabb)],
    ) -> Result<bool, ConnError> {
        let mut changed = false;
        while let Some(event) = self.next_input()? {
            match event {
                Event::Did(input) => changed |= self.apply(input, main, setting, bodies)?,
                Event::Other(packet) => match input(&packet) {
                    Some(Ok(CommandInput::Run { command })) => self.typed.push(command.to_owned()),
                    Some(Ok(CommandInput::Suggest { id, partial })) => {
                        self.suggestion.set(id, partial);
                    }
                    Some(Ok(CommandInput::LongSuggest { .. })) => {}
                    Some(Err(illegal)) => self.link.conn.disconnect(illegal.reason())?,
                    None => self.read_inventory(&packet, setting),
                },
                // It can be a stack that simc doesn't read, which the client shows already.
                Event::Refused(_) => self.ui.reset(),
            }
        }
        if self.position().y < LOWEST_Y {
            self.teleport(SPAWN, self.rotation())?;
        }
        Ok(changed)
    }

    fn apply(
        &mut self,
        input: Input,
        main: &mut Main,
        setting: &mut Setting,
        bodies: &[(EntityId, Aabb)],
    ) -> Result<bool, ConnError> {
        self.avatar.mirror(&input);
        match input {
            // Players may go anywhere, at any speed.
            Input::Moved(moved) => self.avatar.entity.body.follow(&moved),
            Input::Dig(dig) => return self.dig(&dig, main, setting),
            Input::Place(placement) => return self.click(&placement, main, setting, bodies),
            Input::Use(used) => self.put_on(used.hand)?,
            // No item is used for longer here, but the client doesn't know.
            Input::ReleaseUse => self.ui.client_took_all(),
            Input::PickBlock { pos, .. } => self.pick_block(pos, main),
            Input::Settings(settings) => self.info = settings.information,
            Input::Select(slot) => self.inventory.client_selected(slot),
            Input::SwapHands => self.inventory.swap_hands(),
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
        let _ = self
            .ui
            .creative_slot(packet, GAME_MODE, inventory, &setting.registries);
        if let Serverbound::EditBook(_) = packet {
            // Books stay empty here, and the client has written its own already.
            self.ui.client_took_all();
        }
    }

    pub fn teleport(&mut self, to: Vec3, rotation: Rotation) -> Result<(), ConnError> {
        let body = &mut self.avatar.entity.body;
        let teleport = body.teleport_player(to, rotation, &mut self.link.teleports);
        self.link.conn.send(&teleport)
    }

    /// Takes the player to stand with the eyes at a place, if there is room.
    pub fn go(&mut self, to: Teleport, main: &Main) -> Result<(), ConnError> {
        if is_blocked(main, to.eye) {
            return self.say(chat::failed("Teleport target is blocked"));
        }
        let mut rotation = self.rotation();
        rotation.yaw = to.yaw.unwrap_or(rotation.yaw);
        rotation.pitch = to.pitch.unwrap_or(rotation.pitch);
        let [x, y, z] = to.eye;
        self.teleport(Vec3::new(x, feet(y), z), rotation)
    }

    fn reaches(&self, position: BlockPos) -> bool {
        let Avatar { entity, look, .. } = &self.avatar;
        (entity.body).within_block_interaction_range(look.pose, position, 1.0)
    }

    /// Whether the player sees something else than `main` at one of the positions, and so can't
    /// change it.
    fn covers(&self, mut positions: impl Iterator<Item = BlockPos>) -> bool {
        self.view.is_some()
            || self
                .session
                .shown()
                .is_some_and(|preview| positions.any(|position| preview.get(position).is_some()))
    }

    fn say_read_only(&mut self) -> Result<(), ConnError> {
        let line = if self.view.is_some() {
            "Read-only while viewing"
        } else {
            "Apply or cancel the edit first"
        };
        let content = text!("<#ff8800>{line}");
        self.link.conn.send(&SystemChat {
            content,
            overlay: true,
        })
    }

    /// Breaks a block. For a dig that is refused, the ack puts the client's block back.
    fn dig(
        &mut self,
        dig: &Dig,
        main: &mut Main,
        setting: &mut Setting,
    ) -> Result<bool, ConnError> {
        if dig.phase != DigPhase::Start || !self.reaches(dig.pos) {
            return Ok(false);
        }
        let tool = self.inventory.main_hand().and_then(ItemFacts::tool);
        if tool.is_some_and(|tool| !tool.can_destroy_blocks_in_creative) {
            // A sword: the client broke nothing.
            return Ok(false);
        }
        if self.covers([dig.pos].into_iter()) {
            self.say_read_only()?;
            return Ok(false);
        }
        let broken = setting.rules.destroy(&*main, dig.pos, GAME_MODE);
        self.finish_use(&broken, main, setting)
    }

    fn click(
        &mut self,
        placement: &Placement,
        main: &mut Main,
        setting: &mut Setting,
        bodies: &[(EntityId, Aabb)],
    ) -> Result<bool, ConnError> {
        let look = self.avatar.look;
        let body = &self.avatar.entity.body;
        let (main_hand, off_hand) = (self.inventory.main_hand(), self.inventory.off_hand());
        let height = main.height();
        let interactor =
            Interactor::new(body, look.pose, look.sneaking, GAME_MODE, main_hand, height);
        if interactor.check_use_on(placement).is_err() || self.link.teleports.awaiting() {
            return self.refuse(placement, main, setting);
        }
        if self.covers([placement.pos].into_iter()) {
            self.say_read_only()?;
            return self.refuse(placement, main, setting);
        }
        let others = bodies.iter().filter(|(id, _)| *id != body.id());
        let mut in_the_way: Vec<Aabb> = others.map(|(_, bounds)| *bounds).collect();
        in_the_way.push(body.bounds(look.pose));
        let mut context = interactor.place_context(placement, main_hand, off_hand, &in_the_way);
        // In creative mode a player eats cake without being hungry.
        context.can_eat = true;
        let (mut random, mut ticks) = (OsRng, Vec::new());
        let env = &mut Env::new(&mut random, &mut ticks);
        let used = match setting.rules.use_item_on(&*main, &[], &context, env) {
            Click::Block(BlockUse::Changed(used)) | Click::Item(used) => used,
            // The ack takes back what the client expected of these.
            Click::Block(BlockUse::Screen | BlockUse::Server) | Click::Nothing => return Ok(false),
        };
        if self.covers(used.writes.iter().map(|(position, _)| *position)) {
            self.say_read_only()?;
            return self.refuse(placement, main, setting);
        }
        if !self.finish_use(&used, main, setting)? {
            return self.refuse(placement, main, setting);
        }
        self.avatar.entity.swing(placement.hand, DEFAULT_SWING);
        if let Some(Gift::Inventory(item)) = used.gift {
            let _ = self.inventory.add(ItemStack::new(item, 1));
        }
        // In creative mode nothing is used up. What the item becomes is added to it, except for the
        // bucket that is empty now.
        if let ItemCost::Replace(item) = used.cost
            && item != Item::BUCKET
            && self.inventory.count(|stack| stack.item() == item) == 0
        {
            let _ = self.inventory.add(ItemStack::new(item, 1));
        }
        Ok(true)
    }

    /// Makes the changes of a use or a break and shows them. Returns whether the world had a place
    /// for them.
    fn finish_use(
        &mut self,
        used: &ItemUsed,
        main: &mut Main,
        setting: &mut Setting,
    ) -> Result<bool, ConnError> {
        let Some(changed) = setting.edit(main, &used.writes) else {
            return Ok(false);
        };
        for position in changed {
            self.link.acks.edit(position);
        }
        let shown = used.shown(&mut OsRng);
        (self.avatar.entity).send_shown(shown, &mut self.link.conn)?;
        Ok(true)
    }

    /// Puts on the armor in a hand. No other item does anything here without a block.
    fn put_on(&mut self, hand: Hand) -> Result<(), ConnError> {
        let Some(equipped) = self.inventory.equip_from(hand, GAME_MODE) else {
            self.ui.client_took_all();
            return Ok(());
        };
        let body = &self.avatar.entity.body;
        let players = SoundSource::Players;
        let sound = entity_sound(body, equipped.sound, players, 1.0, 1.0, &mut OsRng);
        (self.avatar.entity).send_shown(Shown::to_all([sound]), &mut self.link.conn)
    }

    /// Shows the client again what is where it clicked. What a view or a preview covers comes with
    /// the ack.
    fn refuse(
        &mut self,
        placement: &Placement,
        main: &Main,
        setting: &Setting,
    ) -> Result<bool, ConnError> {
        self.ui.client_took(self.inventory.slot_of(placement.hand));
        if self.view.is_none() && self.session.shown().is_none() {
            resend_placement(main, &setting.encoder, placement, &mut self.link.conn)?;
        }
        Ok(false)
    }

    /// Puts the block's item in the player's hand: the stack it has, or a new one.
    fn pick_block(&mut self, position: BlockPos, main: &Main) {
        if !self.reaches(position) {
            return;
        }
        let block = main.peek(position);
        if let Some(picked) = block.and_then(|block| pick(block.state)) {
            self.inventory.pick(picked, GAME_MODE);
        }
    }

    /// Sends what the tick changed for this player in `world`, except for the entities.
    pub fn update(
        &mut self,
        world: &Worlds,
        changes: &[ChunkChange],
        encoder: &ChunkEncoder,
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

    /// The player as the protocol lists it.
    pub fn seen(&self, main: &Main) -> Value {
        let (eye, feet, rotation) = (self.eye(), self.position(), self.rotation());
        let mut seen = json!({
            "name": self.name(),
            "eye": [eye.x, eye.y, eye.z],
            "yaw": rotation.yaw,
            "pitch": rotation.pitch,
            "feet": [feet.x, feet.y, feet.z],
        });
        let way = direction(rotation);
        let far = |from: f64, way: f64| from + way * TARGET_DISTANCE;
        let ray = Clip {
            from: eye,
            to: Vec3::new(far(eye.x, way.x), far(eye.y, way.y), far(eye.z, way.z)),
            shape: ClipShape::Outline,
            fluid: ClipFluid::None,
            ctx: CollisionContext::default(),
        };
        if let Some(hit) = clip(main, &ray)
            && let Some(block) = main.peek(hit.pos)
        {
            seen["target"] = json!({
                "at": [hit.pos.x, hit.pos.y, hit.pos.z],
                "face": hit.face.name(),
                "state": state_name(block.state),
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
pub fn is_blocked(main: &Main, [x, y, z]: [f64; 3]) -> bool {
    let feet = Vec3::new(x, feet(y), z).block_pos();
    let head = BlockPos::new(feet.x, feet.y + 1, feet.z);
    let height = main.height();
    if feet.y < height.min_y() || head.y > height.max_y() {
        return true;
    }
    !is_passable(main, feet) || !is_passable(main, head)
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

fn is_passable(main: &Main, position: BlockPos) -> bool {
    let block = main.peek(position);
    block.is_none_or(|block| block.state.collision_shape().is_empty())
}
