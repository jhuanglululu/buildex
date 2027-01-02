//! What is drawn in the world for players: the edges and names of regions, annotations, and what each
//! player selected.
//!
//! An edge is cut into pieces, and only those near a player are entities, so a region can be as
//! large as the world. A piece is one entity for everybody who sees it.

use std::collections::{HashMap, HashSet};

use simc::data::{Block as Kind, BlockPos, BlockState, EntityId, Quat, Vec3};
use simc::entity::{
    Billboard, Brightness, Display, EntityIds, EntityTracker, Pass, SharedFlags, Transform, meta,
};
use simc::proto::{EncodeError, TextColor};
use simc::text;
use uuid::Uuid;

use crate::regions::{Annotation, Region, Rules, Shape};

/// How thick a line is, in blocks.
const THICKNESS: f32 = 0.06;
/// The longest piece of an edge.
const PIECE: i32 = 32;
/// How far from a player its pieces are, along x and z.
const RANGE: f64 = 128.0;
/// The most pieces one player gets, the nearest first.
const MOST: usize = 1024;
/// A client hides a display 64 blocks times this away.
const VIEW: f32 = 16.0;
/// A text display that is seen through blocks, on vanilla's background.
const SEE_THROUGH: u8 = 0b110;
pub const FULL_BRIGHT: Brightness = Brightness { block: 15, sky: 15 };

/// One entity. Parts that look the same are the same one.
#[derive(Clone, PartialEq, Eq, Hash)]
enum Part {
    Name {
        name: String,
        color: String,
        bounds: [i32; 6],
    },
    Edge {
        color: String,
        bounds: [i32; 6],
        /// 0 is x, 1 is y and 2 is z.
        axis: usize,
        /// Whether it is at the high side of x, y and z. The one of its axis is always low.
        high: [bool; 3],
        piece: i32,
    },
    /// By the position of an annotation in the list.
    Annotation(usize),
    Change {
        at: BlockPos,
        color: &'static str,
    },
    /// A corner of a selection.
    Corner {
        second: bool,
        at: BlockPos,
    },
    CornerName {
        second: bool,
        at: BlockPos,
    },
}

struct Drawn {
    display: Display,
    viewers: HashSet<Uuid>,
}

#[derive(Default)]
pub struct Drawing {
    parts: HashMap<Part, Drawn>,
    annotations: Vec<Annotation>,
}

