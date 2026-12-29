//! The files of the server.
//!
//! Each world has a folder: `world` the data folder itself, and the others `worlds/NAME` in it.
//!
//! A save is everything of a world at one moment: `main`, each worktree and `state.json`. Checkpoints are kept
//! beside the saves, since they never change. A save names the ones it needs, so it writes only the
//! new ones, and one that no save names any more is removed.

use std::collections::btree_map::Entry as Slot;
use std::collections::{BTreeMap, HashSet, VecDeque};
use std::error::Error;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{SyncSender, sync_channel};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use simc::proto::{LoadError, Registries};
use simc::save::{ReadError, SaveFolder, Snapshot, snapshot, snapshot_patch};
use simc::world::{ChunkStore, Patch, Tracked, Unconverted, WorldHeight};
use uuid::Uuid;

use crate::block::Block;
use crate::flat::{FlatStore, Kind};
use crate::history::{CellStep, Checkpoint, Edit, History, Record, Step};
use crate::memory::Records;
use crate::protocol::Site;
use crate::regions::{Regions, Rules};
use crate::world::{NOON, Scratch, WORLD, Way, Worktree, World, check_world_name, height};

/// zstd's level, which `simc::save` advises for a server that runs.
pub const COMPRESSION: i32 = 3;
const MAIN_FILE: &str = "main";
const STATE_FILE: &str = "state.json";
const WORLDS_FOLDER: &str = "worlds";

type Failure = Box<dyn Error + Send + Sync>;
pub type AllRules = BTreeMap<Uuid, Rules>;

/// A checkpoint and where its patches are.
#[derive(Serialize, Deserialize)]
struct Entry {
    file: String,
    #[serde(flatten)]
    checkpoint: Checkpoint,
}

#[derive(Serialize, Deserialize, Default)]
struct Log {
    log: Vec<Entry>,
    undone: Vec<Entry>,
}

#[derive(Serialize, Deserialize)]
struct WorktreeState {
    merged_at: Option<String>,
    undone_merge: Option<String>,
    #[serde(flatten)]
    history: Log,
}

#[derive(Serialize, Deserialize)]
struct State {
    /// Saves from before there were void worlds have none.
    #[serde(default)]
    kind: Kind,
    last_checkpoint: u64,
    main: Log,
    worktrees: BTreeMap<String, WorktreeState>,
    regions: Regions,
    rules: AllRules,
    /// The branches with an open scratch.
    #[serde(default)]
    scratches: Vec<String>,
    #[serde(default = "noon")]
    time: i64,
}

fn noon() -> i64 {
    NOON
}

/// Everything of a world at one moment, to write on another thread.
pub struct Copy {
    world: String,
    registries: Arc<Registries>,
    files: Vec<(String, Snapshot<Block>)>,
    /// The checkpoints that no save has named before.
    records: Vec<Arc<Record>>,
    state: State,
}

/// What is saved of a world.
pub type Saved = (World, Regions, AllRules);

/// The folder of one world.
pub struct Saves {
    world: String,
    root: PathBuf,
    folder: SaveFolder,
}

pub fn copy(world: &World, regions: &Regions, rules: &AllRules) -> Copy {
    let mut records = Vec::new();
    let mut entries = |history: &History| {
        let mut entry = |record: &Arc<Record>| {
            let file = record.file.get_or_init(|| {
                records.push(record.clone());
                format!("{}-{}", record.checkpoint.id, crate::protocol::new_id())
            });
            Entry {
                file: file.clone(),
                checkpoint: record.checkpoint.clone(),
            }
        };
        Log {
            log: history.log.iter().map(&mut entry).collect(),
            undone: history.undone.iter().map(&mut entry).collect(),
        }
    };
    let height = world.main.height();
    let main = snapshot(world.main.inner(), world.main.held().chunk_positions());
    let mut files = vec![(MAIN_FILE.to_owned(), main)];
    let mut worktrees = BTreeMap::new();
    for (name, worktree) in &world.worktrees {
        files.push((
            format!("worktree-{name}"),
            snapshot_patch(&worktree.as_patch(), height),
        ));
        files.push((
            format!("base-{name}"),
            snapshot_patch(&worktree.base, height),
        ));
        files.push((
            format!("original-{name}"),
            snapshot_patch(&worktree.original, height),
        ));
        let state = WorktreeState {
            merged_at: worktree.merged_at.clone(),
            undone_merge: worktree.undone_merge.clone(),
            history: entries(&worktree.history),
        };
        worktrees.insert(name.clone(), state);
    }
    for (branch, scratch) in &world.scratches {
        let Scratch { before, left } = scratch;
        for (part, patch) in [
            ("shown", &before.shown),
            ("layer", &before.layer),
            ("base", &before.base),
            ("left", left),
        ] {
            files.push((
                format!("scratch-{part}-{branch}"),
                snapshot_patch(patch, height),
            ));
        }
    }
    let main = entries(&world.history);
    Copy {
        world: world.name.clone(),
        registries: world.registries.clone(),
        files,
        records,
        state: State {
            kind: world.kind(),
            last_checkpoint: world.last_checkpoint,
            main,
            worktrees,
            regions: regions.clone(),
            rules: rules.clone(),
            scratches: world.scratches.keys().cloned().collect(),
            time: world.time,
        },
    }
}

