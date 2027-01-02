//! The game loop: it owns the worlds and the players, and serves the protocol between its ticks.
//!
//! A [`Scene`] is a world with all that belongs to it, the players in it among that. A player is in one
//! scene, and goes to another between two ticks.

use std::collections::{BTreeMap, HashMap};
use std::mem::take;
use std::sync::Arc;
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant, SystemTime};

use serde_json::Value;
use simc::data::{Aabb, EntityId};
use simc::entity::{EntityIds, EntityTracker, show_avatars};
use simc::prelude::*;
use simc::proto::packets::play::serverbound::Serverbound;
use simc::proto::{DUPLICATE_LOGIN, GameProfile, NetworkTags, Text};
use simc::sync::{ChunkChange, LightChanges, Sky, change_packets_from};
use simc::tokio::Logins;
use simc::world::{BlockBounds, ChangeLog, ChunkStore, Layer, Patch, TrackedLayer};

use crate::block::Block;
use crate::chat;
use crate::commands::{
    Command, Dispatcher, Names, Region as OnRegion, Source as Typed, Time, World as OnWorld,
};
use crate::drawing::{Drawing, PASTED, SELECTED, Viewer};
use crate::edit::{Place, Selection, Session};
use crate::error::{Error, Result, count};
use crate::flat::Kind;
use crate::ghost::Ghosts;
use crate::lights::Lights;
use crate::memory::{Part, Records, parts};
use crate::player::{EYE_HEIGHT, Player, Setting, Spot, View, is_blocked, nearest_standing};
use crate::protocol::{
    Blocked, Players, Reply, Request, Site, Teleport, answer, answer_about_worlds, no_world,
    no_world_chosen,
};
use crate::regions::{Annotations, Draft, Region, Regions, Source, Target};
use crate::saving::{AllRules, Saved, Writer};
use crate::socket::Call;
use crate::world::{MAIN, WORLD, World, Worlds, check_world_name};

const TICK: Duration = Duration::from_millis(50);
/// How often what is drawn is brought to the regions there are and to where the players are.
const DRAWN_EVERY: u64 = 5;
/// How often the sizes of the parts are written down, in ticks.
const SIZED_EVERY: u64 = 1200;
/// How often the light of chunks that nobody sees is let go, in ticks.
const UNLOADED_EVERY: u64 = 200;

pub struct Game {
    /// The worlds by name. [`WORLD`] is always there.
    pub scenes: BTreeMap<String, Scene>,
    pub writer: Writer,
    shared: Shared,
    guests: Guests,
    /// The world that everybody who was here since the start was in last.
    last: HashMap<Uuid, String>,
    /// The sizes of the parts written down last.
    sizes: Vec<usize>,
}

/// What all worlds use.
struct Shared {
    setting: Setting,
    commands: Dispatcher,
    ids: EntityIds,
    records: Records,
    /// The names of the worlds, to suggest.
    worlds: Vec<String>,
}

/// A world with all that belongs to it.
pub struct Scene {
    pub site: Site,
    pub crowd: Crowd,
    lights: Lights,
    tracker: EntityTracker<Uuid>,
    drawing: Drawing,
    /// The selections that are drawn.
    selected: BTreeMap<Uuid, Selection>,
    ghosts: Ghosts,
    /// Whether something to save changed since the last save.
    unsaved: bool,
}

/// Who may join: names or UUIDs, or anybody when there are none. Whoever joins can change everything.
pub struct Guests(pub Vec<String>);

impl Guests {
    fn allow(&self, profile: &GameProfile) -> bool {
        let id = profile.id.to_string();
        let is_player = |guest: &String| {
            guest.eq_ignore_ascii_case(&profile.name) || guest.eq_ignore_ascii_case(&id)
        };
        self.0.is_empty() || self.0.iter().any(is_player)
    }
}

/// Everybody in one world.
pub struct Crowd {
    pub players: HashMap<Uuid, Player>,
    /// Where everybody was who left this world since the start.
    spots: HashMap<Uuid, Spot>,
    /// What the building commands remember of everybody who was here since the start.
    pub sessions: HashMap<Uuid, Session>,
    pub rules: AllRules,
}

impl Crowd {
    fn sorted(&self) -> Vec<&Player> {
        let mut players: Vec<&Player> = self.players.values().collect();
        players.sort_by_key(|player| player.name().to_lowercase());
        players
    }

    /// Takes a step for every player, and takes out those whose connection is over.
    fn each(
        &mut self,
        mut step: impl FnMut(&Uuid, &mut Player) -> std::result::Result<(), ConnError>,
    ) {
        let mut gone = Vec::new();
        for (id, player) in &mut self.players {
            if let Err(error) = step(id, player)
                && !stays(player, &error)
            {
                gone.push(*id);
            }
        }
        for id in gone {
            self.take(&id);
        }
    }

    /// Takes a player out, and keeps where it was.
    fn take(&mut self, id: &Uuid) -> Option<Player> {
        let mut player = self.players.remove(id)?;
        self.spots.insert(*id, player.take_spot());
        Some(player)
    }
}

/// Whether a player stays after an error, which is said on the console. What the server made and
/// can't send is no fault of the player's.
fn stays(player: &Player, error: &ConnError) -> bool {
    let word = if error.is_over() { "left" } else { "is behind" };
    println!("{} {word}: {error}", player.name());
    !error.is_over()
}

impl Players for Crowd {
    fn seen(&self, site: &Site) -> Vec<Value> {
        self.sorted()
            .into_iter()
            .filter(|player| !player.is_spectator())
            .map(|player| player.seen(&site.world))
            .collect()
    }

