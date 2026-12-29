//! Regions and annotations: what players see drawn in the world beside its blocks.
//!
//! What a script saves as `gate` on the worktree `other` is stored under its full name, `gate+other`.
//! Everything else is stored under its plain name.

use std::collections::BTreeMap;
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::data::DYES;
use crate::error::{Error, Result, existing};
use crate::protocol::check_box;
use crate::world::{MAIN, World, time};

const MAX_REGIONS: usize = 1024;
const MAX_TAGS: usize = 16;
const MAX_TEXT: usize = 256;
const MAX_TTL: u64 = 86_400;
const MAX_ANNOTATIONS: usize = 128;
const MAX_RULES: usize = 256;
pub const LAST_CHANGE: &str = "last_change";
/// The colors a region without one takes, by its first tag.
const DEFAULTS: [&str; 10] = [
    "yellow",
    "lime",
    "cyan",
    "magenta",
    "light_blue",
    "orange",
    "pink",
    "red",
    "purple",
    "green",
];

/// Who made a region.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Source {
    Player,
    Agent,
    Script {
        script: String,
        branch: String,
    },
    /// A last change, of this branch.
    Run {
        branch: String,
    },
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Region {
    /// Its full name.
    pub name: String,
    pub bounds: [i32; 6],
    /// The tags that were given. The automatic ones come from the source.
    pub tags: Vec<String>,
    pub color: Option<String>,
    pub description: String,
    pub expires: Option<SystemTime>,
    pub source: Source,
}

/// A region to store.
#[derive(Clone, Debug)]
pub struct Draft {
    pub name: String,
    pub bounds: [i32; 6],
    pub tags: Option<Vec<String>>,
    pub color: Option<String>,
    pub description: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Target {
    Name(String),
    Tag(String),
    All,
}

/// Which regions a player sees. The last rule that matches one decides.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Rules(Vec<(bool, Target)>);

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Regions {
    stored: BTreeMap<String, Region>,
}

fn invalid(message: impl Into<String>) -> Error {
    Error::new("invalid_region", message)
}

impl Region {
    pub fn all_tags(&self) -> Vec<String> {
        let mut tags = self.tags.clone();
        match &self.source {
            Source::Player => tags.push("from_player".into()),
            Source::Agent => tags.push("from_agent".into()),
            Source::Script { script, .. } => {
                tags.push("from_script".into());
                tags.push(format!("script_{}", stem(script)));
            }
            Source::Run { .. } => tags.push("from_run".into()),
        }
        tags
    }

    /// The color it is drawn in: its own, or one from its first tag or its source.
    pub fn shown_color(&self) -> &str {
        if let Some(color) = &self.color {
            return color;
        }
        if let Some(tag) = self.tags.first() {
            // Java's `String.hashCode`. Tags are ASCII.
            let hash = tag.bytes().fold(0i32, |hash, byte| {
                hash.wrapping_mul(31).wrapping_add(i32::from(byte))
            });
            return DEFAULTS[hash.rem_euclid(DEFAULTS.len() as i32) as usize];
        }
        match self.source {
            Source::Player => "orange",
            Source::Agent => "yellow",
            Source::Script { .. } => "lime",
            Source::Run { .. } => "light_blue",
        }
    }

    pub fn json(&self) -> Value {
        let mut record = Map::new();
        record.insert("name".into(), json!(self.name));
        record.insert("box".into(), json!(self.bounds));
        record.insert("tags".into(), json!(self.all_tags()));
        record.insert("color".into(), json!(self.shown_color()));
        record.insert("description".into(), json!(self.description));
        if let Some(expires) = self.expires {
            record.insert("expires".into(), json!(time(expires)));
        }
        match &self.source {
            Source::Script { script, branch } => {
                record.insert("script".into(), json!(script));
                record.insert("branch".into(), json!(branch));
            }
            Source::Run { branch } => {
                record.insert("branch".into(), json!(branch));
            }
            Source::Player | Source::Agent => {}
        }
        Value::Object(record)
    }

