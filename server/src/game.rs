//! The game loop: it owns the world and the players, and serves the protocol between its ticks.

use std::collections::{BTreeMap, HashMap};
use std::mem::take;
use std::sync::Arc;
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant, SystemTime};

use serde_json::Value;
use simc::commands::StringReader;
use simc::data::{Aabb, EntityId};
use simc::entity::{EntityIds, EntityTracker, show_avatars};
use simc::prelude::*;
use simc::proto::{DUPLICATE_LOGIN, GameProfile, NetworkTags, Text};
use simc::sync::{ChunkChange, change_packets};
use simc::tokio::Logins;
use simc::world::{BlockBounds, ChangeLog, Patch};

use crate::block::Block;
use crate::chat;
use crate::commands::{Command, Dispatcher, Names, Region as OnRegion, Source as Typed};
use crate::drawing::{Drawing, Viewer};
use crate::error::{Error, Result, count};
use crate::player::{EYE_HEIGHT, Player, Sent, Setting, View, is_blocked, nearest_standing};
use crate::protocol::{Blocked, Players, Site, Teleport, answer};
use crate::regions::{Draft, Region, Source, Target};
use crate::saving::{AllRules, Writer};
use crate::socket::Call;
use crate::world::{WORLD, Worlds};

const TICK: Duration = Duration::from_millis(50);
/// How often what is drawn is brought to the regions there are and to where the players are.
const DRAWN_EVERY: u64 = 5;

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
            Err(error) => {
                println!("{} left: {error}", player.name());
                false
            }
        });
    }
}

impl Players for Crowd {
    fn seen(&self, site: &Site) -> Vec<Value> {
        self.sorted()
            .into_iter()
            .map(|player| player.seen(&site.world.main))
            .collect()
    }