    fn captured(&self, site: &Site, bounds: BlockBounds) -> Vec<Value> {
        let mut inside: Vec<(&Uuid, &Player)> = (self.players.iter())
            .filter(|(_, player)| !player.is_spectator())
            .filter(|(_, player)| bounds.contains(player.position().block_pos()))
            .collect();
        inside.sort_by_key(|(id, _)| id.to_string());
        let records = inside
            .into_iter()
            .map(|(_, player)| player.captured(&site.world.registries));
        records.collect()
    }

    fn rule(&mut self, show: bool, targets: &[Target]) -> Vec<String> {
        for id in self.players.keys() {
            let rules = self.rules.entry(*id).or_default();
            targets
                .iter()
                .for_each(|target| rules.add(show, target.clone()));
        }
        self.sorted()
            .into_iter()
            .map(|player| player.name().to_owned())
            .collect()
    }

    fn tell(
        &mut self,
        site: &Site,
        text: &str,
        to: Option<&str>,
        teleport: Option<Teleport>,
    ) -> Result<(Vec<String>, Option<Blocked>)> {
        let main = &site.world.main;
        let blocked = teleport.filter(|to| is_blocked(main, main.height(), to.eye));
        let line = chat::told(text, teleport.filter(|_| blocked.is_none()));
        let blocked = blocked.map(|to| Blocked {
            standing: nearest_standing(main, to.eye),
        });
        let mut told = Vec::new();
        for player in self.players.values_mut() {
            if to.is_none_or(|to| player.name().eq_ignore_ascii_case(to)) {
                // The next tick takes out a player whose connection is over.
                let _ = player.say(line.clone());
                told.push(player.name().to_owned());
            }
        }
        told.sort_by_key(|name| name.to_lowercase());
        match to {
            _ if !told.is_empty() => Ok((told, blocked)),
            Some(to) => Err(Error::new(
                "player_not_found",
                format!("No player named {to} is in world {}.", site.world.name),
            )),
            None => Err(Error::new(
                "no_players",
                format!("No players are in world {}.", site.world.name),
            )),
        }
    }
}

impl Game {
    /// A game with these worlds, [`WORLD`] among them.
    pub fn new(
        worlds: Vec<Saved>,
        setting: Setting,
        commands: Dispatcher,
        writer: Writer,
        records: Records,
        guests: Guests,
    ) -> Game {
        let mut game = Game {
            scenes: BTreeMap::new(),
            writer,
            shared: Shared {
                setting,
                commands,
                ids: EntityIds::new(),
                records,
                worlds: Vec::new(),
            },
            guests,
            last: HashMap::new(),
            sizes: Vec::new(),
        };
        worlds.into_iter().for_each(|world| game.add(world, false));
        game
    }

    fn add(&mut self, saved: Saved, unsaved: bool) {
        let scene = Scene::new(saved, &self.shared.setting, unsaved);
        let name = scene.site.world.name.clone();
        self.scenes.insert(name, scene);
        self.shared.worlds = self.scenes.keys().cloned().collect();
    }

    /// Makes a new world.
    fn create(&mut self, name: &str, kind: Kind) -> Result<()> {
        check_world_name(name)?;
        if self.scenes.contains_key(name) {
            return Err(Error::new(
                "world_exists",
                format!("World \"{name}\" already exists; choose another name."),
            ));
        }
        let world = World::new(name, kind, self.shared.setting.registries.clone());
        self.add((world, Regions::default(), AllRules::new()), true);
        Ok(())
    }

    /// The names and the kinds of the worlds.
    fn kinds(&self) -> Vec<(String, Kind)> {
        let scenes = self.scenes.iter();
        scenes
            .map(|(name, scene)| (name.clone(), scene.site.world.kind()))
            .collect()
    }

    /// Runs until `stop` says so.
    pub fn run(
        &mut self,
        logins: &mut Logins,
        tags: &NetworkTags,
        calls: &Receiver<Call>,
        stop: impl Fn() -> bool,
    ) {
        let mut next = Instant::now();
        let mut ticks = 0;
        while !stop() {
            self.serve(calls, next);
            // A tick that took too long isn't made up for.
            next = (next + TICK).max(Instant::now());
            self.join(logins, tags);
            self.tick(ticks);
            ticks += 1;
        }
    }

    /// Answers the protocol's requests until the next tick is due.
    fn serve(&mut self, calls: &Receiver<Call>, until: Instant) {
        loop {
            let left = until.saturating_duration_since(Instant::now());
            match calls.recv_timeout(left) {
                Ok(Call {
                    world,
                    request,
                    reply,
                }) => {
                    // The client can be gone.
                    let _ = reply.send(self.answer(world.as_deref(), request));
                }
                Err(RecvTimeoutError::Timeout) => return,
                Err(RecvTimeoutError::Disconnected) => return std::thread::sleep(left),
            }
            if left.is_zero() {
                return;
            }
        }
    }

    /// Answers a request of a client that chose `world`, if it chose one.
    fn answer(&mut self, world: Option<&str>, request: Request) -> Result<Reply> {
        let worlds = self.kinds();
        let create = |name: &str, kind| self.create(name, kind);
        if let Some(answered) = answer_about_worlds(&request, &worlds, create) {
            return answered.map(Reply::Now);
        }
        let world = world.ok_or_else(no_world_chosen)?;
        let scene = self.scenes.get_mut(world);
        let scene = scene.ok_or_else(|| no_world(world, &worlds))?;
        scene.unsaved |= !request.only_reads();
        let (what, name) = named(&request);
        let name = scene.site.world.label(&name);
        let records = self.shared.records.clone();
        let answered = records.during(&what, &name, || {
            answer(&mut scene.site, &mut scene.crowd, request)
        });
        answered.map(|answered| match answered {
            Reply::Later(work) => Reply::Later(Box::new(move || {
                records.during(&format!("{what} answer"), &name, work)
            })),
            now => now,
        })
    }

