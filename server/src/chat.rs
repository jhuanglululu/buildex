//! The lines the server writes to players: `[Buildex]`, a mark, and a few words. What needs more
//! words is in the hover.

use simc::proto::{ClickEvent, Text, TextColor};
use simc::text;

use crate::error::Error;
use crate::flat::Kind;
use crate::memory::{Part, heap, process, size};
use crate::protocol::Teleport;
use crate::regions::Region;
use crate::world::World;

/// Regions on one page of a list.
pub const PAGE: usize = 8;
/// Characters of a name in a line; the hover has all of it.
const SHOWN: usize = 23;

fn prefix() -> Text {
    text!("<gold>[Buildex] </gold>")
}

pub fn done(line: impl Into<Text>) -> Text {
    let line = line.into();
    text!("{}<green>✔ </green><gray>{line}", prefix())
}

pub fn notice(line: impl Into<Text>) -> Text {
    let line = line.into();
    text!("{}<#ff8800>! </#ff8800><gray>{line}", prefix())
}

pub fn failed(line: impl Into<Text>) -> Text {
    let line = line.into();
    text!("{}<red>✖ {line}", prefix())
}

/// Why an edit with Axiom wasn't written, with a button to write it.
pub fn held(line: &str, token: uuid::Uuid) -> Text {
    let hint = "Apply this change on the original branch";
    let apply = button("Confirm", hint, format!("/axiom apply {token}"));
    notice(text!("{line} {apply}"))
}

/// The code of an error as words, with the message in the hover.
pub fn refused(error: &Error) -> Text {
    let mut words = error.code.replace('_', " ");
    words[..1].make_ascii_uppercase();
    failed(Text::from(words).on_hover(text!("<gray>{}", error.message)))
}

pub fn button(label: &str, hint: &str, command: String) -> Text {
    text!("<gold>[{label}]</gold>")
        .on_hover(text!("<gray>{hint}"))
        .on_click(ClickEvent::run_command(command))
}

pub fn told(line: &str, teleport: Option<Teleport>) -> Text {
    let line = text!("{}<gray>{line}", prefix());
    let Some(Teleport {
        eye: [x, y, z],
        yaw,
        pitch,
    }) = teleport
    else {
        return line;
    };
    let mut command = format!("/buildex:tp {x} {y} {z}");
    if yaw.is_some() || pitch.is_some() {
        // `~` keeps the player's own.
        let angle = |angle: Option<f32>| angle.map_or("~".to_owned(), |angle| angle.to_string());
        command += &format!(" {} {}", angle(yaw), angle(pitch));
    }
    let hint = format!("Eyes at {x:.2}, {y:.2}, {z:.2}");
    text!("{line} {}", button("tp", &hint, command))
}

pub fn leave() -> Text {
    button("leave", "Back to main", "/worktree leave".to_owned())
}

fn shortened(name: &str) -> String {
    if name.chars().count() <= SHOWN {
        return name.to_owned();
    }
    let start: String = name.chars().take(SHOWN - 1).collect();
    start + "…"
}

/// A name that shows the region in its hover.
pub fn region(region: &Region) -> Text {
    let [x1, y1, z1, x2, y2, z2] = region.bounds;
    let mut lines = vec![
        text!("<gray>Region <aqua>{}", region.name),
        text!("<gray>min <white>{x1}, {y1}, {z1}"),
        text!("<gray>max <white>{x2}, {y2}, {z2}"),
        text!(
            "<gray>size <white>{}×{}×{}",
            x2 - x1 + 1,
            y2 - y1 + 1,
            z2 - z1 + 1
        ),
    ];
    let tags = region.all_tags();
    if !tags.is_empty() {
        lines.push(text!("<aqua>#{}", tags.join(" #")));
    }
    if !region.description.is_empty() {
        lines.push(text!("<gray>{}", region.description));
    }
    let hover = (lines.into_iter()).reduce(|all, line| text!("{all}<newline>{line}"));
    text!("<aqua>{}", shortened(&region.name)).on_hover(hover.expect("it has a name"))
}

