# Terrain and other large shapes

Build land as a numpy array, look at the numbers, and place it in one call. numpy is part of the `buildex` environment.

## Arrays

| Signature | Behavior |
| --- | --- |
| `place_array(cells, palette, at=(0, 0, 0)) -> int` | `cells[x, y, z]` is an index into `palette`, a list of `Block`s or state strings; `cells[0, 0, 0]` goes to `at`. `None` in the palette leaves the world as it is. Returns the number placed. |
| `get_array(box) -> (cells, palette)` | The blocks of a `Box` in the same form, with `cells[0, 0, 0]` at `box.min`. `palette` is a list of `Block`s. |

- A cell that already holds its block is not placed and does not count toward the limit of 2,000,000 placements. Change the shape, run the whole script again, and only the difference is written. A shape with more than 2,000,000 changed cells takes several runs: place a slice in each.
- `get_array` has no limit of positions. The commit does not check that what it read is still there, as it does for `get_blocks`.
- Both follow `offset`, turned ones too. `region`, `mask`, `update` and the copy contexts apply to `place_array`, but masks and `update` see one position at a time and are slow over millions.

## noise

`noise.value`, `noise.perlin` and `noise.simplex` take two or three coordinates and give smooth numbers from about -1 to 1. `noise.voronoi` divides the land into cells. The coordinates are numbers or arrays that broadcast together, so `np.ogrid` axes are enough.

| Argument | Meaning |
| --- | --- |
| `scale` | Size in blocks of the largest shapes. Required. |
| `octaves` | With more than 1, each octave adds shapes half as large and half as strong (fBm). 4 to 6 look like land. Not for `voronoi`. |
| `fractal` | `"fbm"`, or `"ridged"` for sharp crests. |
| `seed` | The same seed and positions give the same numbers. Use another seed for each use. |
| `value` | `voronoi` only: `"cell"` (a number per cell, for plates, fields and patches), `"edge"` (0 at the border between cells, for cracks, paths and columns) or `"center"` (0 at the cell's point). |

- Use `simplex` for land. `value` and `perlin` show their grid on large flat areas.
- To bend straight or round shapes, add noise to the coordinates of another call: `noise.voronoi(x + 12 * noise.simplex(x, z, scale=60, seed=8), z + 12 * noise.simplex(x, z, scale=60, seed=9), scale=80)`.
- To stretch a shape, divide one coordinate: `noise.simplex(x, y * 4, z, scale=40)` gives flat layers.

## An island

```python
"""An island with layered cliffs. Usage: buildex run island.py --origin X SEA Z"""
import numpy as np
from buildex import noise, place_array

SIZE, DEPTH, TOP = 96, 8, 40
x, y, z = np.ogrid[:SIZE, :TOP, :SIZE]
fx, fz = x[:, 0], z[0]                                  # the same axes without y

# Height of the ground above the sea at every column.
away = np.hypot(fx - SIZE / 2, fz - SIZE / 2) / (SIZE / 2)
away = away + 0.15 * noise.simplex(fx, fz, scale=30, octaves=3, seed=1)
height = 26 * np.clip(1.1 - away, 0, 1) ** 0.6 + 6 * noise.simplex(fx, fz, scale=50, octaves=5, seed=2)
height = np.where(away < 1.05, height, -99) + DEPTH

# Rock layers: a palette from dark to light, chosen by height and pushed around by noise.
ROCK = ["deepslate", "tuff", "andesite", "stone", "diorite", "calcite"]
palette = ["air", *ROCK, "grass_block", "dirt"]
layer = y / 5 + 0.8 * noise.simplex(x, y * 3, z, scale=40, octaves=2, seed=3)
rock = 1 + np.clip(layer, 0, len(ROCK) - 1).astype(int)

below = np.floor(height)[:, None, :] - y                # how deep each cell is under the ground
steep = np.hypot(*np.gradient(height))[:, None, :] > 1.6
cells = np.where(below < 0, 0, rock)
cells[(below == 0) & ~steep & (y > DEPTH)] = palette.index("grass_block")
cells[(below > 0) & (below < 3) & ~steep & (y > DEPTH)] = palette.index("dirt")

print("highest", int(height.max()) - DEPTH, " land columns", int((height > DEPTH).sum()))
place_array(cells, palette, at=(0, -DEPTH, 0))
```

The choices in it are examples. Decide the shape and the materials yourself, picture the result, and change the numbers. What usually makes land look made by hand:

- Shapes of several sizes, and calm areas between busy ones.
- Materials that follow the shape: another block where it is steep, at the waterline, or facing away from the light. Choose blocks that are close in color, ordered from dark to light, and let broad noise move the borders. Picking a random block for each cell looks like static.
- Whole layers of a single block, thin and uneven, for rock strata.

## Looking at the numbers

```python
cells, palette = get_array(Box(0, -8, 0, 95, 31, 95))
solid = ~np.isin(cells, [i for i, block in enumerate(palette) if block.is_air or block.is_("water")])
ground = np.where(solid.any(1), solid.shape[1] - 1 - solid[:, ::-1].argmax(1), -1)      # highest solid cell of each column
print(ground[::8, ::8])                                                # a coarse height map
step = np.abs(np.diff(ground, axis=0)).max()                           # the largest step from west to east
```