    fn captured(&self, site: &Site, bounds: BlockBounds) -> Vec<Value> {
        let mut inside: Vec<(&Uuid, &Player)> = (self.players.iter())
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
        let blocked = teleport.filter(|to| is_blocked(main, to.eye));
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
        guests: Guests,
    ) -> Game {
        Game {
            site,
            crowd: Crowd {
                players: HashMap::new(),
                rules,
            },
            setting,
            commands,
            writer,
            guests,
            ids: EntityIds::new(),
            tracker: EntityTracker::new(),
            drawing: Drawing::default(),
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
                    // The client can be gone.
                    let _ = reply.send(answer(&mut self.site, &mut self.crowd, request));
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
                    player.link.conn.send(&self.commands.tree(&source))?;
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
            .map(|player| {
                let entity = &player.avatar.entity;
                (
                    entity.body.id(),
                    entity.body.bounds(player.avatar.look.pose),
                )
            })
            .collect();
        let (main, setting) = (&mut self.site.world.main, &mut self.setting);
        let unsaved = &mut self.unsaved;
        self.crowd.each(|_, player| {
            *unsaved |= player.read(main, setting, &bodies)?;
            let stands = player.stands().at;
            player.session.follow(stands);
            Ok(())
        });
        self.run_commands();
        self.leave_removed();
        self.send_blocks();
        if ticks.is_multiple_of(DRAWN_EVERY) {
            self.draw();
        }
        self.show_entities();
        self.crowd.each(|_, player| player.link.conn.flush());

        if self.unsaved && self.writer.is_due() {
            self.unsaved = false;
            self.writer.save(&self.site, &self.crowd.rules);
        }
    }

    fn run_commands(&mut self) {
        let Game {
            site,
            crowd,
            commands,
            unsaved,
            ..
        } = self;
        let mut asked = Vec::new();
        for (id, player) in &mut crowd.players {
            let suggestion = player
                .suggestion
                .take()
                .map(|(id, partial)| (id, partial.to_owned()));
            if !player.typed.is_empty() || suggestion.is_some() {
                asked.push((*id, take(&mut player.typed), suggestion));
            }
        }
        for (id, lines, suggestion) in asked {
            let Some(player) = crowd.players.get_mut(&id) else {
                continue;
            };
            let rules = &mut crowd.rules;
            let ran = lines.into_iter().try_for_each(|line| {
                let parsed = commands.parse(line, typed(player, Arc::new(Names::new(site))));
                match commands.execute(&parsed) {
                    Ok(values) => values.into_iter().try_for_each(|command| {
                        *unsaved = true;
                        run(command, id, player, site, rules)
                    }),
                    Err(error) => error.send(&mut player.link.conn),
                }
            });
            let ran = ran.and_then(|()| {
                let Some((request, partial)) = suggestion else {
                    return Ok(());
                };
                let mut reader = StringReader::new(partial);
                if reader.peek() == Some('/') {
                    reader.skip();
                }
                let parsed = commands.parse(reader, typed(player, Arc::new(Names::new(site))));
                let suggestions = commands.completion_suggestions(&parsed);
                player.link.conn.send(&suggestions.into_packet(request))
            });
            if let Err(error) = ran {
                println!("{} left: {error}", player.name());
                crowd.players.remove(&id);
            }
        }
    }

    /// Takes the viewers of worktrees that are gone back to `main`.
    fn leave_removed(&mut self) {
        let removed = &self.site.world.removed;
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

    /// Sends every player the blocks that changed in what it sees: `main`, the worktree it views and
    /// the edit it is shown, each a layer over the one before.
    fn send_blocks(&mut self) {
        let world = &mut self.site.world;
        let main_log = world.main.take_changes();
        let logs: BTreeMap<String, ChangeLog> = (world.worktrees.iter_mut())
            .map(|(name, worktree)| (name.clone(), worktree.layer.take_changes()))
            .collect();
        let removed = take(&mut world.removed);
        let world = &*world;
        let encoder = &self.setting.encoder;
        // The players without layers of their own share the packets of their branch.
        let mut shared: HashMap<Option<String>, Vec<ChunkChange>> = HashMap::new();
        let none = Patch::new();
        let now = Instant::now();
        self.crowd.each(|_, player| {
            let next = Sent {
                worktree: player.view.as_ref().map(|view| view.worktree.clone()),
                preview: player.session.shown().cloned(),
            };
            let before = std::mem::replace(&mut player.sent, next.clone());
            // What this player alone sees change: a layer that was added or taken away.
            let mut own = ChangeLog::new();
            if before.worktree != next.worktree {
                let cells = |name: &String| {
                    let gone = removed.iter().find(|(gone, _)| gone == name);
                    let gone = gone.map(|(_, worktree)| worktree);
                    let worktree = gone.or_else(|| world.worktrees.get(name));
                    worktree.map_or_else(ChangeLog::new, |worktree| {
                        ChangeLog::from(&worktree.as_patch())
                    })
                };
                [&before.worktree, &next.worktree]
                    .into_iter()
                    .flatten()
                    .for_each(|name| own.append(cells(name)));
            }
            let same = match (&before.preview, &next.preview) {
                (Some(before), Some(next)) => Arc::ptr_eq(before, next),
                (before, next) => before.is_none() && next.is_none(),
            };
            if !same {
                let patches = [&before.preview, &next.preview];
                patches
                    .into_iter()
                    .flatten()
                    .for_each(|patch| own.append(ChangeLog::from(&**patch)));
            }

            let mut layers = Worlds::new(Block::AIR, simc::data::BiomeId::PLAINS)
                .with_log(&world.main, main_log.clone());
            if let Some(name) = &next.worktree
                && let Some(worktree) = world.worktrees.get(name)
            {
                layers = layers.with_log(&worktree.layer, logs[name].clone());
            }
            if own.is_empty() && next.preview.is_none() {
                let changes = shared
                    .entry(next.worktree)
                    .or_insert_with(|| change_packets(&mut layers, encoder));
                return player.update(&layers, changes, encoder, now);
            }
            let preview = next.preview.as_deref().unwrap_or(&none);
            let mut layers = layers.with_log(preview, own);
            let changes = change_packets(&mut layers, encoder);
            player.update(&layers, &changes, encoder, now)
        });
    }

    fn draw(&mut self) {
        let Site {
            world,
            regions,
            annotations,
        } = &self.site;
        let viewers: Vec<Viewer> = (self.crowd.players.iter())
            .map(|(id, player)| Viewer {
                id: *id,
                eye: player.eye(),
                rules: self.crowd.rules.get(id),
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

fn run(
    command: Command,
    id: Uuid,
    player: &mut Player,
    site: &mut Site,
    rules: &mut AllRules,
) -> std::result::Result<(), ConnError> {
    match command {
        Command::Edit(edit) => {
            if player.view.is_some() {
                return player.say(chat::notice(text!(
                    "Read-only while viewing {}",
                    chat::leave()
                )));
            }
            let from = player.stands();
            let line = match player.session.run(edit, &from, &mut site.world.main) {
                Ok(said) if said.asks => chat::asks(&said.line),
                Ok(said) => chat::done(said.line),
                Err(problem) => chat::failed(problem),
            };
            player.say(line)
        }
        Command::View(name) => {
            let Some(worktree) = site.world.worktrees.get(&name) else {
                return player.say(chat::failed(text!("No worktree <aqua>{name}")));
            };
            let cells = count(worktree.size(), "changed cell", "changed cells");
            let shown = text!("<aqua>{name}").on_hover(text!("<gray>{cells}"));
            player.session.cancel();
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
            })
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
        Command::Teleport(to) => player.go(to, &site.world.main),
        Command::Enter(name) => match site.regions.find(&site.world, &[Target::Name(name)]) {
            Ok(found) => go_into(player, &found[0], site),
            Err(error) => player.say(chat::refused(&error)),
        },
        Command::Region(command) => {
            let line = on_region(command, id, player, site, rules);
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
    let main = &site.world.main;
    let (x, z) = (f64::from(x1 + x2 + 1) / 2.0, f64::from(z1 + z2 + 1) / 2.0);
    let middle = (y1 + y2 + 1).div_euclid(2);
    let mut eyes = (middle..main.height().max_y()).map(|feet| [x, f64::from(feet) + EYE_HEIGHT, z]);
    match eyes.find(|eye| !is_blocked(main, *eye)) {
        Some(eye) => player.go(
            Teleport {
                eye,
                yaw: None,
                pitch: None,
            },
            main,
        ),
        None => player.say(chat::failed("Teleport target is blocked")),
    }
}

fn on_region(
    command: OnRegion,
    id: Uuid,
    player: &Player,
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
            let Some(bounds) = player.session.selection() else {
                let hint = text!("<gray>Use //pos1 and //pos2");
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