    fn join(&mut self, logins: &mut Logins, tags: &NetworkTags) {
        let crowds = || self.scenes.values().map(|scene| &scene.crowd.players);
        let online = crowds().map(HashMap::len).sum();
        let update = logins.update(Instant::now(), tags, online, |id| {
            crowds().any(|players| players.contains_key(&id))
        });
        for profile in update.duplicates {
            let mut scenes = self.scenes.values_mut();
            if let Some(mut player) = scenes.find_map(|scene| scene.crowd.take(&profile.id)) {
                // The connection ends either way, and the player is gone already.
                let _ = player.link.conn.disconnect(DUPLICATE_LOGIN);
                println!("{} left: logged in again", player.name());
            }
        }
        for failure in update.failures {
            eprintln!("A login failed: {failure}");
        }
        for mut joined in update.joined {
            let id = joined.profile.id;
            if !self.guests.allow(&joined.profile) {
                println!("{} ({id}) is not allowed to join", joined.profile.name);
                // The connection ends either way.
                let _ = (joined.conn).disconnect("You are not on this server's list.");
                continue;
            }
            let shared = &self.shared;
            let scene = self.scenes.get_mut(WORLD).expect("it is always there");
            let (site, entity) = (&scene.site, shared.ids.next());
            let joined = Player::join(joined, entity, &site.world, &shared.setting).and_then(
                |mut player| {
                    let source = typed(&player, Arc::new(Names::new(site, &shared.worlds)));
                    (player.commands).send(&shared.commands, &source, &mut player.link.conn)?;
                    warn_of_scratch(&mut player, &site.world)?;
                    Ok(player)
                },
            );
            match joined {
                Ok(player) => {
                    println!("{} joined", player.name());
                    scene.crowd.players.insert(id, player);
                    self.bring(id, WORLD);
                }
                Err(error) => eprintln!("A player couldn't join: {error}"),
            }
        }
    }

    /// Brings a player's clipboard and what it switched on to a world, from the one it was in last.
    fn bring(&mut self, id: Uuid, to: &str) {
        let from = self.last.insert(id, to.to_owned());
        let Some(from) = from.filter(|from| from != to) else {
            return;
        };
        let sessions =
            |scene: &'_ mut Scene| std::mem::take(scene.crowd.sessions.entry(id).or_default());
        let Some(mut before) = self.scenes.get_mut(&from).map(sessions) else {
            return;
        };
        if let Some(scene) = self.scenes.get_mut(to) {
            scene
                .crowd
                .sessions
                .entry(id)
                .or_default()
                .bring(&mut before);
        }
        if let Some(scene) = self.scenes.get_mut(&from) {
            scene.crowd.sessions.insert(id, before);
        }
    }

    fn tick(&mut self, ticks: u64) {
        let mut asked = Vec::new();
        for (name, scene) in &mut self.scenes {
            let commands = scene.tick(ticks, &mut self.shared).into_iter();
            asked.extend(commands.map(|(id, command)| (name.clone(), id, command)));
        }
        for (here, id, command) in asked {
            self.run_asked(&here, id, command);
        }
        if self.writer.is_due() && self.scenes.values().any(|scene| scene.unsaved) {
            let scenes = self.scenes.values_mut();
            let changed = scenes.filter_map(|scene| {
                let unsaved = take(&mut scene.unsaved);
                unsaved.then_some((&scene.site, &scene.crowd.rules))
            });
            let (records, writer) = (&self.shared.records, &mut self.writer);
            records.during("copy for save", "", || writer.save(changed));
        }
        if ticks.is_multiple_of(SIZED_EVERY) {
            let parts = self.parts(|name| name.unwrap_or("somebody away").to_owned());
            let sizes = parts.iter().map(|part| part.bytes).collect();
            if sizes != self.sizes {
                self.sizes = sizes;
                self.shared.records.parts(&parts);
            }
        }
    }

    /// The sizes of all worlds' parts. `called` says how to call a player by its name, which is known
    /// only while it is here.
    fn parts(&self, called: impl Fn(Option<&str>) -> String) -> Vec<Part> {
        let players = self.scenes.values().flat_map(|scene| &scene.crowd.players);
        let players: HashMap<&Uuid, &str> =
            players.map(|(id, player)| (id, player.name())).collect();
        let scenes = self.scenes.values().flat_map(|scene| {
            let sessions = scene.crowd.sessions.iter();
            let edits = sessions.map(|(id, session)| (called(players.get(id).copied()), session));
            let mut edits: Vec<(String, &Session)> = edits.collect();
            edits.sort_by(|(a, _), (b, _)| a.cmp(b));
            let edits = edits
                .iter()
                .map(|(name, session)| (name.as_str(), *session));
            parts(&scene.site.world, edits)
        });
        scenes.collect()
    }

    /// Runs a command that is about more than the world `here`, where its player is.
    fn run_asked(&mut self, here: &str, id: Uuid, command: Command) {
        let Some(player) = self.player(here, id) else {
            return;
        };
        let own = player.name().to_owned();
        let line = match command {
            Command::Memory => {
                let called = |name: Option<&str>| match name {
                    Some(name) if name == own => own.clone(),
                    _ => "others".to_owned(),
                };
                chat::memory(&self.parts(called))
            }
            Command::World(OnWorld::List) => chat::worlds(&self.kinds(), here),
            Command::World(OnWorld::Create { name, kind }) => match self.create(&name, kind) {
                Ok(()) => chat::done(text!("Made <aqua>{name}</aqua> {}", chat::go(&name))),
                Err(error) => chat::refused(&error),
            },
            Command::World(OnWorld::Go(name)) if name == here => {
                chat::notice(text!("Already in <aqua>{name}"))
            }
            Command::World(OnWorld::Go(name)) if self.scenes.contains_key(&name) => {
                return self.travel(id, here, &name);
            }
            Command::World(OnWorld::Go(name)) => chat::refused(&no_world(&name, &self.kinds())),
            // The scene runs the others.
            _ => return,
        };
        if let Some(player) = self.player(here, id) {
            // The next tick takes out a player whose connection is over.
            let _ = player.say(line);
        }
    }

