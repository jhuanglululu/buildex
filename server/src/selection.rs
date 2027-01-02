//! Cuboid operations keep the player's corner order, including when pos1 is above pos2.

use simc::data::{BlockPos, Direction};
use simc::world::{BlockBounds, ChunkStore};

use crate::edit::Selection;
use crate::world::World;

#[derive(Clone, Copy)]
pub enum Adjust {
    Expand,
    Contract,
    Shift,
    Outset,
    Inset,
}

impl Adjust {
    pub fn name(self) -> &'static str {
        match self {
            Self::Expand => "//expand",
            Self::Contract => "//contract",
            Self::Shift => "//shift",
            Self::Outset => "//outset",
            Self::Inset => "//inset",
        }
    }
}

pub fn corners(bounds: BlockBounds) -> [i32; 6] {
    let (a, b) = (bounds.min(), bounds.max());
    [a.x, a.y, a.z, b.x, b.y, b.z]
}

fn point([x, y, z]: [i32; 3]) -> BlockPos {
    BlockPos::new(x, y, z)
}

impl Selection {
    pub fn select(&mut self, [x, y, z, u, v, w]: [i32; 6]) {
        self.corners = [Some(BlockPos::new(x, y, z)), Some(BlockPos::new(u, v, w))];
    }

    pub fn region(
        &mut self,
        world: &World,
        branch: &str,
        regions: &crate::regions::Regions,
        name: &str,
    ) -> Result<(), String> {
        let available = regions.list(world);
        let find = |key: &str| available.iter().find(|r| r.name == key).map(|r| r.bounds);
        let local = |branch: &str| find(&format!("{name}+{branch}"));
        let parent = world
            .worktrees
            .get(branch)
            .and_then(|tree| tree.scratch_of.as_deref());
        let bounds = local(branch)
            .or_else(|| parent.and_then(local))
            .or_else(|| find(name))
            .ok_or_else(|| format!("No region {name}"))?;
        self.select(bounds);
        Ok(())
    }

    pub fn adjust(
        &mut self,
        op: Adjust,
        args: &str,
        facing: Direction,
        world: &World,
    ) -> Result<(), String> {
        let [Some(a), Some(b)] = self.corners else {
            return Err("Select a box first".into());
        };
        let mut low = [a.x.min(b.x), a.y.min(b.y), a.z.min(b.z)];
        let mut high = [a.x.max(b.x), a.y.max(b.y), a.z.max(b.z)];
        let height = world.main.height();
        let amount = |s: &str| {
            s.parse::<i32>()
                .ok()
                .filter(|n| (0..=60_000_000).contains(n))
                .ok_or("Expected a distance from 0 to 60000000")
        };
        let words: Vec<_> = args.split_whitespace().collect();
        match op {
            Adjust::Expand if words == ["vert"] => {
                low[1] = height.min_y();
                high[1] = height.max_y();
            }
            Adjust::Outset | Adjust::Inset => {
                let (axes, n) = match words.as_slice() {
                    [n] => ("", amount(n)?),
                    [flag @ ("-h" | "-v"), n] => (*flag, amount(n)?),
                    _ => return Err(format!("{} [-h|-v] <amount>", op.name())),
                };
                let distance = if matches!(op, Adjust::Inset) { -n } else { n };
                for i in 0..3 {
                    if (i == 1 && axes != "-h") || (i != 1 && axes != "-v") {
                        low[i] -= distance;
                        high[i] += distance;
                    }
                }
            }
            _ => {
                let (n, rest) = words.split_first().ok_or("Give a distance")?;
                let n = amount(n)?;
                let (reverse, dir) = match rest {
                    [] => (0, facing),
                    [d] if Direction::from_name(d).is_some() => {
                        (0, Direction::from_name(d).unwrap())
                    }
                    [r] if !matches!(op, Adjust::Shift) => (amount(r)?, facing),
                    [r, d] if !matches!(op, Adjust::Shift) => (
                        amount(r)?,
                        Direction::from_name(d).ok_or("Unknown direction")?,
                    ),
                    _ => return Err("Expected a distance and a direction".into()),
                };
                let step = BlockPos::default().relative(dir);
                for (i, sign) in [step.x, step.y, step.z].into_iter().enumerate() {
                    if sign == 0 {
                        continue;
                    }
                    let (forward, backward) = if sign > 0 { (n, reverse) } else { (reverse, n) };
                    let (left, right) = match op {
                        Adjust::Expand => (-backward, forward),
                        Adjust::Contract => (forward, -backward),
                        Adjust::Shift => (sign * n, sign * n),
                        _ => unreachable!(),
                    };
                    low[i] += left;
                    high[i] += right;
                }
            }
        }
        if low.iter().zip(high).any(|(l, h)| *l > h) {
            return Err("That would empty the selection".into());
        }
        if !matches!(op, Adjust::Shift) {
            low[1] = low[1].max(height.min_y());
            high[1] = high[1].min(height.max_y());
        }
        if low[1] < height.min_y()
            || high[1] > height.max_y()
            || [low, high]
                .into_iter()
                .any(|p| !crate::flat::chunks().contains(point(p).chunk()))
        {
            return Err("That is outside the world".into());
        }
        for (i, reversed) in [a.x > b.x, a.y > b.y, a.z > b.z].into_iter().enumerate() {
            if reversed {
                std::mem::swap(&mut low[i], &mut high[i]);
            }
        }
        self.corners = [Some(point(low)), Some(point(high))];
        Ok(())
    }
}
