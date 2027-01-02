//! The operations of the Buildex protocol. A request is read off the game loop, answered in it, and
//! what is slow about the answer is left to a worker again.

use std::collections::{BTreeMap, HashSet};
use std::fmt;
use std::sync::Arc;
use std::time::SystemTime;

use serde::Deserialize;
use serde::de::{Deserializer, Error as _, SeqAccess, Visitor};
use serde_json::value::RawValue;
use serde_json::{Map, Value, json};
use simc::data::{BlockPos, SectionPos, version};
use simc::proto::Registries;
use simc::world::{BlockBounds, Cell, Layer, Patch, Section};
use uuid::Uuid;

use crate::block::{Block, state_name};
use crate::data::{Data, invalid};
use crate::error::{Error, Result, count, existing};
use crate::facts::{CATALOG, light};
use crate::flat::Kind;
use crate::publish::publish;
use crate::regions::{
    Annotation, Annotations, Draft, Regions, Source, Target, check_name, check_tag,
};
use crate::review::Scan;
use crate::section::{encode, hash};
use crate::world::{Commit, Conflict, MAIN, Restored, World, bounds, position, time};

const PROTOCOL: i64 = 2;
/// Largest request. A commit of the most cells and reads is about 100 MiB.
pub const MAX_REQUEST: usize = 256 * 1024 * 1024;
const MAX_CELLS: usize = 2_000_000;
const MAX_SECTIONS: usize = 4096;
const MAX_WIDTH: i64 = 400;
const MAX_HEIGHT: i64 = 384;
const MAX_TARGETS: usize = 1024;
const MAX_HAVE: usize = 20_000;
/// The farthest x or z a position can have.
const FARTHEST: i32 = 29_999_984;
/// How many cells an answer lists of an undo or of the conflicts of a merge.
const LISTED: usize = 50;
/// Shown block-entity fields, which a commit passes over. The others are the ones it takes.
const SHOWN: [&str; 4] = ["clientSnbt", "powered", "animation", "shelfItems"];

pub type Params = Map<String, Value>;

/// A world and what is in it beside the players.
pub struct Site {
    pub world: World,
    pub regions: Regions,
    pub annotations: Annotations,
}

/// The players, as the protocol sees them.
pub trait Players {
    /// The records of the players a capture would show, by name.
    fn seen(&self, site: &Site) -> Vec<Value>;

    /// The entity records of those of them who stand in `bounds`.
    fn captured(&self, site: &Site, bounds: BlockBounds) -> Vec<Value>;

    /// Adds the rules to everybody's list and returns the names, sorted.
    fn rule(&mut self, show: bool, targets: &[Target]) -> Vec<String>;

    /// Tells one player or all of them, and returns whom, and whether the teleport is blocked:
    /// then with the nearest height of the eyes there where a player can stand, if there is one.
    fn tell(
        &mut self,
        site: &Site,
        text: &str,
        to: Option<&str>,
        teleport: Option<Teleport>,
    ) -> Result<(Vec<String>, Option<Blocked>)>;
}

/// A teleport that has no room, and the eye height where a player could stand instead.
#[derive(Clone, Copy, Debug)]
pub struct Blocked {
    pub standing: Option<f64>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Teleport {
    pub eye: [f64; 3],
    pub yaw: Option<f32>,
    pub pitch: Option<f32>,
}

/// A result, and the binary frames after it.
pub struct Answer {
    pub result: Value,
    pub frames: Vec<Vec<u8>>,
}

pub enum Reply {
    Now(Value),
    /// The rest of the work needs no world.
    Later(Box<dyn FnOnce() -> Result<Answer> + Send>),
}

pub enum Request {
    Commit(Box<Commit>),
    Other { op: String, params: Params },
}

impl Request {
    /// Whether it leaves everything that is saved as it was.
    pub fn only_reads(&self) -> bool {
        let Request::Other { op, .. } = self else {
            return false;
        };
        matches!(
            op.as_str(),
            "hello"
                | "world_list"
                | "catalog"
                | "get_sections"
                | "capture"
                | "publish"
                | "log"
                | "diff"
                | "worktree_list"
                | "worktree_diff"
                | "feedback_list"
                | "worktree_conflicts"
                | "players"
                | "region_list"
                | "annotation_put"
                | "annotation_list"
                | "annotation_remove"
                | "tell"
        )
    }
}

#[derive(Deserialize)]
struct Envelope<'a> {
    #[serde(default)]
    id: Value,
    #[serde(default)]
    op: Value,
    #[serde(borrow, default)]
    params: Option<&'a RawValue>,
}

/// Reads a request: its id, which the reply repeats, and what it asks for.
pub fn read(text: &str) -> (Value, Result<Request>) {
    let envelope: Envelope = match serde_json::from_str(text) {
        Ok(envelope) => envelope,
        Err(error) => {
            let message = format!("The request is not strict JSON ({error}); nothing was changed.");
            return (Value::Null, Err(Error::new("invalid_json", message)));
        }
    };
    if !envelope.id.is_string() && !envelope.id.is_number() {
        let message = "A request needs an \"id\" that is a number or a string.";
        return (Value::Null, Err(Error::new("invalid_request", message)));
    }
    let op = envelope.op.as_str().unwrap_or_default().to_owned();
    let params = envelope.params.map_or("{}", RawValue::get);
    let request = if op == "commit" {
        read_commit(params).map(|commit| Request::Commit(Box::new(commit)))
    } else {
        parse(params).map(|params| Request::Other { op, params })
    };
    (envelope.id, request)
}

fn parse<'a, T: Deserialize<'a>>(params: &'a str) -> Result<T> {
    serde_json::from_str(params).map_err(|error| {
        let message = error.to_string();
        // Without the line and column in the params, which nobody counts.
        let message = message
            .rsplit_once(" at line ")
            .map_or(&*message, |(message, _)| message);
        match message.split_once('|') {
            Some(("limit", message)) => Error::new("limit_exceeded", message),
            Some(("shape", message)) => Error::params(message),
            _ => Error::params(format!("The params are wrong: {message}.")),
        }
    })
}

