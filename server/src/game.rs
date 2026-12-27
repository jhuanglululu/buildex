//! The game loop: it owns the world and the players, and serves the protocol between its ticks.

use std::collections::{BTreeMap, HashMap};
use std::mem::take;
use std::sync::Arc;
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant, SystemTime};

use serde_json::Value;
use simc::data::{Aabb, EntityId};
use simc::entity::{EntityIds, EntityTracker, show_avatars};
use simc::prelude::*;
use simc::proto::{DUPLICATE_LOGIN, GameProfile, NetworkTags, Text};
use simc::sync::{ChunkChange, LightChanges, change_packets_from};
use simc::tokio::Logins;
use simc::world::{BlockBounds, ChangeLog, ChunkStore, TrackedLayer};

use crate::block::Block;
use crate::chat;
use crate::commands::{Command, Dispatcher, Names, Region as OnRegion, Source as Typed, Time};
use crate::drawing::{Drawing, PASTED, SELECTED, Viewer};
use crate::edit::{Place, Selection, Session};
use crate::error::{Error, Result, count};
use crate::ghost::Ghosts;
use crate::memory::{Part, Records, parts};
use crate::player::{EYE_HEIGHT, Player, Setting, View, is_blocked, nearest_standing};
use crate::protocol::{Blocked, Players, Reply, Request, Site, Teleport, answer};
use crate::regions::{Draft, Region, Source, Target};
use crate::saving::{AllRules, Writer};
use crate::socket::Call;
use crate::world::{MAIN, Scratch, WORLD, World, Worlds};

const TICK: Duration = Duration::from_millis(50);
/// How often what is drawn is brought to the regions there are and to where the players are.
const DRAWN_EVERY: u64 = 5;
/// How often the sizes of the parts are written down, in ticks.
const SIZED_EVERY: u64 = 1200;
/// How often the light of chunks that nobody sees is let go, in ticks.
const UNLOADED_EVERY: u64 = 200;

pub struct Game {
    pub site: Site,
    pub crowd: Crowd,
    pub setting: Setting,
    pub commands: Dispatcher,
    pub writer: Writer,
    guests: Guests,
    ids: EntityIds,
    tracker: EntityTracker<Uuid>,
    drawing: Drawing,
    /// The selections that are drawn.
    selected: BTreeMap<Uuid, Selection>,
    ghosts: Ghosts,
    records: Records,
    /// The sizes of the parts written down last.
    sizes: Vec<usize>,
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

/// Everybody who plays.
pub struct Crowd {
    pub players: HashMap<Uuid, Player>,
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
        self.players.retain(|id, player| match step(id, player) {
            Ok(()) => true,
            Err(error) => stays(player, &error),
        });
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
                format!("No player named {to} is in world {WORLD}."),
            )),
            None => Err(Error::new(
                "no_players",
                format!("No players are in world {WORLD}."),
            )),
        }
    }
}