    fn player(&mut self, world: &str, id: Uuid) -> Option<&mut Player> {
        self.scenes.get_mut(world)?.crowd.players.get_mut(&id)
    }

    /// Takes a player from one world to another, to where it was there.
    fn travel(&mut self, id: Uuid, from: &str, to: &str) {
        let from = self.scenes.get_mut(from);
        let Some(mut player) = from.and_then(|scene| scene.crowd.take(&id)) else {
            return;
        };
        self.bring(id, to);
        let Some(Scene { site, crowd, .. }) = self.scenes.get_mut(to) else {
            return;
        };
        let spot = crowd.spots.remove(&id);
        let went = player.enter(&site.world, spot, &self.shared.setting);
        let went = went.and_then(|()| {
            let line = match &player.view {
                Some(View { worktree, .. }) => {
                    text!(
                        "In <aqua>{to}</aqua>, viewing <aqua>{worktree}</aqua> {}",
                        chat::leave()
                    )
                }
                None => text!("In <aqua>{to}"),
            };
            player.say(chat::done(line))?;
            warn_of_scratch(&mut player, &site.world)
        });
        if let Err(error) = went
            && !stays(&player, &error)
        {
            return;
        }
        crowd.players.insert(id, player);
    }
}

impl Scene {
    fn new((world, regions, rules): Saved, setting: &Setting, unsaved: bool) -> Scene {
        Scene {
            site: Site {
                world,
                regions,
                annotations: Annotations::default(),
            },
            crowd: Crowd {
                players: HashMap::new(),
                spots: HashMap::new(),
                sessions: HashMap::new(),
                rules,
            },
            lights: Lights::new(setting.dark.clone()),
            tracker: EntityTracker::new(),
            drawing: Drawing::default(),
            selected: BTreeMap::new(),
            ghosts: Ghosts::default(),
            unsaved,
        }
    }

    /// Does a tick, and returns the commands that are about more than this world.
    fn tick(&mut self, ticks: u64, shared: &mut Shared) -> Vec<(Uuid, Command)> {
        let now = SystemTime::now();
        self.site.regions.expire(now);
        self.site.annotations.expire(now);

        let bodies: Vec<(EntityId, Aabb)> = (self.crowd.players.values())
            .filter(|player| !player.is_spectator())
            .map(|player| {
                let entity = &player.avatar.entity;
                (
                    entity.body.id(),
                    entity.body.bounds(player.avatar.look.pose),
                )
            })
            .collect();
        self.leave_removed(0);
        let (world, setting) = (&mut self.site.world, &mut shared.setting);
        let unsaved = &mut self.unsaved;
        let name = world.name.clone();
        let records = shared.records.clone();
        let mut sessions = take(&mut self.crowd.sessions);
        self.crowd.each(|id, player| {
            let session = sessions.entry(*id).or_default();
            *unsaved |= records.during("by hand", &name, || {
                player.read(world, session, setting, &bodies)
            })?;
            Ok(())
        });
        self.crowd.sessions = sessions;
        let removed = self.site.world.removed.len();
        let asked = self.run_commands(shared);
        // A scratch can close in a command. Move its other viewers before sending changes.
        self.leave_removed(removed);
        let mut sky = Sky::stopped(self.site.world.time);
        sky.game_time = ticks as i64;
        self.crowd
            .each(|_, player| player.link.sky.send(&sky, &mut player.link.conn));
        records.during("send blocks", &name, || self.send_blocks(&records));
        if ticks.is_multiple_of(UNLOADED_EVERY) {
            self.unload_light();
        }
        records.during("//preview", &name, || self.show_pastes(&shared.ids));
        let mut selected = self.selections();
        self.crowd.each(|id, player| {
            if let Some(selection) = selected.get(id)
                && player.cui.show(*selection, &mut player.link.conn)?
            {
                selected.remove(id);
            }
            Ok(())
        });
        if ticks.is_multiple_of(DRAWN_EVERY) || selected != self.selected {
            self.selected = selected;
            self.draw(&shared.ids);
        }
        self.show_entities(&mut shared.setting);
        self.crowd.each(|_, player| {
            player.show_abilities()?;
            player.link.conn.flush()
        });
        asked
    }

    fn selections(&self) -> BTreeMap<Uuid, Selection> {
        let sessions = &self.crowd.sessions;
        let selection = |id: &Uuid| sessions.get(id).map(|session| session.selection);
        let players = self.crowd.players.keys();
        players
            .map(|id| (*id, selection(id).unwrap_or_default()))
            .collect()
    }

    /// Brings the previews of pastes to where the players are.
    fn show_pastes(&mut self, ids: &EntityIds) {
        let Crowd {
            players, sessions, ..
        } = &self.crowd;
        self.ghosts.retain(|id| players.contains_key(id));
        for (id, player) in players {
            let clipboard = sessions.get(id).and_then(Session::preview);
            let at = player.stands().at;
            self.ghosts.show(*id, clipboard, at, ids);
        }
    }