/// A player to draw for.
pub struct Viewer<'a> {
    pub id: Uuid,
    pub eye: Vec3,
    pub rules: Option<&'a Rules>,
    /// The first and the second corner, to mark.
    pub corners: [Option<BlockPos>; 2],
    /// Boxes that only this player sees, with their colors.
    pub changes: Vec<(BlockPos, &'static str)>,
    pub boxes: Vec<([i32; 6], &'static str)>,
}

/// The color of the box of a selection, and of a paste that is too large to show.
pub const SELECTED: &str = "yellow";
pub const PASTED: &str = "white";
/// The names and the colors of the corners.
const CORNERS: [(&str, &str); 2] = [("pos1", "lime"), ("pos2", "light_blue")];

impl Drawing {
    /// Brings the entities to what the players should see now.
    pub fn update(
        &mut self,
        regions: &[Region],
        annotations: Vec<Annotation>,
        viewers: &[Viewer],
        ids: &EntityIds,
        tracker: &mut EntityTracker<Uuid>,
    ) {
        if annotations != self.annotations {
            self.parts
                .retain(|part, _| !matches!(part, Part::Annotation(_)));
            self.annotations = annotations;
        }
        let mut wanted: HashMap<Part, HashSet<Uuid>> = HashMap::new();
        for viewer in viewers {
            let shown = regions
                .iter()
                .filter(|region| viewer.rules.is_none_or(|rules| rules.shows(region)));
            let mut near = Vec::new();
            shown.for_each(|region| parts(region, viewer.eye, &mut near));
            for (bounds, color) in &viewer.boxes {
                edges(*bounds, color, viewer.eye, &mut near);
            }
            for &(at, color) in &viewer.changes {
                add_near(
                    center(at),
                    Part::Change { at, color },
                    viewer.eye,
                    &mut near,
                );
            }
            near.sort_by(|(a, _), (b, _)| a.total_cmp(b));
            near.truncate(MOST);
            let near = near.into_iter().map(|(_, part)| part);
            let corners = viewer.corners.iter().enumerate();
            let corners = corners.filter_map(|(i, at)| at.map(|at| (i == 1, at)));
            let corners = corners.flat_map(|(second, at)| {
                [Part::Corner { second, at }, Part::CornerName { second, at }]
            });
            let own = corners.chain((0..self.annotations.len()).map(Part::Annotation));
            for part in near.chain(own) {
                wanted.entry(part).or_default().insert(viewer.id);
            }
        }
        self.parts.retain(|part, _| wanted.contains_key(part));
        for (part, viewers) in wanted {
            if let Some(drawn) = self.parts.get_mut(&part) {
                if drawn.viewers != viewers {
                    drawn.viewers = viewers;
                    tracker.refresh(drawn.display.body().id());
                }
                continue;
            }
            match display(&part, &self.annotations, ids.next()) {
                Ok(display) => {
                    self.parts.insert(part, Drawn { display, viewers });
                }
                Err(error) => eprintln!("A display can't be drawn: {error}"),
            }
        }
    }

    /// Feeds the entities to a pass of every tick.
    pub fn feed(&mut self, pass: &mut Pass<'_, '_, Uuid>) {
        for Drawn { display, viewers } in self.parts.values_mut() {
            pass.entity(display, |viewer, _| viewers.contains(viewer));
        }
    }
}

/// Adds the parts of a region near `eye`, with how far they are, squared.
fn parts(region: &Region, eye: Vec3, near: &mut Vec<(f64, Part)>) {
    let (bounds, color) = (region.bounds, region.shown_color());
    let name = Part::Name {
        name: region.name.clone(),
        color: color.to_owned(),
        bounds,
    };
    add_near(middle(bounds), name, eye, near);
    edges(bounds, color, eye, near);
}

/// Adds a part if it is near `eye`.
fn add_near([x, y, z]: [f64; 3], part: Part, eye: Vec3, near: &mut Vec<(f64, Part)>) {
    let (x, y, z) = (x - eye.x, y - eye.y, z - eye.z);
    if x * x + z * z <= RANGE * RANGE {
        near.push((x * x + y * y + z * z, part));
    }
}

/// Adds the pieces of the edges of a box near `eye`.
fn edges(bounds: [i32; 6], color: &str, eye: Vec3, near: &mut Vec<(f64, Part)>) {
    for axis in 0..3 {
        let length = bounds[axis + 3] + 1 - bounds[axis];
        let pieces = (length + PIECE - 1) / PIECE;
        let (first, last) = if axis == 1 {
            (0, pieces - 1)
        } else {
            // Only those that can be near, however long the edge is.
            let at = if axis == 0 { eye.x } else { eye.z } - f64::from(bounds[axis]);
            let first = ((at - RANGE) / f64::from(PIECE)).floor() as i32 - 1;
            let last = ((at + RANGE) / f64::from(PIECE)).ceil() as i32;
            (first.max(0), last.min(pieces - 1))
        };
        for side in 0..4 {
            let (one, other) = (side & 1 != 0, side & 2 != 0);
            let high = match axis {
                0 => [false, one, other],
                1 => [one, false, other],
                _ => [one, other, false],
            };
            for piece in first..=last {
                let (position, _) = edge(bounds, axis, high, piece);
                let part = Part::Edge {
                    color: color.to_owned(),
                    bounds,
                    axis,
                    high,
                    piece,
                };
                add_near(position, part, eye, near);
            }
        }
    }
}

fn middle([x1, y1, z1, x2, y2, z2]: [i32; 6]) -> [f64; 3] {
    [(x1, x2), (y1, y2), (z1, z2)].map(|(low, high)| f64::from(low + high + 1) / 2.0)
}

/// The middle of a piece of an edge, and its length.
fn edge(bounds: [i32; 6], axis: usize, high: [bool; 3], piece: i32) -> ([f64; 3], f64) {
    let corner = |side: usize| {
        f64::from(if high[side] {
            bounds[side + 3] + 1
        } else {
            bounds[side]
        })
    };
    let mut position = [corner(0), corner(1), corner(2)];
    let length = (bounds[axis + 3] + 1 - bounds[axis] - piece * PIECE).min(PIECE);
    position[axis] += f64::from(piece * PIECE) + f64::from(length) / 2.0;
    (position, f64::from(length))
}

fn display(part: &Part, annotations: &[Annotation], id: EntityId) -> Result<Display, EncodeError> {
    match part {
        Part::Name {
            name,
            color,
            bounds,
        } => {
            let longest = (0..3).map(|axis| bounds[axis + 3] + 1 - bounds[axis]).max();
            // To read it from about as far as the region is wide.
            let size = (longest.unwrap_or(1) as f32 / 20.0).clamp(1.0, 10.0);
            words(id, middle(*bounds), name, color, size)
        }
        Part::Edge {
            color,
            bounds,
            axis,
            high,
            piece,
        } => {
            let (position, length) = edge(*bounds, *axis, *high, *piece);
            let mut scale = [THICKNESS; 3];
            // It reaches a bit further, so that edges close the corners.
            scale[*axis] = length as f32 + THICKNESS;
            bar(id, position, color, Quat::IDENTITY, scale)
        }
        Part::Change { at, color } => {
            let glass = match *color {
                "lime" => BlockState::LIME_STAINED_GLASS,
                "red" => BlockState::RED_STAINED_GLASS,
                _ => BlockState::YELLOW_STAINED_GLASS,
            };
            cuboid(id, center(*at), glass, color, Quat::IDENTITY, [1.025; 3])
        }
        Part::Corner { second, at } => {
            let (_, color) = CORNERS[usize::from(*second)];
            let block = Kind::from_name(&format!("minecraft:{color}_stained_glass"));
            let block = block.map_or(BlockState::GLASS, Kind::default_state);
            cuboid(id, center(*at), block, color, Quat::IDENTITY, [1.02; 3])
        }
        Part::CornerName { second, at } => {
            let (name, color) = CORNERS[usize::from(*second)];
            words(id, center(*at), name, color, 1.0)
        }
        Part::Annotation(index) => {
            let annotation = &annotations[*index];
            match &annotation.shape {
                Shape::Label { at, text: label } => words(id, *at, label, &annotation.color, 1.0),
                Shape::Line { from, to } => {
                    let way = Vec3::new(to[0] - from[0], to[1] - from[1], to[2] - from[2]);
                    let length = (way.x * way.x + way.y * way.y + way.z * way.z).sqrt();
                    let turn = if length > 0.0 {
                        Quat::looking_along(way)
                    } else {
                        Quat::IDENTITY
                    };
                    let position = [0, 1, 2].map(|axis| (from[axis] + to[axis]) / 2.0);
                    let scale = [THICKNESS, THICKNESS, length as f32 + THICKNESS];
                    bar(id, position, &annotation.color, turn, scale)
                }
            }
        }
    }
}

fn center(at: BlockPos) -> [f64; 3] {
    middle([at.x, at.y, at.z, at.x, at.y, at.z])
}

fn setup(display: &mut Display) {
    display.set_brightness(Some(FULL_BRIGHT));
    display.set_view_range(VIEW);
    display.body_mut().set_range(RANGE as u32 + PIECE as u32);
}

/// A glowing bar around `position`.
fn bar(
    id: EntityId,
    position: [f64; 3],
    color: &str,
    turn: Quat,
    scale: [f32; 3],
) -> Result<Display, EncodeError> {
    let block = Kind::from_name(&format!("minecraft:{color}_concrete"));
    let block = block.map_or(BlockState::WHITE_CONCRETE, Kind::default_state);
    cuboid(id, position, block, color, turn, scale)
}

/// A block that glows, stretched around `position`.
fn cuboid(
    id: EntityId,
    [x, y, z]: [f64; 3],
    block: BlockState,
    color: &str,
    turn: Quat,
    scale: [f32; 3],
) -> Result<Display, EncodeError> {
    let mut display = Display::block(id, Vec3::new(x, y, z), block);
    // A block turns around its corner, so the corner goes to where its middle ends up here.
    let corner = turn.rotate(scale.map(|side| -side / 2.0));
    let transform = Transform {
        translation: corner,
        left_rotation: turn,
        scale,
        ..Transform::IDENTITY
    };
    display.set_transform(transform, 0);
    display.set_glow_color(Some(rgb(color)));
    let metadata = &mut display.client_state_mut().metadata;
    metadata.set(meta::block_display::SHARED_FLAGS, SharedFlags::GLOWING)?;
    setup(&mut display);
    Ok(display)
}

/// A text around `position` that turns to the player and is seen through blocks.
fn words(
    id: EntityId,
    [x, y, z]: [f64; 3],
    text: &str,
    color: &str,
    size: f32,
) -> Result<Display, EncodeError> {
    let lines = text.lines().count().max(1) as f32;
    let text = text!("<{}>{text}", TextColor::hex(rgb(color)));
    let mut display = Display::text(id, Vec3::new(x, y, z), text)?;
    display.set_billboard(Billboard::Center);
    let transform = Transform {
        // It stands on its position, and a line is a quarter of a block high.
        translation: [0.0, -0.125 * lines * size, 0.0],
        scale: [size; 3],
        ..Transform::IDENTITY
    };
    display.set_transform(transform, 0);
    let metadata = &mut display.client_state_mut().metadata;
    // The longest name is wider than vanilla's 200 pixels.
    metadata.set(meta::text_display::LINE_WIDTH, 1000)?;
    metadata.set(meta::text_display::STYLE_FLAGS, SEE_THROUGH)?;
    setup(&mut display);
    Ok(display)
}

/// The colors of vanilla's dyes (`DyeColor.java`).
pub fn rgb(dye: &str) -> u32 {
    match dye {
        "orange" => 0xF9801D,
        "magenta" => 0xC74EBD,
        "light_blue" => 0x3AB3DA,
        "yellow" => 0xFED83D,
        "lime" => 0x80C71F,
        "pink" => 0xF38BAA,
        "gray" => 0x474F52,
        "light_gray" => 0x9D9D97,
        "cyan" => 0x169C9C,
        "purple" => 0x8932B8,
        "blue" => 0x3C44AA,
        "brown" => 0x835432,
        "green" => 0x5E7C16,
        "red" => 0xB02E26,
        "black" => 0x1D1D21,
        _ => 0xF9FFFE,
    }
}