/// The patches of an edit, by the names of their files.
pub fn patches(edit: &Edit) -> Vec<(&'static str, &Patch<Block>)> {
    let mut patches = vec![
        ("undo", &edit.shown.undo),
        ("redo", &edit.shown.redo),
        ("found", &edit.found),
    ];
    if let Some(cells) = &edit.cells {
        patches.extend([
            ("layer-undo", &cells.layer.undo),
            ("layer-redo", &cells.layer.redo),
            ("base-undo", &cells.base.undo),
            ("base-redo", &cells.base.redo),
        ]);
    }
    patches
}

impl Saves {
    pub fn open(data: &Path, world: &str) -> Result<Saves, Failure> {
        let root = if world == WORLD {
            data.to_owned()
        } else {
            data.join(WORLDS_FOLDER).join(world)
        };
        let folder = SaveFolder::open(root.join("saves"))?;
        fs::create_dir_all(root.join("checkpoints"))?;
        Ok(Saves {
            world: world.to_owned(),
            root,
            folder,
        })
    }

    /// The newest save. Without one the first world is a new flat one, and another can't be loaded.
    pub fn load(&self, registries: Arc<Registries>) -> Result<Saved, Failure> {
        let Some(save) = self.folder.newest() else {
            if self.world != WORLD {
                return Err(format!("{} has no complete save", self.root.display()).into());
            }
            let world = World::new(&self.world, Kind::Flat, registries);
            return Ok((world, Regions::default(), AllRules::new()));
        };
        self.read(save, registries).map_err(|error| {
            format!("{} can't be read: {}", save.display(), explained(&error)).into()
        })
    }

    fn read(&self, save: &Path, registries: Arc<Registries>) -> Result<Saved, Failure> {
        let mut state: State = serde_json::from_slice(&fs::read(save.join(STATE_FILE))?)?;
        state.regions.upgrade();
        let height = height();
        let mut main = FlatStore::new(height, state.kind);
        let path = save.join(format!("{MAIN_FILE}.simc"));
        let files = simc::save::open(&[path])?;
        let names = files.names(&registries, Unconverted::Error)?;
        for position in files.chunk_positions() {
            let place = main.hold(position);
            let place = place.ok_or_else(|| format!("{position:?} is outside the world"))?;
            let saved = files.chunk(position, &names)?;
            *place = saved
                .ok_or_else(|| format!("{position:?} is missing"))?
                .chunk;
        }
        let mut worktrees = BTreeMap::new();
        for (name, saved) in state.worktrees {
            let layer = read_patch(&save.join(format!("worktree-{name}.simc")), &registries)?;
            let mut worktree = Worktree::new(height);
            worktree.fill(layer);
            worktree.base = read_patch(&save.join(format!("base-{name}.simc")), &registries)?;
            let original = save.join(format!("original-{name}.simc"));
            // Saves from before merges moved bases have none.
            if original.exists() {
                worktree.original = read_patch(&original, &registries)?;
            }
            worktree.history = self.history(saved.history, &registries)?;
            worktree.merged_at = saved.merged_at;
            worktree.undone_merge = saved.undone_merge;
            worktrees.insert(name, worktree);
        }
        let mut scratches = BTreeMap::new();
        for branch in state.scratches {
            let part = |part: &str| {
                read_patch(
                    &save.join(format!("scratch-{part}-{branch}.simc")),
                    &registries,
                )
            };
            let before = Way {
                shown: part("shown")?,
                layer: part("layer")?,
                base: part("base")?,
            };
            let left = part("left")?;
            scratches.insert(branch, Scratch { before, left });
        }
        let world = World {
            name: self.world.clone(),
            main: Tracked::new(main),
            history: self.history(state.main, &registries)?,
            worktrees,
            removed: Vec::new(),
            scratches,
            time: state.time,
            last_checkpoint: state.last_checkpoint,
            registries,
        };
        Ok((world, state.regions, state.rules))
    }