#[derive(Deserialize)]
struct CommitParams {
    branch: String,
    request_id: String,
    kind: String,
    label: String,
    origin: [i32; 3],
    states: Vec<String>,
    #[serde(deserialize_with = "read_cells")]
    cells: Vec<[i32; 4]>,
    #[serde(default)]
    data: Option<Map<String, Value>>,
    #[serde(deserialize_with = "read_cells")]
    reads: Vec<[i32; 4]>,
}

fn read_cells<'de, D: Deserializer<'de>>(
    source: D,
) -> std::result::Result<Vec<[i32; 4]>, D::Error> {
    struct Cells;
    impl<'de> Visitor<'de> for Cells {
        type Value = Vec<[i32; 4]>;

        fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            f.write_str("a list of [x, y, z, state_index]")
        }

        fn visit_seq<A: SeqAccess<'de>>(
            self,
            mut list: A,
        ) -> std::result::Result<Self::Value, A::Error> {
            let mut cells = Vec::new();
            while let Some(cell) = list.next_element().map_err(|_| {
                let index = cells.len();
                A::Error::custom(format!(
                    "shape|Entry {index} of the cells or reads must be [x, y, z, state_index] in \
                     whole numbers."
                ))
            })? {
                if cells.len() >= MAX_CELLS {
                    return Err(A::Error::custom(
                        "limit|A commit takes at most 2,000,000 cells and 2,000,000 reads; split \
                         the commit.",
                    ));
                }
                cells.push(cell);
            }
            Ok(cells)
        }
    }
    source.deserialize_seq(Cells)
}

fn read_commit(params: &str) -> Result<Commit> {
    let params: CommitParams = parse(params)?;
    if !is_uuid(&params.request_id) {
        return Err(Error::params(format!(
            "params.request_id must be a UUID; found \"{}\".",
            params.request_id
        )));
    }
    if params.kind != "run" && params.kind != "schematic" {
        return Err(Error::params(format!(
            "params.kind must be \"run\" or \"schematic\"; found \"{}\".",
            params.kind
        )));
    }
    if params.label.trim().is_empty() || params.label.chars().count() > 512 {
        return Err(Error::params(
            "params.label must be 1 to 512 characters, the script or schematic file name.",
        ));
    }
    let states: Vec<Block> = (params.states.iter().enumerate())
        .map(|(i, name)| {
            Block::parse(name).ok_or_else(|| {
                let used = params
                    .cells
                    .iter()
                    .chain(&params.reads)
                    .find(|cell| cell[3] == i as i32);
                let place = used.map_or_else(
                    || format!("in states[{i}]"),
                    |&[x, y, z, _]| format!("at {}", position(BlockPos::new(x, y, z))),
                );
                Error::new(
                    "invalid_state",
                    format!("Unknown block state {place}: {name}; use a state from the catalog."),
                )
            })
        })
        .collect::<Result<_>>()?;
    let state = |list: &str, i: usize, index: i32| {
        let state = usize::try_from(index)
            .ok()
            .and_then(|index| states.get(index));
        state.ok_or_else(|| {
            Error::params(format!(
                "params.{list}[{i}] uses state index {index}, but states has {} entries.",
                states.len()
            ))
        })
    };

    let mut data = BTreeMap::new();
    for (key, value) in params.data.iter().flatten() {
        let index = key
            .parse::<usize>()
            .ok()
            .filter(|index| index.to_string() == *key);
        let index = index.ok_or_else(|| {
            Error::params(format!(
                "params.data keys must be indices into cells; found \"{key}\"."
            ))
        })?;
        let Some(&[x, y, z, of]) = params.cells.get(index) else {
            return Err(Error::params(format!(
                "params.data names cell {index}, but cells has {} entries.",
                params.cells.len()
            )));
        };
        let Value::Object(fields) = value else {
            return Err(Error::params(format!(
                "params.data[\"{index}\"] must be an object."
            )));
        };
        let written: Map<String, Value> = (fields.iter())
            .filter(|(key, _)| !SHOWN.contains(&key.as_str()))
            .map(|(key, value)| (key.clone(), value.clone()))
            .collect();
        if written.is_empty() && !fields.is_empty() {
            continue;
        }
        let at = position(BlockPos::new(x, y, z));
        let Some(kind) = state("cells", index, of)?.data_kind() else {
            return Err(invalid(
                &at,
                "Field data is only valid on banners, heads, shelves, chiseled bookshelves and signs.",
            ));
        };
        let read = Data::from_json(kind, &written).map_err(|problem| invalid(&at, &problem))?;
        data.insert(index, read);
    }

    let mut patch = Patch::new();
    for (i, &[x, y, z, index]) in params.cells.iter().enumerate() {
        let pos = inside(x, y, z)?;
        // A position that is there twice keeps the last block.
        let state = state("cells", i, index)?;
        let block = Block {
            data: data.remove(&i).flatten().map(Arc::new),
            ..state.clone()
        };
        patch.set(pos, block);
    }
    let reads = (params.reads.iter().enumerate())
        .map(|(i, &[x, y, z, index])| {
            let state = state("reads", i, index)?;
            Ok((inside(x, y, z)?, state.state, state.custom))
        })
        .collect::<Result<_>>()?;
    Ok(Commit {
        branch: params.branch,
        request_id: params.request_id,
        kind: params.kind,
        label: params.label,
        origin: params.origin,
        patch,
        reads,
    })
}

fn is_uuid(text: &str) -> bool {
    text.len() == 36
        && text.bytes().enumerate().all(|(i, byte)| match i {
            8 | 13 | 18 | 23 => byte == b'-',
            _ => byte.is_ascii_hexdigit(),
        })
}

/// The lowest and the highest block there can be.
const HEIGHT: (i32, i32) = (-64, 319);

