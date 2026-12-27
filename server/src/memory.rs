//! How much memory the server uses, and what for: mainly to see what simc needs.
//!
//! [`Counting`] counts what is allocated. [`measure`] says what a piece of work took on its thread,
//! and [`Records`] writes the large ones to a file. How much a part of the world holds is added up
//! from its sections, without what the blocks of a section share.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::fs::File;
use std::io::{self, Write};
use std::path::Path;
use std::sync::atomic::{AtomicIsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant, SystemTime};

use simc::world::{Chunk, Patch, PatchSection, Section, SectionCell};

use crate::block::Block;
use crate::edit::Session;
use crate::history::History;
use crate::saving::patches;
use crate::world::{MAIN, World, time};

/// An operation is written down from this much memory on, or from [`SLOW`] on.
const LARGE: isize = 1 << 20;
const SLOW: Duration = Duration::from_millis(50);
const FILE: &str = "memory.csv";
const OLD_FILE: &str = "memory.old.csv";
const COLUMNS: &str = "time,what,name,milliseconds,kept_bytes,peak_bytes,heap_bytes,process_bytes";

/// The system's allocator, with a count.
pub struct Counting;

static HEAP: AtomicIsize = AtomicIsize::new(0);

thread_local! {
    /// What this thread allocated and didn't free, and the most that ever was. A thread can free what
    /// another one allocated, so both can be below zero.
    static OWN: Cell<(isize, isize)> = const { Cell::new((0, 0)) };
}

fn add(bytes: isize) {
    HEAP.fetch_add(bytes, Ordering::Relaxed);
    // There is no cell any more while a thread ends.
    let _ = OWN.try_with(|own| {
        let (now, peak) = own.get();
        let now = now + bytes;
        own.set((now, peak.max(now)));
    });
}

// SAFETY: every call goes to the system's allocator as it is, and counting allocates nothing.
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        add(layout.size() as isize);
        // SAFETY: the caller's promises are the same.
        unsafe { System.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        add(layout.size() as isize);
        // SAFETY: the caller's promises are the same.
        unsafe { System.alloc_zeroed(layout) }
    }

    unsafe fn dealloc(&self, place: *mut u8, layout: Layout) {
        add(-(layout.size() as isize));
        // SAFETY: the caller's promises are the same.
        unsafe { System.dealloc(place, layout) }
    }

    unsafe fn realloc(&self, place: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        add(size as isize - layout.size() as isize);
        // SAFETY: the caller's promises are the same.
        unsafe { System.realloc(place, layout, size) }
    }
}

/// What the whole server has allocated now. 0 in a program without [`Counting`].
pub fn heap() -> isize {
    HEAP.load(Ordering::Relaxed)
}

/// What a piece of work cost.
#[derive(Clone, Copy, Debug)]
pub struct Cost {
    pub took: Duration,
    /// What it left allocated, or freed.
    pub kept: isize,
    /// The most it had allocated at once.
    pub peak: isize,
}

pub fn measure<T>(work: impl FnOnce() -> T) -> (T, Cost) {
    let (before, peak_before) = OWN.get();
    OWN.set((before, before));
    let start = Instant::now();
    let made = work();
    let took = start.elapsed();
    let (now, peak) = OWN.get();
    OWN.set((now, peak.max(peak_before)));
    let cost = Cost {
        took,
        kept: now - before,
        peak: peak - before,
    };
    (made, cost)
}

/// The file with what large operations cost and how much the parts hold.
#[derive(Clone)]
pub struct Records(Arc<Mutex<File>>);

impl Records {
    /// Starts a new file in the data folder. That of the run before is kept beside it.
    pub fn create(folder: &Path) -> io::Result<Records> {
        std::fs::create_dir_all(folder)?;
        let path = folder.join(FILE);
        if path.exists() {
            std::fs::rename(&path, folder.join(OLD_FILE))?;
        }
        let mut file = File::create(path)?;
        writeln!(file, "{COLUMNS}")?;
        Ok(Records(Arc::new(Mutex::new(file))))
    }

    /// Does a piece of work, and writes down what it cost if that was much.
    pub fn during<T>(&self, what: &str, name: &str, work: impl FnOnce() -> T) -> T {
        let (made, cost) = measure(work);
        if cost.peak >= LARGE || cost.kept.abs() >= LARGE || cost.took >= SLOW {
            let took = cost.took.as_secs_f64() * 1000.0;
            let numbers = format!("{took:.1},{},{}", cost.kept, cost.peak);
            self.write(&[(what, name, numbers)]);
        }
        made
    }

    /// Writes down how much the parts hold.
    pub fn parts(&self, parts: &[Part]) {
        let rows = parts.iter().map(|part| {
            let numbers = format!(",{},", part.bytes);
            (part.what, part.name.as_str(), numbers)
        });
        self.write(&rows.collect::<Vec<_>>());
    }