    pub fn is_last_change(&self) -> bool {
        matches!(self.source, Source::Run { .. })
    }
}

/// What a script saves as `name` on `branch` is stored under. No name that is given holds a `+`.
fn full_name(name: &str, branch: &str) -> String {
    if branch == MAIN {
        name.to_owned()
    } else {
        format!("{name}+{branch}")
    }
}

/// The plain name in a full one, and the worktree if it is a region of one.
fn split(full: &str) -> (&str, Option<&str>) {
    full.split_once('+')
        .map_or((full, None), |(name, worktree)| (name, Some(worktree)))
}

/// `house.py` is `house`.
fn stem(script: &str) -> String {
    let stem = script.rsplit_once('.').map_or(script, |(stem, _)| stem);
    let stem = if stem.is_empty() { script } else { stem };
    let allowed = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_' || c == '-';
    (stem.to_lowercase().chars())
        .map(|c| if allowed(c) { c } else { '_' })
        .take(25)
        .collect()
}

impl Target {
    pub fn matches(&self, region: &Region) -> bool {
        match self {
            Target::Name(name) => region.name == *name,
            Target::Tag(tag) => region.all_tags().contains(tag),
            Target::All => true,
        }
    }
}

impl Rules {
    pub fn add(&mut self, show: bool, target: Target) {
        if target == Target::All {
            self.0.clear();
        } else {
            self.0.retain(|(_, other)| *other != target);
        }
        self.0.push((show, target));
        let extra = self.0.len().saturating_sub(MAX_RULES);
        self.0.drain(..extra);
    }

    pub fn shows(&self, region: &Region) -> bool {
        let mut rules = self.0.iter().rev();
        rules
            .find(|(_, target)| target.matches(region))
            .is_none_or(|(show, _)| *show)
    }
}

pub fn check_name(name: &str) -> Result<()> {
    let first = name.bytes().next();
    let starts = first.is_some_and(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit());
    let valid =
        |byte: u8| byte.is_ascii_lowercase() || byte.is_ascii_digit() || b"_.:-".contains(&byte);
    if !starts || name.len() > 64 || !name.bytes().all(valid) {
        return Err(Error::new(
            "invalid_region_name",
            format!(
                "Region name \"{name}\" is not valid; use 1 to 64 of a-z, 0-9, _, ., : and -, \
                 starting with a letter or digit."
            ),
        ));
    }
    if name == LAST_CHANGE || name.starts_with("last_change.") {
        return Err(Error::new(
            "invalid_region_name",
            format!(
                "Region name \"{name}\" is reserved for the last change of a branch; choose another \
                 name."
            ),
        ));
    }
    Ok(())
}

/// Checks tags to find regions by, automatic ones included.
pub fn check_tag(tag: &str) -> Result<()> {
    let first = tag.bytes().next();
    let starts = first.is_some_and(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit());
    let valid =
        |byte: u8| byte.is_ascii_lowercase() || byte.is_ascii_digit() || b"_:-".contains(&byte);
    if !starts || tag.len() > 32 || !tag.bytes().all(valid) {
        return Err(invalid(format!(
            "Tag \"{tag}\" is not valid; use 1 to 32 of a-z, 0-9, _, : and -, starting with a \
             letter or digit."
        )));
    }
    Ok(())
}

fn check_manual_tag(tag: &str) -> Result<()> {
    check_tag(tag)?;
    if tag.starts_with("from_") || tag.starts_with("script_") {
        return Err(invalid(format!(
            "Tag \"{tag}\" is not allowed; tags starting with from_ and script_ are set by Buildex."
        )));
    }
    Ok(())
}

fn check_tags(tags: &[String]) -> Result<()> {
    for (i, tag) in tags.iter().enumerate() {
        check_manual_tag(tag)?;
        if tags[..i].contains(tag) {
            return Err(invalid(format!("Tag \"{tag}\" is given twice.")));
        }
    }
    if tags.len() > MAX_TAGS {
        return Err(invalid(format!(
            "A region has at most {MAX_TAGS} tags; got {}.",
            tags.len()
        )));
    }
    Ok(())
}

impl Draft {
    fn check(&self) -> Result<()> {
        check_name(&self.name)?;
        check_box("The box", self.bounds)?;
        check_tags(self.tags.as_deref().unwrap_or_default())?;
        if let Some(color) = &self.color
            && !DYES.contains(&color.as_str())
        {
            return Err(invalid(format!(
                "Unknown color \"{color}\"; use one of {}.",
                DYES.join(", ")
            )));
        }
        if let Some(description) = &self.description
            && (description.chars().count() > MAX_TEXT || description.chars().any(char::is_control))
        {
            return Err(invalid(format!(
                "A description is at most {MAX_TEXT} characters without control characters."
            )));
        }
        Ok(())
    }