fn inside(x: i32, y: i32, z: i32) -> Result<BlockPos> {
    let pos = BlockPos::new(x, y, z);
    if y < HEIGHT.0 || y > HEIGHT.1 {
        return Err(Error::new(
            "outside_world",
            format!(
                "The cell at {} is outside the world height ({} to {}).",
                position(pos),
                HEIGHT.0,
                HEIGHT.1
            ),
        ));
    }
    Ok(pos)
}

fn given<'a>(params: &'a Params, name: &str) -> Option<&'a Value> {
    params.get(name).filter(|value| !value.is_null())
}

fn needed<'a>(params: &'a Params, name: &str) -> Result<&'a Value> {
    given(params, name).ok_or_else(|| Error::params(format!("Missing params.{name}.")))
}

fn string<'a>(params: &'a Params, name: &str) -> Result<&'a str> {
    let value = needed(params, name)?;
    value
        .as_str()
        .ok_or_else(|| Error::params(format!("params.{name} must be a string.")))
}

fn optional_string<'a>(params: &'a Params, name: &str) -> Result<Option<&'a str>> {
    given(params, name)
        .map(|_| string(params, name))
        .transpose()
}

fn integer(params: &Params, name: &str) -> Result<i64> {
    let value = needed(params, name)?;
    whole(value).ok_or_else(|| Error::params(format!("params.{name} must be a whole number.")))
}

fn whole(value: &Value) -> Option<i64> {
    let float = || {
        value
            .as_f64()
            .filter(|value| value.fract() == 0.0)
            .map(|value| value as i64)
    };
    value
        .as_i64()
        .or_else(float)
        .filter(|value| i32::try_from(*value).is_ok())
}

fn list<'a>(params: &'a Params, name: &str) -> Result<&'a Vec<Value>> {
    let value = needed(params, name)?;
    value
        .as_array()
        .ok_or_else(|| Error::params(format!("params.{name} must be a list.")))
}

fn flag(params: &Params, name: &str) -> Result<bool> {
    given(params, name).map_or(Ok(false), |value| {
        value
            .as_bool()
            .ok_or_else(|| Error::params(format!("params.{name} must be true or false.")))
    })
}

/// `[x, y, z]` in any numbers.
pub fn numbers(value: Option<&Value>) -> Option<[f64; 3]> {
    let numbers: Option<Vec<f64>> = value?.as_array()?.iter().map(Value::as_f64).collect();
    numbers?.try_into().ok()
}

fn corners(params: &Params, name: &str) -> Result<[i32; 6]> {
    let numbers: Option<Vec<i32>> = (list(params, name)?.iter())
        .map(|value| whole(value).map(|value| value as i32))
        .collect();
    let numbers = numbers.and_then(|numbers| <[i32; 6]>::try_from(numbers).ok());
    let Some([x1, y1, z1, x2, y2, z2]) = numbers else {
        return Err(Error::params(format!(
            "params.{name} must be [x1, y1, z1, x2, y2, z2] in whole numbers."
        )));
    };
    Ok([
        x1.min(x2),
        y1.min(y2),
        z1.min(z2),
        x1.max(x2),
        y1.max(y2),
        z1.max(z2),
    ])
}

fn block_bounds([x1, y1, z1, x2, y2, z2]: [i32; 6]) -> BlockBounds {
    BlockBounds::new(BlockPos::new(x1, y1, z1), BlockPos::new(x2, y2, z2))
}

struct Page {
    skip: usize,
    limit: usize,
}

impl Page {
    fn of(params: &Params) -> Result<Page> {
        let number =
            |name, default| given(params, name).map_or(Ok(default), |_| integer(params, name));
        let (page, limit) = (number("page", 1)?, number("limit", 50)?);
        if page < 1 {
            return Err(Error::params(format!(
                "params.page starts at 1; found {page}."
            )));
        }
        if !(1..=500).contains(&limit) {
            return Err(Error::params(format!(
                "params.limit must be 1 to 500; found {limit}."
            )));
        }
        Ok(Page {
            skip: (page as usize - 1).saturating_mul(limit as usize),
            limit: limit as usize,
        })
    }

    /// The items of the page as JSON.
    fn json<T>(&self, items: impl IntoIterator<Item = T>, each: impl Fn(T) -> Value) -> Value {
        items
            .into_iter()
            .skip(self.skip)
            .take(self.limit)
            .map(each)
            .collect()
    }
}

fn strings(params: &Params, name: &str) -> Option<Vec<String>> {
    let values = given(params, name)?.as_array()?;
    values
        .iter()
        .map(|value| value.as_str().map(str::to_owned))
        .collect()
}

fn invalid_region(message: impl Into<String>) -> Error {
    Error::new("invalid_region", message)
}

/// A list of tags, empty when it isn't given.
fn tags(params: &Params, name: &str) -> Result<Vec<String>> {
    if given(params, name).is_none() {
        return Ok(Vec::new());
    }
    let tags = strings(params, name)
        .ok_or_else(|| invalid_region(format!("params.{name} must be a list of tags.")))?;
    tags.iter().try_for_each(|tag| check_tag(tag))?;
    Ok(tags)
}

/// Exactly one of `names`, `tags` and `all: true`.
fn targets(params: &Params) -> Result<Vec<Target>> {
    let given: Vec<&str> = ["names", "tags", "all"]
        .into_iter()
        .filter(|name| given(params, name).is_some())
        .collect();
    let [one] = given[..] else {
        return Err(Error::params(
            "Give exactly one of params.names, params.tags and params.all.",
        ));
    };
    if one == "all" {
        if params["all"] != Value::Bool(true) {
            return Err(Error::params("params.all must be true when it is given."));
        }
        return Ok(vec![Target::All]);
    }
    let values = if one == "tags" {
        tags(params, one)?
    } else {
        strings(params, one).unwrap_or_default()
    };
    if values.is_empty() {
        return Err(Error::params(format!(
            "params.{one} must be a list of at least one string."
        )));
    }
    if values.len() > MAX_TARGETS {
        return Err(Error::new(
            "limit_exceeded",
            format!(
                "params.{one} has {} entries; give at most {MAX_TARGETS}.",
                values.len()
            ),
        ));
    }
    Ok(values
        .into_iter()
        .map(if one == "tags" {
            Target::Tag
        } else {
            Target::Name
        })
        .collect())
}

