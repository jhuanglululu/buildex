//! The files of the server.
//!
//! A save is everything of one moment: `main`, each worktree and `state.json`. Checkpoints are kept
//! beside the saves, since they never change. A save names the ones it needs, so it writes only the
//! new ones, and one that no save names any more is removed.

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
use simc::data::{BiomeId, BlockPos, BlockState};
use simc::proto::Registries;
use simc::save::{SaveFolder, Snapshot, snapshot, snapshot_patch};
use simc::world::{
    BlockBounds, ChunkStore, ChunkStoreMut, GridStore, Patch, Section, Tracked, Unconverted,
    WorldHeight,
};
use uuid::Uuid;

use crate::block::Block;
use crate::history::{CellStep, Checkpoint, Edit, History, Record, Step};
use crate::memory::Records;
use crate::protocol::Site;
use crate::regions::{Regions, Rules};
use crate::world::{Scratch, Way, Worktree, World, chunks};

/// zstd's level, which `simc::save` advises for a server that runs.
const COMPRESSION: i32 = 3;
const MAIN_FILE: &str = "main";
const STATE_FILE: &str = "state.json";
/// The layers of a new world, from the lowest up.
const LAYERS: [(i32, BlockState); 4] = [
    (-64, BlockState::BEDROCK),
    (-63, BlockState::DIRT),
    (-62, BlockState::DIRT),
    (-61, BlockState::GRASS_BLOCK),
];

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
    last_checkpoint: u64,
    main: Log,
    worktrees: BTreeMap<String, WorktreeState>,
    regions: Regions,
    rules: AllRules,
    /// The branches with an open scratch.
    #[serde(default)]
    scratches: Vec<String>,
}

/// Everything of one moment, to write on another thread.
pub struct Copy {
    registries: Arc<Registries>,
    files: Vec<(String, Snapshot<Block>)>,
    /// The checkpoints that no save has named before.
    records: Vec<Arc<Record>>,
    state: State,
}

pub struct Saves {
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
    let main = snapshot(&world.main, chunks().positions());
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
        registries: world.registries.clone(),
        files,
        records,
        state: State {
            last_checkpoint: world.last_checkpoint,
            main,
            worktrees,
            regions: regions.clone(),
            rules: rules.clone(),
            scratches: world.scratches.keys().cloned().collect(),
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
    pub fn open(root: &Path) -> Result<Saves, Failure> {
        let folder = SaveFolder::open(root.join("saves"))?;
        fs::create_dir_all(root.join("checkpoints"))?;
        Ok(Saves {
            root: root.to_owned(),
            folder,
        })
    }

    /// The newest save, or a new flat world.
    pub fn load(&self, registries: Arc<Registries>) -> Result<(World, Regions, AllRules), Failure> {
        let height = WorldHeight::new(-64, 384)?;
        let mut main = flat(height);
        let Some(save) = self.folder.newest() else {
            let world = World {
                registries,
                main: Tracked::new(main),
                history: History::default(),
                worktrees: BTreeMap::new(),
                removed: Vec::new(),
                scratches: BTreeMap::new(),
                last_checkpoint: 0,
            };
            return Ok((world, Regions::default(), AllRules::new()));
        };
        self.read(save, &mut main, registries)
            .map_err(|error| format!("{} can't be read: {error}", save.display()).into())
    }

    fn read(
        &self,
        save: &Path,
        main: &mut GridStore<Block>,
        registries: Arc<Registries>,
    ) -> Result<(World, Regions, AllRules), Failure> {
        let height = main.height();
        let path = save.join(format!("{MAIN_FILE}.simc"));
        let files = simc::save::open(&[path])?;
        let names = files.names(&registries, Unconverted::Error)?;
        for position in files.chunk_positions() {
            let place = main.chunk_mut(position);
            let place = place.ok_or_else(|| format!("{position:?} is outside the world"))?;
            let saved = files.chunk(position, &names)?;
            *place = saved
                .ok_or_else(|| format!("{position:?} is missing"))?
                .chunk;
        }
        let state: State = serde_json::from_slice(&fs::read(save.join(STATE_FILE))?)?;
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
        let empty = GridStore::new(height, chunks(), Section::new(Block::AIR, BiomeId::PLAINS));
        let world = World {
            main: Tracked::new(std::mem::replace(main, empty)),
            history: self.history(state.main, &registries)?,
            worktrees,
            removed: Vec::new(),
            scratches,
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

fn read_patch(path: &Path, registries: &Registries) -> Result<Patch<Block>, Failure> {
    let files = simc::save::open(&[path.to_owned()])?;
    let names = files.names(registries, Unconverted::Error)?;
    Ok(files.patch(&names)?)
}

fn flat(height: WorldHeight) -> GridStore<Block> {
    let chunks = chunks();
    let air = Section::new(Block::AIR, BiomeId::PLAINS);
    let mut blocks = GridStore::new(height, chunks, air);
    let (low, high) = (chunks.min(), chunks.max());
    for (y, state) in LAYERS {
        let layer = BlockBounds::new(
            BlockPos::new(low.x * 16, y, low.z * 16),
            BlockPos::new(high.x * 16 + 15, y, high.z * 16 + 15),
        );
        for position in layer.positions() {
            blocks.set(position, state.into());
        }
    }
    blocks
}

/// How long changes wait to be saved: what a crash can lose.
const EVERY: Duration = Duration::from_secs(10);

/// Writes saves on a thread of its own, one at a time.
pub struct Writer {
    copies: Option<SyncSender<Copy>>,
    thread: Option<JoinHandle<Result<(), String>>>,
    busy: Arc<AtomicBool>,
    last: Instant,
}

impl Writer {
    pub fn new(mut saves: Saves, records: Records) -> Writer {
        let (copies, waiting) = sync_channel::<Copy>(1);
        let busy = Arc::new(AtomicBool::new(false));
        let is_busy = busy.clone();
        let thread = std::thread::spawn(move || {
            let mut last = Ok(());
            for copy in waiting {
                let written = records.during("write save", "", || saves.write(&copy));
                last = written.map_err(|error| error.to_string());
                if let Err(error) = &last {
                    eprintln!("The world couldn't be saved: {error}");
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

    pub fn save(&mut self, site: &Site, rules: &AllRules) {
        self.last = Instant::now();
        self.busy.store(true, Ordering::Release);
        let copy = copy(&site.world, &site.regions, rules);
        if let Some(copies) = &self.copies {
            // The thread only ends with this sender, or by a panic, which `finish` reports.
            let _ = copies.send(copy);
        }
    }

    /// Makes a last save and waits for it.
    pub fn finish(mut self, site: &Site, rules: &AllRules) -> Result<(), Failure> {
        self.save(site, rules);
        self.copies = None;
        let thread = self.thread.take().expect("it is taken only here");
        Ok(thread
            .join()
            .map_err(|_| "the thread that saves ended early")??)
    }
}