    /// The region, with what isn't given taken from the one it replaces.
    fn store(self, old: Option<&Region>, expires: Option<SystemTime>, source: Source) -> Region {
        Region {
            name: self.name,
            bounds: self.bounds,
            tags: self
                .tags
                .or(old.map(|old| old.tags.clone()))
                .unwrap_or_default(),
            color: self.color.or(old.and_then(|old| old.color.clone())),
            description: (self.description)
                .or(old.map(|old| old.description.clone()))
                .unwrap_or_default(),
            expires,
            source,
        }
    }
}

fn expiry(ttl: Option<i64>, problem: impl Fn(String) -> Error) -> Result<Option<SystemTime>> {
    let Some(ttl) = ttl else { return Ok(None) };
    match u64::try_from(ttl) {
        Ok(seconds @ 1..=MAX_TTL) => Ok(Some(SystemTime::now() + Duration::from_secs(seconds))),
        _ => Err(problem(format!(
            "params.ttl_seconds must be a whole number from 1 to {MAX_TTL}."
        ))),
    }
}

impl Regions {
    /// The regions that somebody made, as `branch` shows them, by their plain names. One of the
    /// branch's own is in place of any other of its name.
    pub fn shown_on(&self, branch: &str) -> BTreeMap<&str, &Region> {
        let mut shown = BTreeMap::new();
        for (full, region) in &self.stored {
            match split(full) {
                (name, None) => {
                    shown.entry(name).or_insert(region);
                }
                (name, Some(worktree)) if worktree == branch => {
                    shown.insert(name, region);
                }
                _ => {}
            }
        }
        shown
    }

    /// How many are stored under plain names, or on this worktree.
    fn count(&self, worktree: Option<&str>) -> usize {
        let names = self.stored.keys();
        names.filter(|full| split(full).1 == worktree).count()
    }

    /// Gives what scripts saved on worktrees its full name. Earlier versions stored it under the
    /// plain one.
    pub fn upgrade(&mut self) {
        let stored = std::mem::take(&mut self.stored).into_values();
        self.stored = stored
            .map(|mut region| {
                if let Source::Script { branch, .. } = &region.source
                    && split(&region.name).1.is_none()
                {
                    region.name = full_name(&region.name, branch);
                }
                (region.name.clone(), region)
            })
            .collect();
    }

    /// Every region of the world by name, the last changes among them.
    pub fn list(&self, world: &World) -> Vec<Region> {
        let mut regions: Vec<Region> = self.stored.values().cloned().collect();
        let branches = std::iter::once(MAIN).chain(world.worktrees.keys().map(String::as_str));
        for branch in branches {
            let newest = world
                .history(branch)
                .ok()
                .and_then(|history| history.newest());
            let Some(bounds) = newest.and_then(|record| record.checkpoint.bounds) else {
                continue;
            };
            regions.push(Region {
                name: if branch == MAIN {
                    LAST_CHANGE.to_owned()
                } else {
                    format!("{LAST_CHANGE}.{branch}")
                },
                bounds,
                tags: Vec::new(),
                color: None,
                description: String::new(),
                expires: None,
                source: Source::Run {
                    branch: branch.to_owned(),
                },
            });
        }
        regions.sort_by(|a, b| a.name.cmp(&b.name));
        regions
    }