fn draft(params: &Params) -> Result<Draft> {
    let name = string(params, "name")?;
    check_name(name)?;
    let bounds = corners(params, "box")?;
    check_box("params.box", bounds)?;
    let text = |key: &str| {
        let value = given(params, key);
        value.map(|value| {
            let text = value.as_str().map(str::to_owned);
            text.ok_or_else(|| invalid_region(format!("params.{key} must be a string.")))
        })
    };
    Ok(Draft {
        name: name.to_owned(),
        bounds,
        tags: given(params, "tags")
            .map(|_| tags(params, "tags"))
            .transpose()?,
        color: text("color").transpose()?,
        description: text("description").transpose()?,
    })
}

/// Checks that a box is inside the world's height and border.
pub fn check_box(what: &str, bounds: [i32; 6]) -> Result<()> {
    if bounds[1] < HEIGHT.0 || bounds[4] > HEIGHT.1 {
        return Err(Error::new(
            "outside_world",
            format!(
                "{what} is outside the world height ({} to {}).",
                HEIGHT.0, HEIGHT.1
            ),
        ));
    }
    check_border(what, bounds)
}

fn check_border(what: &str, [x1, _, z1, x2, _, z2]: [i32; 6]) -> Result<()> {
    if [x1, z1, x2, z2]
        .iter()
        .any(|at| at.unsigned_abs() > FARTHEST as u32)
    {
        return Err(Error::new(
            "outside_world",
            format!("{what} is outside the world border (x and z within {FARTHEST})."),
        ));
    }
    Ok(())
}

/// Answers a request in the game loop.
pub fn answer(site: &mut Site, players: &mut dyn Players, request: Request) -> Result<Reply> {
    let (op, params) = match request {
        Request::Commit(commit) => {
            let checkpoint = site.world.commit(*commit)?;
            return Ok(Reply::Now(json!({ "checkpoint": checkpoint })));
        }
        Request::Other { op, params } => (op, params),
    };
    let params = &params;
    let world = &mut site.world;
    let result = match op.as_str() {
        "catalog" => {
            if optional_string(params, "have")? == Some(&CATALOG.hash) {
                json!({"hash": CATALOG.hash, "unchanged": true})
            } else {
                json!({
                    "hash": CATALOG.hash,
                    "blocks": CATALOG.blocks,
                    "banner_patterns": *crate::data::BANNER_PATTERNS,
                })
            }
        }
        "get_sections" => return sections(world, params),
        "capture" => return capture(site, players, params),
        "publish" => return publish(site, string(params, "branch")?),
        "log" => {
            let page = Page::of(params)?;
            let history = world.history(string(params, "branch")?)?;
            json!({
                "items": page.json(history.log.iter().rev(), |record| json!(record.checkpoint)),
                "total": history.log.len(),
                "redoable": history.undone.len(),
            })
        }
        "diff" => diff(world, params)?,
        "undo" => {
            let branch = string(params, "branch")?;
            let count = undo_count(world, branch, params)?;
            let restored = world.undo(branch, count, flag(params, "keep")?)?;
            restored_json("undone", &restored)
        }
        "redo" => {
            let branch = string(params, "branch")?;
            let count = redo_count(world, branch, params)?;
            let restored = world.redo(branch, count, flag(params, "keep")?)?;
            restored_json("redone", &restored)
        }
        "feedback_list" => {
            let page = Page::of(params)?;
            let open = &world.feedback.open;
            json!({"items":page.json(open.values(), |entry|json!(entry)),"total":open.len(),"world":world.name})
        }
        "feedback_resolve" => {
            let id = u64::try_from(integer(params, "id")?)
                .map_err(|_| Error::params("Give a positive feedback ID"))?;
            json!({"resolved":world.feedback.resolve(id)?})
        }
        "worktree_diff" => worktree_diff(world, params)?,
        "worktree_create" => {
            let name = string(params, "name")?;
            world.create_worktree(name)?;
            json!({ "worktree": worktree(world, name)? })
        }
        "worktree_list" => {
            let names: Vec<&String> = world.worktrees.keys().collect();
            let items = names.into_iter().map(|name| worktree(world, name));
            json!({ "items": items.collect::<Result<Vec<Value>>>()? })
        }
        "worktree_remove" => {
            let name = worktree_name(params)?;
            world.remove_worktree(name, flag(params, "force")?)?;
            site.regions.branch_removed(name);
            json!({})
        }
        "worktree_conflicts" => {
            let page = Page::of(params)?;
            let (a, b) = (string(params, "a")?, string(params, "b")?);
            if a == b {
                return Err(Error::params(format!(
                    "params.a and params.b must name different branches; both are \"{a}\"."
                )));
            }
            let conflicts = world.conflicts(a, b)?;
            json!({
                "items": page.json(&conflicts, conflict_json),
                "total": conflicts.len(),
                "box": bounds(conflicts.iter().map(|conflict| conflict.pos)),
            })
        }
        "worktree_yield" => {
            let (name, to) = (worktree_name(params)?, string(params, "to")?);
            if name == to {
                return Err(Error::params(
                    "params.to must be another branch than params.name.",
                ));
            }
            let within = given(params, "box")
                .map(|_| corners(params, "box"))
                .transpose()?;
            let id = new_id();
            let (dropped, checkpoint) = world.yield_to(name, to, within.map(block_bounds), id)?;
            let mut result = json!({ "dropped": dropped });
            if let Some(checkpoint) = checkpoint {
                result["checkpoint"] = json!(checkpoint);
            }
            result
        }
        "worktree_sync" => json!({ "updated": world.sync(worktree_name(params)?)? }),
        "worktree_merge" => {
            let name = worktree_name(params)?;
            let id = string(params, "request_id")?.to_owned();
            match world.merge(name, id)? {
                Ok(checkpoint) => json!({ "checkpoint": checkpoint }),
                Err(conflicts) => return Err(merge_conflicts(name, &conflicts)),
            }
        }
        "players" => {
            let page = Page::of(params)?;
            let seen = players.seen(site);
            json!({"items": page.json(&seen, Value::clone), "total": seen.len()})
        }
        "region_put" => {
            let draft = draft(params)?;
            let ttl = given(params, "ttl_seconds").map(|ttl| whole(ttl).unwrap_or(0));
            json!({ "region": site.regions.put(draft, ttl, Source::Agent)?.json() })
        }
        "region_tag" => {
            let (add, remove) = (tags(params, "add")?, tags(params, "remove")?);
            let region = site
                .regions
                .tag(world, string(params, "name")?, &add, &remove)?;
            json!({ "region": region.json() })
        }
        "region_list" => {
            let page = Page::of(params)?;
            let wanted: Vec<Target> = tags(params, "tags")?.into_iter().map(Target::Tag).collect();
            let regions = if wanted.is_empty() {
                site.regions.list(world)
            } else {
                site.regions.find(world, &wanted)?
            };
            json!({"items": page.json(&regions, |region| region.json()), "total": regions.len()})
        }
        "region_remove" => json!({ "removed": site.regions.remove(world, &targets(params)?)? }),
        "region_show" | "region_hide" => {
            let targets = targets(params)?;
            // A region that isn't there is an error before anybody gets a rule.
            site.regions.find(world, &targets)?;
            json!({ "players": players.rule(op == "region_show", &targets) })
        }
        "region_save_script" => save_script(site, params)?,
        "annotation_put" => {
            let annotation = Annotation::parse(params, world)?;
            let record = annotation.json();
            site.annotations.put(annotation)?;
            json!({ "annotation": record })
        }
        "annotation_list" => {
            let page = Page::of(params)?;
            let all = site.annotations.list();
            let total = all.len();
            json!({"items": page.json(all, Annotation::json), "total": total})
        }
        "annotation_remove" => {
            site.annotations.remove(world, string(params, "id")?)?;
            json!({})
        }
        "tell" => tell(site, players, params)?,
        _ => {
            return Err(Error::new(
                "unknown_op",
                format!("Unknown op \"{op}\"; update the older side."),
            ));
        }
    };
    Ok(Reply::Now(result))
}