    fn history(&self, saved: Log, registries: &Registries) -> Result<History, Failure> {
        let read = |entry: Entry| -> Result<Arc<Record>, Failure> {
            let folder = self.root.join("checkpoints").join(&entry.file);
            let patch = |name: &str| read_patch(&folder.join(format!("{name}.simc")), registries);
            let cells = if folder.join("layer-undo.simc").exists() {
                Some(CellStep {
                    layer: Step {
                        undo: patch("layer-undo")?,
                        redo: patch("layer-redo")?,
                    },
                    base: Step {
                        undo: patch("base-undo")?,
                        redo: patch("base-redo")?,
                    },
                })
            } else {
                None
            };
            let edit = Edit {
                shown: Step {
                    undo: patch("undo")?,
                    redo: patch("redo")?,
                },
                cells,
                found: patch("found")?,
            };
            Ok(Arc::new(Record {
                checkpoint: entry.checkpoint,
                edit,
                file: entry.file.into(),
            }))
        };
        Ok(History {
            log: saved
                .log
                .into_iter()
                .map(read)
                .collect::<Result<VecDeque<_>, _>>()?,
            undone: saved
                .undone
                .into_iter()
                .map(read)
                .collect::<Result<_, _>>()?,
        })
    }

    pub fn write(&mut self, copy: &Copy) -> Result<(), Failure> {
        for record in &copy.records {
            let name = record.file.get().expect("the copy named it");
            let folder = self.root.join("checkpoints").join(name);
            fs::create_dir_all(&folder)?;
            for (name, patch) in patches(&record.edit) {
                let height = WorldHeight::new(-64, 384)?;
                let encoded =
                    snapshot_patch(patch, height).encode(&copy.registries, COMPRESSION)?;
                simc::save::write(&folder.join(format!("{name}.simc")), &encoded)?;
            }
        }
        let mut save = self.folder.begin()?;
        for (name, file) in &copy.files {
            save.add(
                &format!("{name}.simc"),
                &file.encode(&copy.registries, COMPRESSION)?,
            )?;
        }
        fs::write(
            save.path().join(STATE_FILE),
            serde_json::to_vec(&copy.state)?,
        )?;
        save.commit()?;
        self.folder.keep(2)?;
        self.remove_checkpoints()
    }

    /// Removes the checkpoints that no save names.
    fn remove_checkpoints(&self) -> Result<(), Failure> {
        let mut named = HashSet::new();
        for save in self.folder.complete() {
            let state: State = serde_json::from_slice(&fs::read(save.join(STATE_FILE))?)?;
            let worktrees = state
                .worktrees
                .into_values()
                .map(|worktree| worktree.history);
            for log in worktrees.chain([state.main]) {
                named.extend(
                    log.log
                        .into_iter()
                        .chain(log.undone)
                        .map(|entry| entry.file),
                );
            }
        }
        for folder in fs::read_dir(self.root.join("checkpoints"))? {
            let folder = folder?;
            let is_ours = folder.file_name().to_string_lossy().starts_with("cp-");
            if is_ours && !named.contains(&*folder.file_name().to_string_lossy()) {
                fs::remove_dir_all(folder.path())?;
            }
        }
        Ok(())
    }
}

/// The names of the worlds in a data folder: `world`, which needs no save, and the others.
pub fn worlds(data: &Path) -> Result<Vec<String>, Failure> {
    let mut names = vec![WORLD.to_owned()];
    let folder = data.join(WORLDS_FOLDER);
    if !folder.exists() {
        return Ok(names);
    }
    for found in fs::read_dir(&folder)? {
        let found = found?;
        let name = found.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') || !found.path().is_dir() {
            continue;
        }
        if name == WORLD {
            return Err(format!(
                "{} can't be loaded beside the first world, which has this name; rename the folder",
                found.path().display()
            )
            .into());
        }
        check_world_name(&name).map_err(|error| {
            format!(
                "{} can't be loaded: {}",
                found.path().display(),
                error.message
            )
        })?;
        names.push(name);
    }
    names.sort();
    Ok(names)
}