    /// The regions any of `targets` names. An unknown name is an error, an unknown tag isn't.
    pub fn find(&self, world: &World, targets: &[Target]) -> Result<Vec<Region>> {
        let mut regions = self.list(world);
        for target in targets {
            if let Target::Name(name) = target
                && !regions.iter().any(|region| region.name == *name)
            {
                let names = regions.iter().map(|region| region.name.as_str());
                return Err(Error::new(
                    "region_not_found",
                    format!(
                        "Region \"{name}\" not found in world {}; {}.",
                        world.name,
                        existing("regions", names)
                    ),
                ));
            }
        }
        regions.retain(|region| targets.iter().any(|target| target.matches(region)));
        Ok(regions)
    }

    pub fn put(&mut self, draft: Draft, ttl: Option<i64>, source: Source) -> Result<Region> {
        draft.check()?;
        let expires = expiry(ttl, invalid)?;
        let old = self.stored.get(&draft.name);
        if old.is_none() && self.count(None) >= MAX_REGIONS {
            return Err(limit());
        }
        let region = draft.store(old, expires, source);
        self.stored.insert(region.name.clone(), region.clone());
        Ok(region)
    }

    pub fn tag(
        &mut self,
        world: &World,
        name: &str,
        add: &[String],
        remove: &[String],
    ) -> Result<Region> {
        self.find(world, &[Target::Name(name.to_owned())])?;
        for tag in add.iter().chain(remove) {
            check_manual_tag(tag)?;
        }
        let region = self.stored.get_mut(name).ok_or_else(|| reserved(name))?;
        let mut tags = region.tags.clone();
        tags.retain(|tag| !remove.contains(tag));
        for tag in add {
            if !tags.contains(tag) {
                tags.push(tag.clone());
            }
        }
        check_tags(&tags)?;
        region.tags = tags;
        Ok(region.clone())
    }

    /// Removes the regions and returns their names. A last change can't be removed.
    pub fn remove(&mut self, world: &World, targets: &[Target]) -> Result<Vec<String>> {
        let found = self.find(world, targets)?;
        let by_name = |region: &Region| targets.contains(&Target::Name(region.name.clone()));
        if let Some(region) = found
            .iter()
            .find(|region| region.is_last_change() && by_name(region))
        {
            return Err(reserved(&region.name));
        }
        let names = found.into_iter().filter(|region| !region.is_last_change());
        let names: Vec<String> = names.map(|region| region.name).collect();
        for name in &names {
            self.stored.remove(name);
        }
        Ok(names)
    }