/// Answers a request about which worlds there are, or gives `None` for one that is about what is in a
/// world. `create` makes a world.
pub fn answer_about_worlds(
    request: &Request,
    worlds: &[(String, Kind)],
    create: impl FnOnce(&str, Kind) -> Result<()>,
) -> Option<Result<Value>> {
    let Request::Other { op, params } = request else {
        return None;
    };
    let json = |name: &str, kind: Kind| json!({"name": name, "kind": kind.name()});
    Some(match op.as_str() {
        "hello" => hello(params, worlds),
        "world_list" => {
            let items: Value = worlds
                .iter()
                .map(|(name, kind)| json(name, *kind))
                .collect();
            Ok(json!({ "items": items }))
        }
        "world_create" => new_world(params).and_then(|(name, kind)| {
            create(name, kind)?;
            Ok(json!({ "world": json(name, kind) }))
        }),
        _ => return None,
    })
}

fn new_world(params: &Params) -> Result<(&str, Kind)> {
    let (name, kind) = (string(params, "name")?, string(params, "kind")?);
    let kind = Kind::from_name(kind).ok_or_else(|| {
        Error::params(format!(
            "params.kind must be \"flat\" or \"void\"; found \"{kind}\"."
        ))
    })?;
    Ok((name, kind))
}

/// The error for a world that there isn't.
pub fn no_world(name: &str, worlds: &[(String, Kind)]) -> Error {
    let existing = existing("worlds", worlds.iter().map(|(name, _)| name.as_str()));
    Error::new(
        "world_not_found",
        format!("World \"{name}\" not found; {existing}."),
    )
}

/// The error for a request about what is in a world, from a client that chose none.
pub fn no_world_chosen() -> Error {
    Error::params("Choose a world first: send hello with params.world, one of world_list.")
}

/// Checks a client's first request, which says what world the later ones are about. Without one they
/// can only be about which worlds there are.
fn hello(params: &Params, worlds: &[(String, Kind)]) -> Result<Value> {
    let protocol = integer(params, "protocol")?;
    if protocol != PROTOCOL {
        return Err(Error::new(
            "protocol_mismatch",
            format!(
                "The client speaks protocol {protocol} and this server speaks protocol {PROTOCOL}; \
                 update the older side."
            ),
        ));
    }
    let world = optional_string(params, "world")?;
    if let Some(world) = world
        && !worlds.iter().any(|(name, _)| name == world)
    {
        return Err(no_world(world, worlds));
    }
    let names: Vec<&String> = worlds.iter().map(|(name, _)| name).collect();
    let mut result = json!({
        "plugin_version": concat!(env!("CARGO_PKG_VERSION"), "-simc"),
        "minecraft_version": version::NAME,
        "worlds": names,
        "limits": {
            "sections_per_request": MAX_SECTIONS,
            "cells_per_commit": MAX_CELLS,
            "reads_per_commit": MAX_CELLS,
            "request_bytes": MAX_REQUEST,
        },
    });
    if let Some(world) = world {
        result["world"] = json!({"name": world, "min_y": HEIGHT.0, "max_y": HEIGHT.1});
    }
    Ok(result)
}