    /// Runs what players typed. A command that is about more than this world is returned, and what its
    /// player typed after it waits for the next tick.
    fn run_commands(&mut self, shared: &Shared) -> Vec<(Uuid, Command)> {
        let Scene {
            site,
            crowd,
            unsaved,
            ..
        } = self;
        let records = &shared.records;
        let mut asked = Vec::new();
        let typed_something = crowd.players.iter_mut().filter_map(|(id, player)| {
            let packets = take(&mut player.typed);
            (!packets.is_empty()).then_some((*id, packets))
        });
        for (id, packets) in typed_something.collect::<Vec<_>>() {
            let Some(player) = crowd.players.get_mut(&id) else {
                continue;
            };
            // What the others are told of these commands.
            let mut news = Vec::new();
            let mut of = Of {
                site: &mut *site,
                rules: &mut crowd.rules,
                sessions: &mut crowd.sessions,
                records,
                news: &mut news,
                unsaved: &mut *unsaved,
            };
            let mut packets = packets.into_iter();
            let ran = run_typed(&mut packets, id, player, &mut of, shared).and_then(|command| {
                asked.extend(command.map(|command| (id, command)));
                let source = typed(player, Arc::new(Names::new(site, &shared.worlds)));
                (player.commands).answer(&shared.commands, &source, &mut player.link.conn)
            });
            player.typed = packets.collect();
            if let Err(error) = ran
                && !stays(player, &error)
            {
                crowd.take(&id);
            }
            for (other, player) in &mut crowd.players {
                for line in news.iter().filter(|_| *other != id) {
                    // The next tick takes out a player whose connection is over.
                    let _ = player.say(line.clone());
                }
            }
        }
        asked
    }

    /// Return scratch viewers to the source. Removing a regular worktree takes them to main.
    fn leave_removed(&mut self, start: usize) {
        let world = &self.site.world;
        let removed = &world.removed[start..];
        if removed.is_empty() {
            return;
        }
        for (name, _) in removed {
            for session in self.crowd.sessions.values_mut() {
                session.branch_removed(name);
            }
        }
        let leave = |view: &mut Option<View>| {
            let current = view.as_mut()?;
            let (_, tree) = removed.iter().find(|(name, _)| name == &current.worktree)?;
            if let Some(parent) = &tree.scratch_of {
                if world.worktrees.contains_key(parent) {
                    current.worktree.clone_from(parent);
                } else {
                    *view = None;
                }
                return Some(None);
            }
            view.take().map(|v| Some(v.from))
        };
        for spot in self.crowd.spots.values_mut() {
            if let Some(Some(from)) = leave(&mut spot.view) {
                (spot.position, spot.rotation) = from;
            }
        }
        self.crowd.each(|_, player| {
            if let Some(from) = leave(&mut player.view) {
                if let Some((position, rotation)) = from {
                    player.teleport(position, rotation)?;
                }
                player.say(chat::notice(format!(
                    "Worktree closed. Back on {}",
                    player.branch()
                )))?;
            }
            Ok(())
        });
    }

    /// Sends every player the blocks that changed in what it sees, and their light: `main`, and the
    /// worktree it views as a layer over it.
    fn send_blocks(&mut self, records: &Records) {
        let world = &mut self.site.world;
        let main_log = world.main.take_changes();
        let mut logs: BTreeMap<String, ChangeLog> = (world.worktrees.iter_mut())
            .map(|(name, worktree)| (name.clone(), worktree.layer.take_changes()))
            .collect();
        let removed = take(&mut world.removed);
        let world = &*world;
        let lights = &mut self.lights;
        for (name, _) in &removed {
            lights.forget(name);
        }
        // What changed in each branch that somebody sees, and where its light did.
        let mut changed: HashMap<String, (ChangeLog, LightChanges)> = HashMap::new();
        for branch in lights.branches().cloned().collect::<Vec<_>>() {
            let mut layers = Worlds::new(Block::AIR, simc::data::BiomeId::PLAINS)
                .with_log(&world.main, main_log.clone());
            if let Some(worktree) = world.worktrees.get(&branch) {
                let log = logs.remove(&branch).unwrap_or_default();
                layers = layers.with_log(&worktree.layer, log);
            }
            let changes = layers.take_changes();
            let light = records.during("light", &world.label(&branch), || {
                lights.relight(world, &branch, &changes)
            });
            changed.insert(branch, (changes, light));
        }
        // The players of a branch share its packets.
        let mut shared: HashMap<String, Vec<ChunkChange>> = HashMap::new();
        let now = Instant::now();
        self.crowd.each(|_, player| {
            let next = player.view.as_ref().map(|view| view.worktree.clone());
            let before = std::mem::replace(&mut player.sent, next.clone());
            let branch = next.as_deref().unwrap_or(MAIN);
            let Ok(view) = world.view(branch) else {
                return Ok(());
            };
            // What this player alone sees change: a layer that was added or taken away.
            let mut own = ChangeLog::new();
            // A worktree of the same name can be another one, made since the last was removed.
            let is_gone = |name: &String| removed.iter().any(|(gone, _)| gone == name);
            let switched = before != next || next.as_ref().is_some_and(is_gone);
            if switched {
                for name in [&before, &next].into_iter().flatten() {
                    let gone = removed.iter().filter(|(gone, _)| gone == name);
                    let layers = gone.map(|(_, worktree)| worktree);
                    for worktree in layers.chain(world.worktrees.get(name)) {
                        own.append(ChangeLog::from(&worktree.as_patch()));
                    }
                }
            }
            let change = || changed.get(branch).cloned().unwrap_or_default();
            let mut again = Patch::new();
            for section in take(&mut player.wrong) {
                if let Some(shown) = view.peek_section(section) {
                    again.set_section(section, shown.clone());
                }
            }
            let again = ChangeLog::from(&again);
            if switched {
                own.append(again);
            } else if !again.is_empty() {
                let encoder = lights.encoder(branch);
                let light = LightChanges::default();
                let changes = change_packets_from(&view, encoder, again, light);
                player.update(&view, &changes, encoder, now)?;
            }
            if !switched {
                let changes = shared.entry(branch.to_owned()).or_insert_with(|| {
                    let (changes, light) = change();
                    change_packets_from(&view, lights.encoder(branch), changes, light)
                });
                return player.update(&view, changes, lights.encoder(branch), now);
            }
            let from = before.as_deref().unwrap_or(MAIN);
            let link = &player.link;
            let sent = link
                .view
                .chunks()
                .filter(|chunk| !link.pacer.is_pending(*chunk));
            let mut entered = records.during("light", &world.label(branch), || {
                lights.enter(world, (from, branch), &own, sent)
            });
            let (changes, light) = change();
            entered.chunks.extend(light.chunks);
            own.append(changes);
            let encoder = lights.encoder(branch);
            let changes = change_packets_from(&view, encoder, own, entered);
            player.update(&view, &changes, encoder, now)
        });
        let players = &self.crowd.players;
        let is_seen = |branch: &str| {
            let mut players = players.values();
            players.any(|player| player.sent.as_deref() == Some(branch))
        };
        lights.retain(is_seen);
    }