    /// Puts what a run saved in the place of what the script saved on the branch before. Returns
    /// the full names stored and those that are gone.
    pub fn save_script(
        &mut self,
        script: &str,
        branch: &str,
        drafts: Vec<Draft>,
    ) -> Result<(Vec<String>, Vec<String>)> {
        for (i, draft) in drafts.iter().enumerate() {
            draft.check()?;
            if drafts[..i].iter().any(|other| other.name == draft.name) {
                return Err(invalid(format!(
                    "Region \"{}\" is given twice.",
                    draft.name
                )));
            }
            // On a worktree a plain name is in use too: there the two would be one name.
            let names = [draft.name.clone(), full_name(&draft.name, branch)];
            let mut found = names.iter().filter_map(|name| self.stored.get(name));
            let owner = found.find_map(|region| match &region.source {
                Source::Player => Some("a player".to_owned()),
                Source::Agent => Some("the CLI".to_owned()),
                Source::Script { script: other, .. } if other != script => {
                    Some(format!("the script {other}"))
                }
                _ => None,
            });
            let Some(owner) = owner else { continue };
            return Err(Error::new(
                "region_name_taken",
                format!(
                    "Region \"{}\" belongs to {owner}; save it under another name.",
                    draft.name
                ),
            ));
        }
        let source = Source::Script {
            script: script.to_owned(),
            branch: branch.to_owned(),
        };
        let mut regions = self.clone();
        regions.stored.retain(|_, region| region.source != source);
        let mut saved = Vec::with_capacity(drafts.len());
        for mut draft in drafts {
            draft.name = full_name(&draft.name, branch);
            saved.push(draft.name.clone());
            let region = draft.store(None, None, source.clone());
            regions.stored.insert(region.name.clone(), region);
        }
        if regions.count((branch != MAIN).then_some(branch)) > MAX_REGIONS {
            return Err(limit());
        }
        let gone = self
            .stored
            .keys()
            .filter(|name| !regions.stored.contains_key(*name));
        let gone = gone.cloned().collect();
        *self = regions;
        Ok((saved, gone))
    }

    /// Removes what scripts saved on a worktree that is gone.
    pub fn branch_removed(&mut self, name: &str) {
        self.stored.retain(
            |_, region| !matches!(&region.source, Source::Script { branch, .. } if branch == name),
        );
    }

    pub fn expire(&mut self, now: SystemTime) {
        self.stored
            .retain(|_, region| region.expires.is_none_or(|expires| expires > now));
    }
}

fn limit() -> Error {
    Error::new(
        "region_limit",
        format!("A branch has at most {MAX_REGIONS} regions; remove some first."),
    )
}

fn reserved(name: &str) -> Error {
    Error::new(
        "region_reserved",
        format!(
            "Region \"{name}\" is the last change of a branch, which follows the history; it can only \
             be shown or hidden."
        ),
    )
}

#[derive(Clone, Debug, PartialEq)]
pub enum Shape {
    Line { from: [f64; 3], to: [f64; 3] },
    Label { at: [f64; 3], text: String },
}

#[derive(Clone, Debug, PartialEq)]
pub struct Annotation {
    pub id: String,
    pub shape: Shape,
    pub color: String,
    pub expires: SystemTime,
}

/// They live until they expire or the server stops.
#[derive(Default)]
pub struct Annotations(BTreeMap<String, Annotation>);

impl Annotation {
    pub fn json(&self) -> Value {
        let mut record = Map::new();
        record.insert("id".into(), json!(self.id));
        match &self.shape {
            Shape::Line { from, to } => {
                record.insert("kind".into(), json!("line"));
                record.insert("from".into(), json!(from));
                record.insert("to".into(), json!(to));
            }
            Shape::Label { at, text } => {
                record.insert("kind".into(), json!("label"));
                record.insert("at".into(), json!(at));
                record.insert("text".into(), json!(text));
            }
        }
        record.insert("color".into(), json!(self.color));
        record.insert("expires".into(), json!(time(self.expires)));
        Value::Object(record)
    }