fn worktree_diff(world: &World, params: &Params) -> Result<Value> {
    let name = worktree_name(params)?;
    let page = Page::of(params)?;
    let summary = flag(params, "summary")?;
    let cursor = params.contains_key("cursor");
    let scan = if cursor {
        if page.skip != 0 || summary {
            return Err(Error::params(
                "A cursor only works with individual changes on page 1.",
            ));
        }
        let after = given(params, "cursor")
            .map(|v| {
                let [x, y, z] = serde_json::from_value::<[i32; 3]>(v.clone())
                    .map_err(|_| Error::params("Expected [x,y,z] for cursor."))?;
                Ok(BlockPos::new(x, y, z))
            })
            .transpose()?;
        Scan::After(after, page.limit)
    } else {
        Scan::All
    };
    let mut counts = BTreeMap::new();
    let mut items = Vec::new();
    let mut total = 0;
    let bounds = world.differences(name, scan, |pos, before, after| {
        if summary {
            *counts
                .entry((before.name(), after.name()))
                .or_insert(0usize) += 1;
        } else if total >= page.skip && items.len() < page.limit {
            let mut item = json!({"at":at(pos),"before":before.name(),"after":after.name()});
            for (field, block) in [("before_data", before), ("after_data", after)] {
                if let Some(kind) = block.data_kind() {
                    item[field] = Value::Object(Data::json(kind, block.data.as_deref()));
                }
            }
            items.push(item);
        }
        total += 1;
    })?;
    if cursor {
        let next = if items.len() == page.limit {
            items.last().map(|item| &item["at"])
        } else {
            None
        };
        return Ok(json!({"items":items,"next":next}));
    }
    let summary: Vec<_> = counts
        .into_iter()
        .map(|((before, after), count)| json!({"before":before,"after":after,"count":count}))
        .collect();
    Ok(json!({
        "branch": name, "source": world.source(name)?, "total": total, "box": bounds,
        "items": items, "summary": summary
    }))
}

fn worktree_name(params: &Params) -> Result<&str> {
    let name = string(params, "name")?;
    if name == MAIN {
        return Err(Error::params(
            "params.name must be a worktree; \"main\" is the world itself.",
        ));
    }
    Ok(name)
}

fn worktree(world: &World, name: &str) -> Result<Value> {
    let worktree = world.worktree(name)?;
    Ok(json!({
        "name": name,
        "checkpoints": worktree.history.log.len(),
        "cells": worktree.size(),
        "box": worktree.bounds(),
        "merged_at": worktree.merged_at,
        "scratch_of": worktree.scratch_of,
    }))
}

fn conflict_json(conflict: &Conflict) -> Value {
    let mut item = json!({
        "at": at(conflict.pos),
        "a": conflict.a.name(),
        "b": conflict.b.name(),
    });
    if let Some(base) = &conflict.base {
        item["base"] = json!(base.name());
    }
    item
}

fn merge_conflicts(name: &str, conflicts: &[Conflict]) -> Error {
    let mut error = Error::new(
        "conflicts",
        format!(
            "Worktree \"{name}\" has {} with main; resolve them by yielding to main, syncing or \
             running a script, then merge again.",
            count(conflicts.len(), "conflict", "conflicts")
        ),
    );
    let listed: Value = conflicts.iter().take(LISTED).map(conflict_json).collect();
    error.details.insert("total".into(), json!(conflicts.len()));
    let around = bounds(conflicts.iter().map(|conflict| conflict.pos));
    error.details.insert("box".into(), json!(around));
    error.details.insert("items".into(), listed);
    error
}

fn at(pos: BlockPos) -> [i32; 3] {
    [pos.x, pos.y, pos.z]
}

fn diff(world: &World, params: &Params) -> Result<Value> {
    let page = Page::of(params)?;
    let branch = string(params, "branch")?;
    let history = world.history(branch)?;
    let missing = |message: String| Error::new("checkpoint_not_found", message);
    let record = match optional_string(params, "checkpoint")? {
        None => (history.newest())
            .ok_or_else(|| missing(format!("The branch {branch} has no checkpoints.")))?,
        Some(id) => {
            let found = history.log.iter().find(|record| record.checkpoint.id == id);
            found.ok_or_else(|| {
                missing(format!(
                    "Checkpoint {id} is not in the log of {branch}; it is undone, was dropped as too \
                     old, or was never on this branch."
                ))
            })?
        }
    };
    let shown = &record.edit.shown;
    let mut changes: Vec<(BlockPos, &Block)> = shown.undo.blocks().collect();
    changes.sort_unstable_by_key(|(pos, _)| (pos.y, pos.z, pos.x));
    let total = changes.len();
    let items = page.json(changes, |(pos, before)| {
        let after = shown.redo.get(pos).expect("what is undone was written");
        json!({
            "at": at(pos),
            "before": before.name(),
            "after": after.name(),
        })
    });
    Ok(json!({"checkpoint": record.checkpoint, "items": items, "total": total}))
}

fn positive_count(params: &Params) -> Result<usize> {
    let count = integer(params, "count")?;
    if count < 1 {
        return Err(Error::params(format!(
            "params.count must be 1 or more; found {count}."
        )));
    }
    Ok(count as usize)
}

fn undo_count(world: &World, branch: &str, params: &Params) -> Result<usize> {
    let log = &world.history(branch)?.log;
    let wanted = positive_count(params)?;
    if wanted > log.len() {
        return Err(Error::new(
            "not_enough_checkpoints",
            format!(
                "The branch {branch} has {}; undo at most that many.",
                count(log.len(), "checkpoint", "checkpoints")
            ),
        ));
    }
    if given(params, "expected").is_some() {
        let expected = strings(params, "expected")
            .ok_or_else(|| Error::params("params.expected must be a list of checkpoint ids."))?;
        let newest = log
            .iter()
            .rev()
            .take(wanted)
            .map(|record| record.checkpoint.id.clone());
        let newest: Vec<String> = newest.collect();
        if expected != newest {
            let expected = if expected.is_empty() {
                "none".to_owned()
            } else {
                expected.join(", ")
            };
            return Err(Error::new(
                "history_changed",
                format!(
                    "The newest checkpoints of {branch} are {}, not {expected}; check the log and \
                     undo again.",
                    newest.join(", ")
                ),
            ));
        }
    }
    Ok(wanted)
}