    fn write(&self, rows: &[(&str, &str, String)]) {
        let process = process().map_or_else(String::new, |bytes| bytes.to_string());
        let (now, heap) = (time(SystemTime::now()), heap());
        let rows = rows.iter().map(|(what, name, numbers)| {
            // A client can send any text as an operation or a name.
            let plain = |text: &str| -> String {
                let known = |c: char| c.is_ascii_alphanumeric() || " _-./".contains(c);
                (text.chars().take(64))
                    .map(|c| if known(c) { c } else { '?' })
                    .collect()
            };
            let (what, name) = (plain(what), plain(name));
            format!("{now},{what},{name},{numbers},{heap},{process}\n")
        });
        let rows: String = rows.collect();
        let mut file = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        if let Err(error) = file.write_all(rows.as_bytes()) {
            eprintln!("{FILE} can't be written: {error}");
        }
    }
}

/// How much a part of the server holds.
pub struct Part {
    /// `blocks`, `history`, `scratch` or `edits`.
    pub what: &'static str,
    /// The branch or the player.
    pub name: String,
    pub bytes: usize,
}

/// How much the branches of a world and the players' edits in it hold.
pub fn parts<'a>(
    world: &World,
    sessions: impl IntoIterator<Item = (&'a str, &'a Session)>,
) -> Vec<Part> {
    let mut parts = Vec::new();
    let mut add = |what, name: &str, bytes| {
        parts.push(Part {
            what,
            name: world.label(name),
            bytes,
        });
    };
    let main = world.main.held();
    let chunks = main.chunk_positions().filter_map(|at| main.chunk(at));
    add("blocks", MAIN, chunks.map(chunk).sum());
    add("history", MAIN, history(&world.history));
    for (name, worktree) in &world.worktrees {
        let layer = worktree.layer.inner();
        let layer = layer.chunk_positions().filter_map(|at| layer.chunk(at));
        let bases = patch(&worktree.base) + patch(&worktree.original);
        add("blocks", name, layer.map(chunk).sum::<usize>() + bases);
        add("history", name, history(&worktree.history));
    }
    for (name, scratch) in &world.scratches {
        let before = &scratch.before;
        let patches = [&before.shown, &before.layer, &before.base, &scratch.left];
        add("scratch", name, patches.map(patch).iter().sum());
    }
    for (name, session) in sessions {
        add("edits", name, session.patches().map(patch).sum());
    }
    parts
}

fn section<T: SectionCell>(section: &Section<T>) -> usize {
    let (blocks, biomes) = (section.blocks(), section.biomes());
    size_of_val(blocks.packed())
        + size_of_val(blocks.palette())
        + size_of_val(biomes.packed())
        + size_of_val(biomes.palette())
        + size_of::<Section<T>>()
}

fn chunk(chunk: &Chunk<Block>) -> usize {
    chunk.sections().iter().map(section).sum()
}

fn patch(patch: &Patch<Block>) -> usize {
    let sections = patch.entries().map(|(_, written)| match written {
        PatchSection::Masked(masked) => section(masked),
        PatchSection::Whole(whole) => section(whole),
    });
    sections.sum()
}

fn history(history: &History) -> usize {
    let records = history.log.iter().chain(&history.undone);
    let patches = records.flat_map(|record| patches(&record.edit));
    patches.map(|(_, written)| patch(written)).sum()
}

/// What the system counts for this process, where it can be asked.
#[cfg(target_os = "macos")]
pub fn process() -> Option<u64> {
    let mut usage = std::mem::MaybeUninit::<libc::rusage_info_v2>::zeroed();
    // SAFETY: the flavor is the one of the struct, which is zeroed plain numbers.
    let usage = unsafe {
        let pid = std::process::id() as i32;
        let place = usage.as_mut_ptr().cast();
        if libc::proc_pid_rusage(pid, libc::RUSAGE_INFO_V2, place) != 0 {
            return None;
        }
        usage.assume_init()
    };
    Some(usage.ri_phys_footprint)
}

/// What the system counts for this process, where it can be asked.
#[cfg(not(target_os = "macos"))]
pub fn process() -> Option<u64> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    let line = status.lines().find(|line| line.starts_with("VmRSS:"))?;
    let kilobytes: u64 = line.split_whitespace().nth(1)?.parse().ok()?;
    Some(kilobytes * 1024)
}

/// `640 KB`, `12.5 MB`.
pub fn size(bytes: u64) -> String {
    let megabytes = bytes as f64 / f64::from(1 << 20);
    if megabytes < 1.0 {
        format!("{} KB", bytes / 1024)
    } else if megabytes < 100.0 {
        format!("{megabytes:.1} MB")
    } else {
        format!("{megabytes:.0} MB")
    }
}