    pub fn parse(params: &Map<String, Value>, world: &World) -> Result<Annotation> {
        let invalid = |message: String| Error::new("invalid_annotation", message);
        let given = |key: &str| params.get(key).filter(|value| !value.is_null());
        let text = |key: &str| given(key).and_then(Value::as_str);
        let id = text("id").filter(|id| {
            (1..=64).contains(&id.len())
                && id
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || b"_-".contains(&byte))
        });
        let id = id.ok_or_else(|| {
            invalid("params.id must be 1 to 64 of A-Z, a-z, 0-9, _ and -.".into())
        })?;
        let height = simc::world::ChunkStore::height(&world.main);
        let point = |name: &str| -> Result<[f64; 3]> {
            let point = crate::protocol::numbers(given(name))
                .ok_or_else(|| invalid(format!("params.{name} must be [x, y, z].")))?;
            let [x, y, z] = point;
            let (low, high) = (f64::from(height.min_y()), f64::from(height.max_y() + 1));
            if x.abs() > 29_999_984.0 || z.abs() > 29_999_984.0 || y < low || y > high {
                return Err(invalid(format!(
                    "params.{name} is outside the world (y {low} to {high}, x and z within 29999984)."
                )));
            }
            Ok(point)
        };
        let (kind, own, other): (_, &[&str], &[&str]) = match text("kind") {
            Some("line") => ("line", &["from", "to"], &["at"]),
            Some("label") => ("label", &["at"], &["from", "to"]),
            Some("box") => {
                return Err(invalid(
                    "Annotations are lines and labels; put a box as a region, with region_put."
                        .into(),
                ));
            }
            _ => return Err(invalid("params.kind must be line or label.".into())),
        };
        if let Some(key) = other.iter().find(|key| given(key).is_some()) {
            return Err(invalid(format!(
                "A {kind} annotation takes {}, not {key}.",
                own.join(" and ")
            )));
        }
        if let Some(key) = own.iter().find(|key| given(key).is_none()) {
            return Err(invalid(format!("A {kind} annotation needs params.{key}.")));
        }
        let shape = if kind == "line" {
            if given("text").is_some() {
                return Err(invalid(
                    "A line annotation has no text; put a caption as a separate label annotation."
                        .into(),
                ));
            }
            Shape::Line {
                from: point("from")?,
                to: point("to")?,
            }
        } else {
            let label = match given("text") {
                None => "",
                Some(value) => value.as_str().unwrap_or("\0"),
            };
            let wrong = |c: char| (c.is_control() && c != '\n') || c == '§';
            if label.chars().count() > MAX_TEXT || label.chars().any(wrong) {
                return Err(invalid(format!(
                    "params.text must be text of at most {MAX_TEXT} characters, without control \
                     characters other than new lines, or §."
                )));
            }
            if label.trim().is_empty() {
                return Err(invalid("A label annotation needs params.text.".into()));
            }
            Shape::Label {
                at: point("at")?,
                text: label.to_owned(),
            }
        };
        let color = given("color").map_or(Some("orange"), Value::as_str);
        let color = color.filter(|color| DYES.contains(color));
        let color = color
            .ok_or_else(|| invalid(format!("params.color must be one of {}.", DYES.join(", "))))?;
        let ttl = given("ttl_seconds").map_or(1800, |ttl| ttl.as_i64().unwrap_or(0));
        Ok(Annotation {
            id: id.to_owned(),
            shape,
            color: color.to_owned(),
            expires: expiry(Some(ttl), invalid)?.expect("it has a time to live"),
        })
    }
}

impl Annotations {
    pub fn put(&mut self, annotation: Annotation) -> Result<()> {
        if !self.0.contains_key(&annotation.id) && self.0.len() >= MAX_ANNOTATIONS {
            return Err(Error::new(
                "annotation_limit",
                format!("A world has at most {MAX_ANNOTATIONS} annotations; remove some first."),
            ));
        }
        self.0.insert(annotation.id.clone(), annotation);
        Ok(())
    }

    pub fn remove(&mut self, world: &World, id: &str) -> Result<()> {
        if self.0.remove(id).is_some() {
            return Ok(());
        }
        Err(Error::new(
            "annotation_not_found",
            format!(
                "Annotation \"{id}\" not found in world {} (it may have expired); {}.",
                world.name,
                existing("annotations", self.0.keys().map(String::as_str))
            ),
        ))
    }

    pub fn list(&self) -> impl ExactSizeIterator<Item = &Annotation> {
        self.0.values()
    }

    pub fn expire(&mut self, now: SystemTime) {
        self.0.retain(|_, annotation| annotation.expires > now);
    }
}