/// One page of a list that `command` shows, each region with whether its player sees it.
pub fn page(head: Text, command: &str, regions: &[(Region, bool)], page: usize) -> Text {
    let pages = regions.len().div_ceil(PAGE);
    let mut lines = text!(
        "{}<gray>{head} (<white>{}</white>)",
        prefix(),
        regions.len()
    );
    for (each, visible) in regions.iter().skip((page - 1) * PAGE).take(PAGE) {
        let color = TextColor::hex(crate::drawing::rgb(each.shown_color()));
        let (word, hint) = if *visible {
            ("hide", "Hide it for you")
        } else {
            ("show", "Show it to you")
        };
        let rule = button(word, hint, format!("/region {word} {}", each.name));
        let go = button(
            "tp",
            "Go to its center, or above",
            format!("/region tp {}", each.name),
        );
        let name = region(each);
        lines = text!("{lines}<newline>  <{color}>■ </{color}>{name} {rule} {go}");
    }
    if pages > 1 {
        let to = |label: &str, to: usize| {
            if (1..=pages).contains(&to) && to != page {
                button(
                    label,
                    &format!("Page {to}"),
                    format!("/region {command} {to}"),
                )
            } else {
                text!("<dark_gray>[{label}]")
            }
        };
        let (first, before) = (to("<<", 1), to("<", page.wrapping_sub(1)));
        let (after, last) = (to(">", page + 1), to(">>", pages));
        lines =
            text!("{lines}<newline>{first} {before} <gray>({page}/{pages})</gray> {after} {last}");
    }
    lines
}

pub fn worktrees(world: &World) -> Text {
    let names = &world.worktrees;
    if names.is_empty() {
        return notice(text!("No worktrees in <aqua>{}", world.name));
    }
    let mut lines = text!(
        "{}<gray>Worktrees (<white>{}</white>)",
        prefix(),
        names.len()
    );
    for (name, worktree) in names {
        let view = button(
            "view",
            "See and change it here",
            format!("/worktree view {name}"),
        );
        let cells = crate::error::count(worktree.size(), "changed cell", "changed cells");
        let name = text!("<aqua>{name}").on_hover(text!("<gray>{cells}"));
        lines = text!("{lines}<newline>  {name} {view}");
        if let Some(parent) = &worktree.scratch_of {
            lines = text!("{lines} <gray>scratch of {parent}</gray>");
        }
    }
    lines
}

/// The worlds, for a player who is in the one named `here`.
pub fn worlds(worlds: &[(String, Kind)], here: &str) -> Text {
    let mut lines = text!("{}<gray>Worlds (<white>{}</white>)", prefix(), worlds.len());
    for (name, kind) in worlds {
        let go = if name == here {
            text!("<dark_gray>here")
        } else {
            go(name)
        };
        let name = text!("<aqua>{name}").on_hover(text!("<gray>{}", kind.name()));
        lines = text!("{lines}<newline>  {name} {go}");
    }
    lines
}

pub fn go(world: &str) -> Text {
    button("go", "Go to this world", format!("/world {world}"))
}

/// How much memory the server uses, with the largest parts.
pub fn memory(parts: &[Part]) -> Text {
    let heap = u64::try_from(heap()).unwrap_or(0);
    let mut lines = text!("{}<gray>Memory <white>{}", prefix(), size(heap)).on_hover(text!(
        "<gray>What the server has allocated. The parts are<newline>added up from their sections. \
         More is in<newline>memory.csv in the data folder."
    ));
    if let Some(process) = process() {
        let process = size(process);
        lines = text!("{lines}<dark_gray>, the process <white>{process}");
    }
    let mut parts: Vec<&Part> = parts.iter().filter(|part| part.bytes > 0).collect();
    parts.sort_by_key(|part| std::cmp::Reverse(part.bytes));
    for part in parts.into_iter().take(PAGE) {
        let (name, bytes) = (shortened(&part.name), size(part.bytes as u64));
        lines = text!(
            "{lines}<newline>  <aqua>{name}</aqua> <dark_gray>{}</dark_gray> <white>{bytes}",
            part.what
        );
    }
    lines
}

/// Dimensions and original corner order are independently useful in commands and scripts.
pub fn selection_size(selection: crate::edit::Selection) -> Text {
    let [Some(a), Some(b)] = selection.corners else {
        return failed("Select a box first");
    };
    let bounds = simc::world::BlockBounds::new(a, b);
    let [x, y, z] = bounds.size();
    let volume = crate::edit::volume(bounds);
    let copy = |label: &str, value: String| {
        text!("<aqua>[{label}]</aqua>")
            .on_hover(text!("Copy {value}"))
            .on_click(ClickEvent::copy_to_clipboard(value))
    };
    let size = copy("Size", format!("{x} {y} {z}"));
    let first = format!("{} {} {}", a.x, a.y, a.z);
    let second = format!("{} {} {}", b.x, b.y, b.z);
    let pair = copy("Both", format!("{first} {second}"));
    let pos1 = copy("Pos1", first.clone());
    let pos2 = copy("Pos2", second.clone());
    notice(text!(
        "{size} {x} × {y} × {z} ({volume} blocks)<newline>{pos1} {first}  {pos2} {second}  {pair}"
    ))
}