fn redo_count(world: &World, branch: &str, params: &Params) -> Result<usize> {
    let undone = world.history(branch)?.undone.len();
    let wanted = positive_count(params)?;
    if wanted > undone {
        return Err(Error::new(
            "nothing_to_redo",
            if undone == 0 {
                format!("The branch {branch} has no undone checkpoints to redo.")
            } else {
                format!(
                    "The branch {branch} has {} to redo; redo at most that many.",
                    count(undone, "undone checkpoint", "undone checkpoints")
                )
            },
        ));
    }
    Ok(wanted)
}

fn restored_json(key: &str, restored: &Restored) -> Value {
    let overridden = restored.overridden.iter().take(LISTED);
    let overridden: Value = overridden
        .map(|(pos, found)| json!({"at": at(*pos), "found": found.name()}))
        .collect();
    let skipped = restored.skipped.iter().take(LISTED);
    let skipped: Value = skipped
        .map(|(pos, expected, found)| {
            json!({
                "at": at(*pos),
                "expected": expected.name(),
                "found": found.name(),
            })
        })
        .collect();
    json!({
        key: restored.checkpoints,
        "restored": restored.cells.blocks().count(),
        "overridden": {"items": overridden, "total": restored.overridden.len()},
        "skipped": {"items": skipped, "total": restored.skipped.len()},
        "box": bounds(restored.cells.blocks().map(|(pos, _)| pos)),
    })
}

fn save_script(site: &mut Site, params: &Params) -> Result<Value> {
    let branch = string(params, "branch")?;
    site.world.history(branch)?;
    let script = string(params, "script")?;
    let wrong = |c: char| c.is_control() || c == '/';
    if script.trim().is_empty() || script.chars().count() > 255 || script.chars().any(wrong) {
        return Err(Error::params(
            "params.script must be a file name of at most 255 characters, without a folder.",
        ));
    }
    let mut drafts = Vec::new();
    for (i, region) in list(params, "regions")?.iter().enumerate() {
        let place = format!("params.regions[{i}]");
        let fields = region.as_object().ok_or_else(|| {
            Error::params(format!(
                "{place} must be {{name, box, tags?, color?, description?}}."
            ))
        })?;
        drafts.push(draft(fields).map_err(|mut error| {
            error.message = error.message.replacen("params", &place, 1);
            error
        })?);
    }
    let (saved, removed) = site.regions.save_script(script, branch, drafts)?;
    Ok(json!({"saved": saved, "removed": removed}))
}

fn tell(site: &Site, players: &mut dyn Players, params: &Params) -> Result<Value> {
    let text = string(params, "text")?;
    let wrong = |c: char| c.is_control() || c == '§';
    if text.trim().is_empty() || text.chars().count() > 45 || text.chars().any(wrong) {
        return Err(Error::params(
            "params.text must be 1 to 45 characters without control characters or §.",
        ));
    }
    let to = optional_string(params, "player")?;
    let teleport = given(params, "teleport").map(teleport).transpose()?;
    let (delivered, blocked) = players.tell(site, text, to, teleport)?;
    let mut result = json!({ "delivered": delivered });
    if let Some(blocked) = blocked {
        result["blocked"] = json!(true);
        if let Some(standing) = blocked.standing {
            result["standing"] = json!(standing);
        }
    }
    Ok(result)
}

fn teleport(value: &Value) -> Result<Teleport> {
    let fields = value
        .as_object()
        .ok_or_else(|| Error::params("params.teleport must be {eye, yaw?, pitch?}."))?;
    let eye = numbers(fields.get("eye"))
        .ok_or_else(|| Error::params("params.teleport.eye must be [x, y, z]."))?;
    if eye[0].abs() > f64::from(FARTHEST) || eye[2].abs() > f64::from(FARTHEST) {
        return Err(Error::params(format!(
            "params.teleport.eye is outside the world border (x and z within {FARTHEST})."
        )));
    }
    let angle = |name: &str, limit: f64| {
        let Some(value) = given(fields, name) else {
            return Ok(None);
        };
        let angle = value.as_f64().filter(|angle| angle.abs() <= limit);
        angle.map(|angle| Some(angle as f32)).ok_or_else(|| {
            Error::params(format!(
                "params.teleport.{name} must be a number from -{limit} to {limit}."
            ))
        })
    };
    Ok(Teleport {
        eye,
        yaw: angle("yaw", 360.0)?,
        pitch: angle("pitch", 90.0)?,
    })
}

type Shared = Arc<Section<Cell<Block>>>;

/// Sections of a branch to encode on a worker.
fn collect(
    world: &World,
    branch: &str,
    at: impl Iterator<Item = SectionPos>,
) -> Result<Vec<Shared>> {
    let view = world.view(branch)?;
    // A world of blocks and air has no outside, except for its height.
    let empty = Arc::new(Section::<Cell<Block>>::empty());
    Ok(at
        .map(|at| {
            view.peek_section(at)
                .map_or_else(|| empty.clone(), |section| section.into_shared())
        })
        .collect())
}

/// A hash and the bytes it is of, as clients get them.
pub fn frame(hash: &str, bytes: &[u8]) -> Vec<u8> {
    [hash.as_bytes(), bytes].concat()
}

fn sections(world: &World, params: &Params) -> Result<Reply> {
    let branch = string(params, "branch")?;
    let positions = list(params, "at")?;
    if positions.len() > MAX_SECTIONS {
        return Err(Error::new(
            "limit_exceeded",
            format!(
                "params.at has {} positions; ask for at most {MAX_SECTIONS} per request.",
                positions.len()
            ),
        ));
    }
    let mut at = Vec::with_capacity(positions.len());
    for (i, value) in positions.iter().enumerate() {
        let numbers = value.as_array().filter(|list| list.len() == 3);
        let numbers = numbers.and_then(|list| list.iter().map(whole).collect::<Option<Vec<i64>>>());
        let Some([x, y, z]) = numbers.as_deref() else {
            return Err(Error::params(format!(
                "params.at[{i}] must be [sx, sy, sz] in whole numbers."
            )));
        };
        if !(-4..=19).contains(y) {
            return Err(Error::new(
                "outside_world",
                format!("Section [{x}, {y}, {z}] is outside the world height (sections -4 to 19)."),
            ));
        }
        at.push(SectionPos::new(*x as i32, *y as i32, *z as i32));
    }
    let sections = collect(world, branch, at.into_iter())?;
    let registries = world.registries.clone();
    Ok(Reply::Later(Box::new(move || {
        let frames: Vec<Vec<u8>> = (sections.iter())
            .map(|section| {
                let bytes = encode(section, &registries);
                frame(&hash(&bytes), &bytes)
            })
            .collect();
        Ok(Answer {
            result: json!({ "sent": frames.len() }),
            frames,
        })
    })))
}