impl Game {
    pub fn new(
        site: Site,
        rules: AllRules,
        setting: Setting,
        commands: Dispatcher,
        writer: Writer,
        records: Records,
        guests: Guests,
    ) -> Game {
        Game {
            site,
            crowd: Crowd {
                players: HashMap::new(),
                sessions: HashMap::new(),
                rules,
            },
            setting,
            commands,
            writer,
            guests,
            ids: EntityIds::new(),
            tracker: EntityTracker::new(),
            drawing: Drawing::default(),
            selected: BTreeMap::new(),
            ghosts: Ghosts::default(),
            records,
            sizes: Vec::new(),
            unsaved: false,
        }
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
                Ok(Call { request, reply }) => {
                    self.unsaved |= !request.only_reads();
                    let (what, name) = named(&request);
                    let answered = self.records.during(&what, &name, || {
                        answer(&mut self.site, &mut self.crowd, request)
                    });
                    let records = self.records.clone();
                    let answered = answered.map(|answered| match answered {
                        Reply::Later(work) => Reply::Later(Box::new(move || {
                            records.during(&format!("{what} answer"), &name, work)
                        })),
                        now => now,
                    });
                    // The client can be gone.
                    let _ = reply.send(answered);
                }
                Err(RecvTimeoutError::Timeout) => return,
                Err(RecvTimeoutError::Disconnected) => return std::thread::sleep(left),
            }
            if left.is_zero() {
                return;
            }
        }
    }

    fn join(&mut self, logins: &mut Logins, tags: &NetworkTags) {
        let players = &mut self.crowd.players;
        let update = logins.update(Instant::now(), tags, players.len(), |id| {
            players.contains_key(&id)
        });
        for profile in update.duplicates {
            if let Some(mut player) = players.remove(&profile.id) {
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
            let joined =
                Player::join(joined, self.ids.next(), &self.setting).and_then(|mut player| {
                    let source = typed(&player, Arc::new(Names::new(&self.site)));
                    (player.commands).send(&self.commands, &source, &mut player.link.conn)?;
                    warn_of_scratch(&mut player, &self.site.world)?;
                    Ok(player)
                });
            match joined {
                Ok(player) => {
                    println!("{} joined", player.name());
                    players.insert(id, player);
                }
                Err(error) => eprintln!("A player couldn't join: {error}"),
            }
        }
    }

    fn tick(&mut self, ticks: u64) {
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
        self.leave_removed();
        let (world, setting) = (&mut self.site.world, &mut self.setting);
        let unsaved = &mut self.unsaved;
        let records = &self.records;
        let mut sessions = take(&mut self.crowd.sessions);
        self.crowd.each(|id, player| {
            let session = sessions.entry(*id).or_default();
            *unsaved |= records.during("by hand", "", || {
                player.read(world, session, setting, &bodies)
            })?;
            Ok(())
        });
        self.crowd.sessions = sessions;
        self.run_commands();
        let time = self.site.world.time;
        self.crowd.each(|_, player| player.show_time(time));
        let records = self.records.clone();
        records.during("send blocks", "", || self.send_blocks());
        if ticks.is_multiple_of(UNLOADED_EVERY) {
            self.unload_light();
        }
        records.during("//preview", "", || self.show_pastes());
        let selected = self.selections();
        if ticks.is_multiple_of(DRAWN_EVERY) || selected != self.selected {
            self.selected = selected;
            self.draw();
        }
        self.show_entities();
        self.crowd.each(|_, player| player.link.conn.flush());

        if self.unsaved && self.writer.is_due() {
            self.unsaved = false;
            let (writer, site, rules) = (&mut self.writer, &self.site, &self.crowd.rules);
            (self.records).during("copy for save", "", || writer.save(site, rules));
        }
        if ticks.is_multiple_of(SIZED_EVERY) {
            let parts = sizes(&self.site.world, &self.crowd.players, &self.crowd.sessions);
            let sizes = parts.iter().map(|part| part.bytes).collect();
            if sizes != self.sizes {
                self.sizes = sizes;
                self.records.parts(&parts);
            }
        }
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
    fn show_pastes(&mut self) {
        let Crowd {
            players, sessions, ..
        } = &self.crowd;
        self.ghosts.retain(|id| players.contains_key(id));
        for (id, player) in players {
            let clipboard = sessions.get(id).and_then(Session::preview);
            let at = player.stands().at;
            self.ghosts.show(*id, clipboard, at, &self.ids);
        }
    }

    fn run_commands(&mut self) {
        let Game {
            site,
            crowd,
            commands,
            unsaved,
            records,
            ..
        } = self;
        let typed_something = crowd.players.iter_mut().filter_map(|(id, player)| {
            let packets = take(&mut player.typed);
            (!packets.is_empty()).then_some((*id, packets))
        });
        for (id, packets) in typed_something.collect::<Vec<_>>() {
            let Some(player) = crowd.players.get_mut(&id) else {
                continue;
            };
            let (rules, sessions) = (&mut crowd.rules, &mut crowd.sessions);
            // What the others are told of these commands.
            let mut news = Vec::new();
            let ran = packets.iter().try_for_each(|packet| {
                let source = typed(player, Arc::new(Names::new(site)));
                let conn = &mut player.link.conn;
                let ran = player.commands.read(commands, packet, &source, conn)?;
                // A refused command is only for servers that ask for it.
                for command in ran.into_iter().flatten().flatten() {
                    *unsaved = true;
                    let mut of = Of {
                        site,
                        rules,
                        sessions,
                        records,
                        news: &mut news,
                    };
                    run(command, id, player, &mut of)?;
                }
                Ok(())
            });
            let ran = ran.and_then(|()| {
                let source = typed(player, Arc::new(Names::new(site)));
                (player.commands).answer(commands, &source, &mut player.link.conn)
            });
            if let Err(error) = ran
                && !stays(player, &error)
            {
                crowd.players.remove(&id);
            }
            for (other, player) in &mut crowd.players {
                for line in news.iter().filter(|_| *other != id) {
                    // The next tick takes out a player whose connection is over.
                    let _ = player.say(line.clone());
                }
            }
        }
    }

    /// Takes the viewers of worktrees that are gone back to `main`.
    fn leave_removed(&mut self) {
        let removed = &self.site.world.removed;
        for (name, _) in removed {
            let sessions = self.crowd.sessions.values_mut();
            sessions.for_each(|session| session.branch_removed(name));
        }
        if removed.is_empty() {
            return;
        }
        self.crowd.each(|_, player| {
            let gone = |view: &mut View| removed.iter().any(|(name, _)| *name == view.worktree);
            if let Some(View {
                from: (position, rotation),
                ..
            }) = player.view.take_if(gone)
            {
                player.teleport(position, rotation)?;
                player.say(chat::notice("Worktree removed; back on main"))?;
            }
            Ok(())
        });
    }

    /// Sends every player the blocks that changed in what it sees, and their light: `main`, and the
    /// worktree it views as a layer over it.
    fn send_blocks(&mut self) {
        let world = &mut self.site.world;
        let main_log = world.main.take_changes();
        let mut logs: BTreeMap<String, ChangeLog> = (world.worktrees.iter_mut())
            .map(|(name, worktree)| (name.clone(), worktree.layer.take_changes()))
            .collect();
        let removed = take(&mut world.removed);
        let world = &*world;
        let (lights, records) = (&mut self.setting.lights, &self.records);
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
            let light = records.during("light", &branch, || {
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
            let mut entered = records.during("light", branch, || {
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
        let lights = &mut self.setting.lights;
        for branch in lights.branches().cloned().collect::<Vec<_>>() {
            let players = self.crowd.players.values();
            let here = players.filter(|player| player.sent.as_deref().unwrap_or(MAIN) == branch);
            let views = here.map(|player| &player.link.view);
            lights.unload_outside(&branch, views);
        }
    }

    fn draw(&mut self) {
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
                    boxes: selected.into_iter().chain(pasted).collect(),
                }
            })
            .collect();
        let annotations = annotations.list().cloned().collect();
        let regions = regions.list(world);
        self.drawing.update(
            &regions,
            annotations,
            &viewers,
            &self.ids,
            &mut self.tracker,
        );
    }

    /// Shows the players each other, what is drawn, and what blocks that broke show.
    fn show_entities(&mut self) {
        let players = &mut self.crowd.players;
        let each = players.iter_mut();
        let each = each.map(|(&key, player)| (key, &mut player.link, &mut player.avatar));
        let shown = show_avatars(&mut self.tracker, each, |pass| {
            self.drawing.feed(pass);
            self.ghosts.feed(pass);
            pass.show_near(take(&mut self.setting.broken), |_| true);
        });
        for failure in shown.failures {
            eprintln!("{failure}");
        }
        for (id, error) in shown.lost {
            if let Some(player) = players.remove(&id) {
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

fn sizes(
    world: &World,
    players: &HashMap<Uuid, Player>,
    sessions: &HashMap<Uuid, Session>,
) -> Vec<Part> {
    let names = sessions.iter().map(|(id, session)| {
        let name = players.get(id).map_or("somebody away", Player::name);
        (name, session)
    });
    let mut names: Vec<_> = names.collect();
    names.sort_by_key(|(name, _)| *name);
    parts(world, names)
}

/// Says that a scratch is open where the player is: what it builds there is taken back too.
fn warn_of_scratch(player: &mut Player, world: &World) -> std::result::Result<(), ConnError> {
    if world.scratches.contains_key(player.branch()) {
        return player.say(chat::notice(scratch_line("A scratch is open here")));
    }
    Ok(())
}

fn scratch_line(line: &str) -> Text {
    Text::from(line.to_owned()).on_hover(text!(
        "<gray>//scratch takes back every block that<newline>players changed here since it was opened;<newline>//scratch apply keeps them"
    ))
}

/// What a command can change beside its player.
struct Of<'a> {
    site: &'a mut Site,
    rules: &'a mut AllRules,
    sessions: &'a mut HashMap<Uuid, Session>,
    records: &'a Records,
    /// Lines for everybody else.
    news: &'a mut Vec<Text>,
}

/// Opens a scratch on the player's branch, or closes the one that is open.
fn scratch(player: &mut Player, id: Uuid, of: &mut Of) -> std::result::Result<(), ConnError> {
    let branch = player.branch().to_owned();
    let (world, name) = (&mut of.site.world, player.name().to_owned());
    if !world.scratches.contains_key(&branch) {
        world.scratches.insert(branch.clone(), Scratch::default());
        let sessions = of.sessions.values_mut();
        sessions.for_each(|session| session.open_scratch(&branch));
        let line = format!("{name} opened a scratch on {branch}");
        of.news.push(chat::notice(scratch_line(&line)));
        return player.say(chat::done(scratch_line(
            "Scratch open; //scratch clears it",
        )));
    }
    let closed = (of.records).during("//scratch", &branch, || world.close_scratch(&branch));
    match closed {
        Ok(closed) => {
            let (way, count) = closed.unwrap_or_default();
            let mut way = (count > 0).then_some(way);
            for (other, session) in of.sessions.iter_mut() {
                let way = if *other == id { way.take() } else { None };
                session.close_scratch(&branch, way);
            }
            of.news
                .push(chat::notice(format!("{name} cleared the scratch")));
            let blocks = self::count(count, "block", "blocks");
            player.say(chat::done(format!("Scratch cleared, {blocks}")))
        }
        Err(error) => player.say(chat::refused(&error)),
    }
}

/// Closes the scratch that is open on the player's branch, and keeps what players built in it.
fn apply_scratch(player: &mut Player, of: &mut Of) -> std::result::Result<(), ConnError> {
    let branch = player.branch().to_owned();
    if of.site.world.scratches.remove(&branch).is_none() {
        return player.say(chat::failed("No scratch is open here"));
    }
    let sessions = of.sessions.values_mut();
    sessions.for_each(|session| session.apply_scratch(&branch));
    let line = format!("{} applied the scratch", player.name());
    of.news.push(chat::notice(line));
    player.say(chat::done("Scratch applied, its blocks stay"))
}

/// Says the time of day, or changes it for everybody.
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
        Command::Scratch => return scratch(player, id, of),
        Command::ApplyScratch => return apply_scratch(player, of),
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
        Command::Edit(edit) => {
            let from = player.stands();
            let session = sessions.entry(id).or_default();
            let (what, branch) = (edit.name(), player.branch());
            let place = Place {
                world: &mut site.world,
                branch,
            };
            let ran = records.during(what, branch, || session.run(edit, &from, place));
            player.say(match ran {
                Ok(line) => chat::done(line),
                Err(problem) => chat::failed(problem),
            })
        }
        // These were run above.
        Command::Scratch | Command::ApplyScratch | Command::Time(_) => Ok(()),
        Command::Memory => {
            let edits = sessions.iter().map(|(other, session)| {
                let name = if *other == id {
                    player.name()
                } else {
                    "others"
                };
                (name, session)
            });
            let parts = parts(&site.world, edits);
            player.say(chat::memory(&parts))
        }
        Command::Fly(to) => player.fly(to),
        Command::Jump => player.jump(&site.world),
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
        Command::Worktrees => {
            let worktrees = site.world.worktrees.iter();
            let sizes = worktrees.map(|(name, worktree)| (name.clone(), worktree.size()));
            player.say(chat::worktrees(&sizes.collect::<Vec<_>>()))
        }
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
            text!("Regions in <aqua>{WORLD}"),
            "list",
            regions.list(world),
            number,
            text!("No regions in <aqua>{WORLD}"),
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