/// Loads every world in a data folder, and returns the folders too, which stay open. One that was
/// made right before a crash, and has no save yet, is left out.
pub fn load_all(
    data: &Path,
    registries: &Arc<Registries>,
) -> Result<(Vec<Saved>, Vec<Saves>), Failure> {
    let (mut loaded, mut folders) = (Vec::new(), Vec::new());
    for name in worlds(data)? {
        let folder = Saves::open(data, &name)?;
        if name != WORLD && folder.folder.newest().is_none() {
            eprintln!(
                "{} has no complete save, so there is no world {name}",
                folder.root.display()
            );
            continue;
        }
        loaded.push(folder.load(registries.clone())?);
        folders.push(folder);
    }
    Ok((loaded, folders))
}

/// An error of a save, with what to do about a custom block that is missing.
fn explained(error: &Failure) -> String {
    if let Some(ReadError::Block { path, id, error }) = error.downcast_ref()
        && id.namespace() != "minecraft"
    {
        let (path, missing) = (path.display(), matches!(error, LoadError::UnknownId(_)));
        let what = if missing {
            "the block"
        } else {
            "a state of the block"
        };
        return format!(
            "{path} has {what} {id}, which blocks.json doesn't have; put it back there"
        );
    }
    error.to_string()
}

fn read_patch(path: &Path, registries: &Registries) -> Result<Patch<Block>, Failure> {
    let files = simc::save::open(&[path.to_owned()])?;
    let names = files.names(registries, Unconverted::Error)?;
    Ok(files.patch(&names)?)
}

/// How long changes wait to be saved: what a crash can lose.
const EVERY: Duration = Duration::from_secs(10);

/// Writes saves on a thread of its own, one at a time.
pub struct Writer {
    copies: Option<SyncSender<Vec<Copy>>>,
    thread: Option<JoinHandle<Result<(), String>>>,
    busy: Arc<AtomicBool>,
    last: Instant,
}

impl Writer {
    /// `saves` are the folders that are open. Those of worlds that are made later are opened as they
    /// are saved.
    pub fn new(data: PathBuf, saves: Vec<Saves>, records: Records) -> Writer {
        let saves = saves.into_iter().map(|saves| (saves.world.clone(), saves));
        let mut saves: BTreeMap<String, Saves> = saves.collect();
        let (copies, waiting) = sync_channel::<Vec<Copy>>(1);
        let busy = Arc::new(AtomicBool::new(false));
        let is_busy = busy.clone();
        let thread = std::thread::spawn(move || {
            let mut last = Ok(());
            for copies in waiting {
                last = Ok(());
                for copy in copies {
                    let written = records.during("write save", &copy.world, || {
                        let folder = match saves.entry(copy.world.clone()) {
                            Slot::Occupied(open) => open.into_mut(),
                            Slot::Vacant(new) => new.insert(Saves::open(&data, &copy.world)?),
                        };
                        folder.write(&copy)
                    });
                    if let Err(error) = written {
                        let error = format!("{} couldn't be saved: {error}", copy.world);
                        eprintln!("{error}");
                        last = Err(error);
                    }
                }
                is_busy.store(false, Ordering::Release);
            }
            last
        });
        Writer {
            copies: Some(copies),
            thread: Some(thread),
            busy,
            last: Instant::now(),
        }
    }

    /// Whether the last save is written and long enough ago.
    pub fn is_due(&self) -> bool {
        !self.busy.load(Ordering::Acquire) && self.last.elapsed() >= EVERY
    }

    pub fn save<'a>(&mut self, worlds: impl Iterator<Item = (&'a Site, &'a AllRules)>) {
        self.last = Instant::now();
        self.busy.store(true, Ordering::Release);
        let made = worlds.map(|(site, rules)| copy(&site.world, &site.regions, rules));
        let made = made.collect();
        if let Some(copies) = &self.copies {
            // The thread only ends with this sender, or by a panic, which `finish` reports.
            let _ = copies.send(made);
        }
    }

    /// Makes a last save and waits for it.
    pub fn finish<'a>(
        mut self,
        worlds: impl Iterator<Item = (&'a Site, &'a AllRules)>,
    ) -> Result<(), Failure> {
        self.save(worlds);
        self.copies = None;
        let thread = self.thread.take().expect("it is taken only here");
        Ok(thread
            .join()
            .map_err(|_| "the thread that saves ended early")??)
    }
}