fn capture(site: &Site, players: &dyn Players, params: &Params) -> Result<Reply> {
    let world = &site.world;
    let branch = string(params, "branch")?.to_owned();
    let bounds = corners(params, "box")?;
    let [x1, y1, z1, x2, y2, z2] = bounds;
    let size = |low: i32, high: i32| i64::from(high) - i64::from(low) + 1;
    let (width, height, depth) = (size(x1, x2), size(y1, y2), size(z1, z2));
    if width > MAX_WIDTH || height > MAX_HEIGHT || depth > MAX_WIDTH {
        return Err(Error::new(
            "limit_exceeded",
            format!(
                "params.box is {width} × {height} × {depth} blocks; a capture box is at most \
                 {MAX_WIDTH} × {MAX_HEIGHT} × {MAX_WIDTH}."
            ),
        ));
    }
    if y2 < HEIGHT.0 || y1 > HEIGHT.1 {
        return Err(Error::new(
            "outside_world",
            format!(
                "params.box is outside the world height ({} to {}).",
                HEIGHT.0, HEIGHT.1
            ),
        ));
    }
    check_border("params.box", bounds)?;
    let have = list(params, "have")?;
    if have.len() > MAX_HAVE {
        return Err(Error::new(
            "limit_exceeded",
            format!(
                "params.have has {} hashes; send at most {MAX_HAVE}.",
                have.len()
            ),
        ));
    }
    let have: HashSet<String> = (have.iter().enumerate())
        .map(|(i, value)| {
            let is_hash = |hash: &&str| {
                hash.len() == 32
                    && hash
                        .bytes()
                        .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
            };
            let hash = value.as_str().filter(is_hash).map(str::to_owned);
            hash.ok_or_else(|| {
                Error::params(format!(
                    "params.have[{i}] must be a hash of 32 lower-case hex digits."
                ))
            })
        })
        .collect::<Result<_>>()?;

    let mut at = Vec::new();
    for x in x1 >> 4..=x2 >> 4 {
        for z in z1 >> 4..=z2 >> 4 {
            for y in y1.max(HEIGHT.0) >> 4..=y2.min(HEIGHT.1) >> 4 {
                at.push(SectionPos::new(x, y, z));
            }
        }
    }
    let sections = collect(world, &branch, at.iter().copied())?;
    let registries = world.registries.clone();
    let entities = players.captured(site, block_bounds(bounds));
    let captured_at = time(SystemTime::now());
    let world = world.name.clone();
    Ok(Reply::Later(Box::new(move || {
        let mut result = json!({
            "world": world,
            "branch": branch,
            "box": bounds,
            "captured_at": captured_at,
            "minecraft_version": version::NAME,
        });
        let frames = write_capture(&mut result, &at, &sections, &registries, entities, &have);
        result["sent"] = json!(frames.len());
        Ok(Answer { result, frames })
    })))
}

/// Adds the sections, the states and the entities to a capture, and returns the frames to send.
fn write_capture(
    result: &mut Value,
    at: &[SectionPos],
    sections: &[Shared],
    registries: &Registries,
    entities: Vec<Value>,
    have: &HashSet<String>,
) -> Vec<Vec<u8>> {
    let mut frames = Vec::new();
    let mut sent = have.clone();
    let mut send = |hash: &str, bytes: &[u8]| {
        if sent.insert(hash.to_owned()) {
            frames.push(frame(hash, bytes));
        }
    };
    let mut states = BTreeMap::new();
    let mut looks = BTreeMap::new();
    let mut entries = Vec::with_capacity(sections.len());
    for (at, section) in at.iter().zip(sections) {
        let bytes = encode(section, registries);
        let hash = hash(&bytes);
        send(&hash, &bytes);
        entries.push(json!({"at": [at.x, at.y, at.z], "hash": hash}));
        // A palette can hold a block that no cell has any more.
        let blocks = section.blocks();
        let mut used = vec![false; blocks.palette().len()];
        blocks.slots().for_each(|slot| used[slot] = true);
        for (cell, _) in blocks.palette().iter().zip(used).filter(|(_, used)| *used) {
            let block = cell.as_block().unwrap_or(&Block::AIR);
            states
                .entry(block.name())
                .or_insert_with(|| light(block.state));
            if block.custom.is_some() {
                looks.insert(block.name(), state_name(block.state));
            }
        }
    }
    result["sections"] = Value::Array(entries);
    result["states"] = json!(states);
    if !looks.is_empty() {
        result["looks"] = json!(looks);
    }
    if !entities.is_empty() {
        let bytes = Value::Array(entities).to_string().into_bytes();
        let hash = hash(&bytes);
        send(&hash, &bytes);
        result["entities"] = json!(hash);
    }
    frames
}

/// A random UUID, for a checkpoint that no client asked for by one.
pub fn new_id() -> String {
    Uuid::new_v4().to_string()
}

/// The text of a reply.
pub fn reply_text(id: &Value, result: &Result<Value>) -> String {
    let reply = match result {
        Ok(result) => json!({"id": id, "ok": true, "result": result}),
        Err(error) => {
            let mut fields = json!({"code": error.code, "message": error.message});
            for (key, value) in &error.details {
                fields[key] = value.clone();
            }
            json!({"id": id, "ok": false, "error": fields})
        }
    };
    reply.to_string()
}