    fn unload_light(&mut self) {
        let lights = &mut self.lights;
        for branch in lights.branches().cloned().collect::<Vec<_>>() {
            let players = self.crowd.players.values();
            let here = players.filter(|player| player.sent.as_deref().unwrap_or(MAIN) == branch);
            let views = here.map(|player| &player.link.view);
            lights.unload_outside(&branch, views);
        }
    }

    fn draw(&mut self, ids: &EntityIds) {
        let Site {
            world,
            regions,
            annotations,
        } = &self.site;
        let viewers: Vec<Viewer> = (self.crowd.players.iter())
            .map(|(id, player)| {
                let selection = self.selected.get(id).copied().unwrap_or_default();
                let corners = |bounds: BlockBounds| {
                    let (low, high) = (bounds.min(), bounds.max());
                    [low.x, low.y, low.z, high.x, high.y, high.z]
                };
                let selected = selection.bounds().map(corners);
                let selected = selected.map(|bounds| (bounds, SELECTED));
                let pasted = self.ghosts.bounds(id).map(|bounds| (bounds, PASTED));
                Viewer {
                    id: *id,
                    eye: player.eye(),
                    rules: self.crowd.rules.get(id),
                    corners: if selection.extends {
                        [None; 2]
                    } else {
                        selection.corners
                    },
                    changes: player
                        .view
                        .as_ref()
                        .filter(|v| v.diff)
                        .and_then(|v| {
                            world
                                .nearby_changes(&v.worktree, player.eye().block_pos())
                                .ok()
                        })
                        .unwrap_or_default(),
                    boxes: selected.into_iter().chain(pasted).collect(),
                }
            })
            .collect();
        let annotations = annotations.list().cloned().collect();
        let regions = regions.list(world);
        self.drawing
            .update(&regions, annotations, &viewers, ids, &mut self.tracker);
    }

    /// Shows the players each other, what is drawn, and what blocks that broke show.
    fn show_entities(&mut self, setting: &mut Setting) {
        let players = &mut self.crowd.players;
        let each = players.iter_mut();
        let each = each.map(|(&key, player)| (key, &mut player.link, &mut player.avatar));
        let shown = show_avatars(&mut self.tracker, each, |pass| {
            self.drawing.feed(pass);
            self.ghosts.feed(pass);
            pass.show_near(take(&mut setting.broken), |_| true);
        });
        for failure in shown.failures {
            eprintln!("{failure}");
        }
        for (id, error) in shown.lost {
            if let Some(player) = self.crowd.take(&id) {
                println!("{} left: {error}", player.name());
            }
        }
    }
}

fn typed(player: &Player, names: Arc<Names>) -> Typed {
    Typed {
        at: player.position(),
        rotation: player.rotation(),
        names,
    }
}

/// What a request is called where it is written down: its operation, and the branch or the name in it.
fn named(request: &Request) -> (String, String) {
    match request {
        Request::Commit(commit) => ("commit".to_owned(), commit.branch.clone()),
        Request::Other { op, params } => {
            let name = ["branch", "name"].iter().find_map(|key| params.get(*key));
            let name = name.and_then(Value::as_str).unwrap_or_default();
            (op.clone(), name.to_owned())
        }
    }
}

fn warn_of_scratch(player: &mut Player, world: &World) -> std::result::Result<(), ConnError> {
    if let Some(parent) = world
        .worktrees
        .get(player.branch())
        .and_then(|tree| tree.scratch_of.as_ref())
    {
        player.say(chat::notice(format!(
            "Temporary worktree {}. //scratch discards it, //scratch apply writes to {parent}",
            player.branch()
        )))?;
    }
    Ok(())
}

/// What a command can change beside its player.
struct Of<'a> {
    site: &'a mut Site,
    rules: &'a mut AllRules,
    sessions: &'a mut HashMap<Uuid, Session>,
    records: &'a Records,
    /// Lines for everybody else.
    news: &'a mut Vec<Text>,
    unsaved: &'a mut bool,
}

/// Runs the commands in what a player typed, up to one that is about more than its world. That one is
/// returned, and the rest is left in `packets`.
fn run_typed(
    packets: &mut impl Iterator<Item = Serverbound>,
    id: Uuid,
    player: &mut Player,
    of: &mut Of,
    shared: &Shared,
) -> std::result::Result<Option<Command>, ConnError> {
    for packet in packets {
        let source = typed(player, Arc::new(Names::new(of.site, &shared.worlds)));
        let conn = &mut player.link.conn;
        let ran = (player.commands).read(&shared.commands, &packet, &source, conn)?;
        // A refused command is only for servers that ask for it.
        for command in ran.into_iter().flatten().flatten() {
            if matches!(command, Command::World(_) | Command::Memory) {
                return Ok(Some(command));
            }
            *of.unsaved = true;
            run(command, id, player, of)?;
        }
    }
    Ok(None)
}

/// Enter a shared scratch, or finish the one being viewed.
fn scratch(
    player: &mut Player,
    id: Uuid,
    of: &mut Of,
    apply: bool,
) -> std::result::Result<(), ConnError> {
    let branch = player.branch().to_owned();
    let world = &mut of.site.world;
    let parent = world
        .worktrees
        .get(&branch)
        .and_then(|tree| tree.scratch_of.clone());
    let Some(parent) = parent else {
        if apply {
            return player.say(chat::failed("View a scratch first"));
        }
        let name = match world.open_scratch(&branch) {
            Ok(name) => name,
            Err(error) => return player.say(chat::refused(&error)),
        };
        of.news.push(chat::notice(format!(
            "{} is viewing {name} from {branch}",
            player.name()
        )));
        return run(Command::View(name), id, player, of);
    };
    let outcome = if apply {
        let session = of.sessions.entry(id).or_default();
        session.apply_scratch(world, &branch).map(|changed| {
            format!(
                "Applied {branch} to {parent}, {}",
                count(changed, "block", "blocks")
            )
        })
    } else {
        world
            .remove_worktree(&branch, true)
            .map(|()| format!("Discarded {branch}. Back on {parent}"))
    };
    let line = match outcome {
        Ok(line) => line,
        Err(error) => return player.say(chat::refused(&error)),
    };
    of.site.regions.branch_removed(&branch);
    if parent == MAIN {
        player.view = None;
    } else if let Some(view) = &mut player.view {
        view.worktree = parent;
    }
    of.news
        .push(chat::notice(format!("{} closed {branch}", player.name())));
    player.say(chat::done(line))
}

/// Says the time of day, or changes it for everybody in the world.
fn on_time(time: Time, player: &mut Player, of: &mut Of) -> std::result::Result<(), ConnError> {
    let now = &mut of.site.world.time;
    match time {
        Time::Say => {}
        Time::Set(to) => *now = i64::from(to),
        Time::Add(ticks) => *now += i64::from(ticks),
    }
    let line = format!("Time is {}", now.rem_euclid(24000));
    if !matches!(time, Time::Say) {
        of.news.push(chat::notice(line.clone()));
    }
    player.say(chat::done(line))
}

fn run(
    command: Command,
    id: Uuid,
    player: &mut Player,
    of: &mut Of,
) -> std::result::Result<(), ConnError> {
    match command {
        Command::Scratch => return scratch(player, id, of, false),
        Command::ApplyScratch => return scratch(player, id, of, true),
        Command::Time(time) => return on_time(time, player, of),
        _ => {}
    }
    let Of {
        site,
        rules,
        sessions,
        records,
        ..
    } = of;
    match command {
        Command::ToggleDiff => {
            let Some(view) = player.view.as_mut() else {
                return player.say(chat::failed("View a worktree or scratch first"));
            };
            view.diff = !view.diff;
            let on = view.diff;
            let message = if on {
                chat::done(text!(
                    "Diff on • <green>added</green> <red>removed</red> <yellow>changed</yellow> (nearest 512 within 32 blocks)"
                ))
            } else {
                chat::done("Diff off")
            };
            player.say(message)
        }
        Command::Feedback(message) => {
            let Some(bounds) = sessions.entry(id).or_default().selection.bounds() else {
                return player.say(chat::failed("Select a box first"));
            };
            let result = site.world.feedback.add(
                player.name(),
                player.branch(),
                crate::selection::corners(bounds),
                &message,
            );
            player.say(match result {
                Ok(id) => chat::done(format!("Saved feedback #{id}")),
                Err(error) => chat::refused(&error),
            })
        }
        Command::Size => player.say(chat::selection_size(
            sessions.entry(id).or_default().selection,
        )),
        Command::SelectRegion(name) => {
            let selection = &mut sessions.entry(id).or_default().selection;
            player.say(
                match selection.region(&site.world, player.branch(), &site.regions, &name) {
                    Ok(()) => chat::selection_size(*selection),
                    Err(error) => chat::failed(error),
                },
            )
        }
        Command::Edit(edit) => {
            let from = player.stands();
            let session = sessions.entry(id).or_default();
            let (what, branch) = (edit.name(), player.branch());
            let label = site.world.label(branch);
            let place = Place {
                world: &mut site.world,
                branch,
            };
            let ran = records.during(what, &label, || session.run(edit, &from, place));
            player.say(match ran {
                Ok(line) => chat::done(line),
                Err(problem) => chat::failed(problem),
            })
        }
        // These were run above, or are the game's.
        Command::Scratch
        | Command::ApplyScratch
        | Command::Time(_)
        | Command::World(_)
        | Command::Memory => Ok(()),
        Command::Fly(to) => player.fly(to),
        Command::SwitchMode => player.switch_mode(),
        Command::View(name) => {
            let Some(worktree) = site.world.worktrees.get(&name) else {
                return player.say(chat::failed(text!("No worktree <aqua>{name}")));
            };
            let cells = count(worktree.size(), "changed cell", "changed cells");
            let shown = text!("<aqua>{name}").on_hover(text!("<gray>{cells}"));
            let already = player
                .view
                .as_ref()
                .is_some_and(|view| view.worktree == name);
            // Going from one worktree to another keeps where the first view started.
            let from = player.view.take().map(|view| view.from);
            let from = from.unwrap_or((player.position(), player.rotation()));
            player.view = Some(View {
                diff: false,
                worktree: name,
                from,
            });
            player.say(if already {
                chat::notice(text!("Already viewing {shown} {}", chat::leave()))
            } else {
                chat::done(text!("Viewing {shown} {}", chat::leave()))
            })?;
            warn_of_scratch(player, &site.world)
        }
        Command::Leave => {
            let Some(View {
                from: (position, rotation),
                ..
            }) = player.view.take()
            else {
                return player.say(chat::notice("Not viewing a worktree"));
            };
            player.teleport(position, rotation)?;
            player.say(chat::done("Back on main"))
        }
        Command::Worktrees => player.say(chat::worktrees(&site.world)),
        Command::Teleport(to) => player.go(to, &site.world),
        Command::Enter(name) => match site.regions.find(&site.world, &[Target::Name(name)]) {
            Ok(found) => go_into(player, &found[0], site),
            Err(error) => player.say(chat::refused(&error)),
        },
        Command::Region(command) => {
            let selection = sessions
                .get(&id)
                .and_then(|session| session.selection.bounds());
            let line = on_region(command, id, player, selection, site, rules);
            player.say(line.unwrap_or_else(|error| chat::refused(&error)))
        }
    }
}

/// Takes a player to the center of a region, or to the first free place above.
fn go_into(
    player: &mut Player,
    region: &Region,
    site: &Site,
) -> std::result::Result<(), ConnError> {
    let [x1, y1, z1, x2, y2, z2] = region.bounds;
    let world = &site.world;
    let Ok(view) = world.view(player.branch()) else {
        return Ok(());
    };
    let height = world.main.height();
    let (x, z) = (f64::from(x1 + x2 + 1) / 2.0, f64::from(z1 + z2 + 1) / 2.0);
    let middle = (y1 + y2 + 1).div_euclid(2);
    let mut eyes = (middle..height.max_y()).map(|feet| [x, f64::from(feet) + EYE_HEIGHT, z]);
    match eyes.find(|eye| !is_blocked(&view, height, *eye)) {
        Some(eye) => player.go(
            Teleport {
                eye,
                yaw: None,
                pitch: None,
            },
            world,
        ),
        None => player.say(chat::failed("Teleport target is blocked")),
    }
}

fn on_region(
    command: OnRegion,
    id: Uuid,
    player: &Player,
    selection: Option<BlockBounds>,
    site: &mut Site,
    rules: &mut AllRules,
) -> Result<Text> {
    let Site { world, regions, .. } = site;
    let with_rules = |found: Vec<Region>, rules: &AllRules| -> Vec<(Region, bool)> {
        let own = rules.get(&id);
        let shown = |region: &Region| own.is_none_or(|rules| rules.shows(region));
        found
            .into_iter()
            .map(|region| (region.clone(), shown(&region)))
            .collect()
    };
    let page = |head: Text, command: &str, found: Vec<Region>, page: usize, none: Text| {
        let pages = found.len().div_ceil(chat::PAGE);
        if found.is_empty() {
            chat::notice(none)
        } else if page > pages {
            chat::failed(format!("Page {page} does not exist"))
        } else {
            chat::page(head, command, &with_rules(found, rules), page)
        }
    };
    Ok(match command {
        OnRegion::Put { name, tags, color } => {
            let Some(bounds) = selection else {
                let hint = text!("<gray>With a wooden axe, or //pos1 and //pos2");
                return Ok(chat::failed(
                    Text::from("Select a box first").on_hover(hint),
                ));
            };
            let (low, high) = (bounds.min(), bounds.max());
            let replaced = regions.find(world, &[Target::Name(name.clone())]).is_ok();
            let draft = Draft {
                name,
                bounds: [low.x, low.y, low.z, high.x, high.y, high.z],
                tags: (!tags.is_empty()).then_some(tags),
                color,
                description: None,
            };
            let region = regions.put(draft, None, Source::Player)?;
            let word = if replaced { "Replaced" } else { "Saved" };
            chat::done(text!("{word} {}", chat::region(&region)))
        }
        OnRegion::List {
            tag: None,
            page: number,
        } => page(
            text!("Regions in <aqua>{}", world.name),
            "list",
            regions.list(world),
            number,
            text!("No regions in <aqua>{}", world.name),
        ),
        OnRegion::List {
            tag: Some(tag),
            page: number,
        } => page(
            text!("Tagged <aqua>#{tag}"),
            &format!("list #{tag}"),
            regions.find(world, &[Target::Tag(tag.clone())])?,
            number,
            text!("Nothing has <aqua>#{tag}"),
        ),
        OnRegion::Here { page: number } => {
            let at = player.position().block_pos();
            let mut found = regions.list(world);
            found.retain(|region| {
                let [x1, y1, z1, x2, y2, z2] = region.bounds;
                let low = BlockPos::new(x1, y1, z1);
                BlockBounds::new(low, BlockPos::new(x2, y2, z2)).contains(at)
            });
            page(
                "Regions here".into(),
                "here",
                found,
                number,
                "You are in no region".into(),
            )
        }
        OnRegion::Rule { show, target } => {
            let matches = regions.find(world, std::slice::from_ref(&target))?.len();
            let name = match &target {
                Target::Name(name) => text!("<aqua>{name}"),
                Target::Tag(tag) => text!("<aqua>#{tag}"),
                Target::All => "all regions".into(),
            };
            let now = count(
                matches,
                "region now, for you only",
                "regions now, for you only",
            );
            rules.entry(id).or_default().add(show, target);
            let word = if show { "Showing" } else { "Hiding" };
            chat::done(text!("{word} {}", name.on_hover(text!("<gray>{now}"))))
        }
        OnRegion::Tag { name, add, remove } => {
            let region = regions.tag(world, &name, &add, &remove)?;
            chat::done(text!("Tagged {}", chat::region(&region)))
        }
        OnRegion::Remove(target) => {
            let removed = regions.remove(world, &[target])?;
            match &removed[..] {
                [] => chat::notice("Nothing to remove"),
                [name] => chat::done(text!("Removed <aqua>{name}")),
                all => chat::done(format!("Removed {} regions", all.len())),
            }
        }
    })
}
