# Writing Buildex scripts

The names every script uses. Docstrings carry the same rules: `help(buildex.Box)` works in the `buildex` environment.

```python
from buildex import (get_block, get_blocks, place_block, place_blocks, fill, world_height, worktree_diff,
                     Block, Box, Volume, offset, region, mask, batch,
                     mirror, symmetry, repeat, update, shifted, rotated, mirrored,
                     place_array, get_array,
                     catalog, directions, regions, schematics, layout, noise, save_region, save_layout)
```

Other files: [layout.md](layout.md), [terrain.md](terrain.md) (`place_array`, `get_array`, `noise`), [data-blocks.md](data-blocks.md) (`Banner`, `Head`, `Shelf`, `Bookshelf`, `Sign`), [catalog.md](catalog.md), [schematics.md](schematics.md), [errors.md](errors.md).

## How a script runs

- Coordinates are integers relative to `--origin`. Any integer type works, numpy's too; floats raise `TypeError`.
- Placements are staged in memory and sent as one checkpoint when the script ends without an exception. Nothing appears in the world while the script runs.
- The script runs as `__main__` inside the `buildex` process: `argparse` works, modules next to the script can be imported, and only packages installed in the `buildex` environment are available (numpy and the standard library).
- The working directory is the shell's, not the script's.
- Reads go to the branch the run is on. On a worktree, cells it changed read as its blocks and other cells as live `main`.
- The commit checks every cell the script read. If one changed since, nothing is committed (`error world_changed`); run the script again.

## Reviewing a simc worktree

`worktree_diff("scratch-wall")` returns a list of dictionaries. Each has local `x`, `y`, `z` and two `Block` values, `before` and `after`, including orientation and block data in the current frame. Ordinary worktrees compare with live main. Scratches compare with their source and skip unchanged copies. The comparison includes player edits. It reads the live server in pages and excludes staged placements. For a large build, check `buildex worktree diff NAME` for the total first.

```python
for change in worktree_diff("scratch-wall"):
    print(change["x"], change["y"], change["z"], change["before"], change["after"])
```

## Reading and placing

Use [catalog variants](catalog.md#material-and-shape) to swap materials without losing a stair's orientation or a slab's position. `catalog.variant_like("stone", get_block(x, y, z))` returns a placeable `Block` or `None`.

A record is a dict `{"x": int, "y": int, "z": int, "state": str}`, with a `"data"` key for the five kinds of block that carry data.

| Signature | Behaviour |
| --- | --- |
| `get_block(x, y, z) -> Block` | The block at a position. Sees this run's earlier placements, except inside a `batch`. |
| `get_blocks(positions) -> list[dict]` | Records for an iterable of `(x, y, z)`, in input order. Fetches in bulk; use it for many reads. |
| `place_block(x, y, z, block) -> int` | Stages a `Block` or state string. Returns the number of positions placed, counting copies from copy contexts; 0 when a region or mask skipped it. The last placement at a position wins. |
| `place_blocks(records) -> int` | Stages an iterable of records. |
| `fill(where, block) -> int` | Stages one block at every position of a `Volume`, or of an iterable of positions or records. A `Volume` is filled where it was made, whatever offsets are active. |
| `world_height() -> (low, high)` | The lowest and highest y of the world, inclusive, in the current frame. A position outside it raises `ValueError`; clamp with this to read down to the world floor. |

```python
records = get_blocks(Box(0, 0, 0, 4, 3, 4))      # copy a box 10 blocks east
place_blocks(shifted(records, 10, 0, 0))
```

## Block

`Block` is a `str` subclass: the canonical state with every property filled in and sorted. `Block("oak_stairs", facing="east")` is `"minecraft:oak_stairs[facing=east,half=bottom,shape=straight,waterlogged=false]"`.

| Member | Result |
| --- | --- |
| `Block(id, **props)` | The `minecraft:` prefix is optional. Values may be `str`, `int` or `bool`. |
| `Block.parse(state)` | From `"oak_stairs[facing=west]"`, filling defaults. |
| `.id`, `.name` | `"minecraft:oak_stairs"`, `"oak_stairs"` |
| `.props` | Dict of property strings (a copy). |
| `.tags` | `frozenset` such as `{"minecraft:stairs", "minecraft:wooden_stairs"}`. |
| `.is_air`, `.is_(id)` | Air test (cave and void air too); id test ignoring properties. |
| `.set(**props)` | A copy with properties changed. |
| `.rotated(turns)` | Directional properties rotated by 90° clockwise steps seen from above. |
| `.mirrored(axis)` | Directional properties mirrored across the plane perpendicular to `"x"` or `"z"`. |
| `.record(x, y, z)` | The record dict. |
| `.whole(x, y, z)` | The records of every part of a door, a bed or a tall plant, as a list. The position is the lower half, or the foot of the bed; `facing` leads to its head. For any other block, its one record. |

- Stairs `facing` is the direction the stair rises toward: its full-height back is on that side.
- `Block("light", level=15)` is an invisible block that gives light (0 to 15). Use it to brighten a cave or an overhang where a lamp would look out of place.
- A door, bed or tall plant takes two blocks. `place_blocks(Block("oak_door", facing="south").whole(x, y, z))` places both; `place_block` places the one half it is given.
- `update()` does not set door `hinge`; give the two doors of a double door opposite hinges.
- Chests, barrels, pots and other block entities read as plain blocks and are placed empty. Only the five kinds in [data-blocks.md](data-blocks.md) keep their data when read and placed again.

## Box

`Box(x1, y1, z1, x2, y2, z2)`: an inclusive box from any two corners. Creating one reads and places nothing. A `Box` is a `Volume`, so everything in the next section works on it.

| Member | Result |
| --- | --- |
| `Box.from_corners(a, b)`, `Box.around(positions)` | From two corners; the smallest box holding positions or records. |
| `.min`, `.max`, `.size`, `.center` | Corner tuples; `(dx, dy, dz)` block counts; float centre. `len(b)` is the number of positions. |
| `.contains(x, y, z)`, `.contains(volume)`, `.overlaps(other)` | Tests. |
| `.bounding(other_box)` | Smallest box holding both. |
| `.positions()`, `iter(b)` | Every `(x, y, z)`. |
| `.blocks()` | Records of every position. |
| `.shifted(dx, dy, dz)` | Moved box. |
| `.expanded(n)`, `.expanded(x, y, z)`, `.expanded(north=, south=, east=, west=, up=, down=)` | Grown on every side, per axis on both sides, or per named side. Negative shrinks; shrinking to nothing gives the empty `Volume`. |
| `.rotated(turns, around=(0, 0))`, `.mirrored(axis, at=0)` | As the record helpers below. |
| `.layer(y)`, `.layers()`, `.column(x, z)` | One-block-thick horizontal slice; every slice bottom to top; a full-height column. |
| `.face(side)`, `.faces()` | The one-block-thick slab on `north`, `east`, `south`, `west`, `up` or `down`; a dict of all six. |
| `.walls()`, `.floor()`, `.ceiling()` | The four vertical faces (corner columns appear in two walls); `face("down")`; `face("up")`. |
| `.anchor(name)` | An integer position: `min`, `max`, `center`, `bottom-center`, `top-center`, `north-center`, `east-center`, `south-center`, `west-center`. Middles of even lengths round toward min. |

**Frames.** A box (and any volume) records the frame it was made in, the run's origin plus the offsets active at that moment, and keeps naming the same world positions afterwards. `region(b)` and `b.blocks()` therefore act on the same world box inside any later `offset`. Coordinates taken out of a box (`.min`, `.anchor()`, `.positions()`) are plain numbers in the box's frame: pass them to `place_block` in that frame, not inside another `offset`.

```python
kitchen = Box(10, 1, 5, 15, 4, 9)
with offset(*kitchen.min):                 # (0, 0, 0) is now the kitchen's corner
    with region(kitchen):                  # still the box at (10, 1, 5)..(15, 4, 9) of the outer frame
        place_block(0, 0, 0, "stone")      # the kitchen's corner: accepted
    assert Box(0, 0, 0, 5, 3, 4) == kitchen
```

## Volume

A `Volume` is any set of positions, including none. It is stored as boxes, so operations stay cheap on large volumes.

```python
room = Box(0, 0, 0, 8, 4, 6)
door = Box(4, 1, 6, 4, 2, 6)

shell = room - room.expanded(-1)                 # walls, floor and ceiling
fill(shell - door, "stone_bricks")
left, right = (room.face("south") - door.expanded(0, 9, 0)).boxes   # the wall either side of the door

footprint = room | Box(9, 0, 2, 14, 4, 6)        # an L
with region(footprint):                          # placements outside the L raise RegionError
    fill(footprint.layer(0), "oak_planks")
```

- `a | b`, `a & b`, `a - b`, `a ^ b`, or `.union(*others)`, `.intersection(*others)`, `.difference(*others)`.
- `p in a` takes a position tuple or a record. For a whole volume use `a.contains(volume)`.
- A result that is exactly one box is a `Box`; any other result, including the empty one, is a plain `Volume`. The empty `Volume` is falsy: `if not room & other:`.
- Two volumes are equal when they name the same world positions, however they were built.
- `Volume(*parts)` is the union of volumes; `Volume()` is empty.
- `.boxes`: disjoint boxes that cover the volume. `.bounds`: the smallest `Box` holding it, `None` when empty.
- Also on any volume: `len`, `.contains`, `.overlaps`, `.positions()`, `.blocks()`, `.shifted`, `.rotated`, `.mirrored`, `.expanded`, `.layer(y)`, `.layers()`.
- Only a `Box` has `min`, `max`, `size`, `center`, `face`, `faces`, `walls`, `floor`, `ceiling`, `column`, `anchor`, `bounding`. On a plain `Volume` go through `.bounds` or `.boxes`.

## directions

`directions` answers for the six side names used everywhere (`north`, `east`, `south`, `west`, `up`, `down`):

- `directions.opposite("north")` is `"south"`; `directions.left("north")` is `"west"` and `directions.right("north")` is `"east"`, as for someone who faces north. `up` and `down` have no left or right.
- `directions.step("north", 2)` is `(0, 0, -2)`.

## Contexts: offset, region, mask, batch

All are used with `with` and nest.

- `offset(x, y, z, turns=0)`: shifts the frame for every read, placement, box creation and mask inside. Nested offsets add up. `turns` also turns the frame, by quarter turns clockwise seen from above, about its new `(0, 0, 0)`: inside `turns=1`, north is the outer east. Positions and block states turn together, so write a piece once, facing north, and place it facing any side:

  ```python
  def chair():                      # faces north
      place_block(0, 0, 0, Block("oak_stairs", facing="south"))
      place_block(-1, 0, 0, Block("oak_wall_sign", facing="west"))

  for turns, (x, z) in enumerate([(5, 7), (3, 5), (5, 3), (7, 5)]):
      with offset(x, 1, z, turns=turns):
          chair()
  ```

  ```python
  for x in (2, 6, 10):
      with offset(x, 2, 0):
          window()                  # draws a window at its own (0, 0, 0)
  ```

- `region(x1, y1, z1, x2, y2, z2, violation="error")` or `region(volume, violation="error")`: placements outside raise `RegionError`, or with `violation="skip"` are skipped and not counted. Reads are not restricted. Six integers are a box in the current frame. A region opened outside a copy context bounds the original and every copy; one opened inside bounds only the original.
- `mask(where, violation="skip")`: a placement is made only when `where(x, y, z, current)` is true, where `current` is the `Block` there now, including this run's earlier placements. `violation="error"` raises `MaskError` instead of skipping.

  ```python
  with mask(lambda x, y, z, current: current.is_air):                  # never overwrite anything
      place_blocks(records)
  with mask(lambda x, y, z, current: "minecraft:logs" in current.tags):   # only replace logs
      ...
  ```

- `batch()`: freezes what reads see at entry. Placements inside are applied together at exit, and reads and masks inside do not see them. Use it when a pass must read the state from before the pass ("add moss where the neighbours were stone").

## Copy contexts: mirror, symmetry, repeat

Inside these, every placement is also placed at transformed positions with transformed states. They nest: a `mirror` inside a `symmetry(4)` gives 8 placements per call.

| Signature | Behaviour |
| --- | --- |
| `mirror(axis="x", at=0)` | Also places the reflection across the plane `axis=at` (`"x"` or `"z"`). With `at=10`, x 8 is copied to x 12. With `at=0.5`, x 0 and x 1 swap. |
| `symmetry(turns=4, around=(0, 0))` | Also places rotated copies about the vertical axis through `around` `(x, z)`. `turns` is 2 (one copy at 180°) or 4 (three copies at 90° steps). |
| `repeat(count, dx, dy, dz)` | `count` copies in total including the original, at `k * (dx, dy, dz)`. |

`at` and `around` are integers or halves (`n.5`). A half puts the plane or centre on a block boundary: `around=(0.5, 0.5)` turns a 2 × 2 centre onto itself. For a quarter turn the two `around` coordinates must both be integers or both be halves.

```python
with symmetry(4, around=(0.5, 0.5)):      # four identical corners
    place_block(5, 0, 5, Block("oak_stairs", facing="north"))
with repeat(5, 4, 0, 0):                  # five pillars 4 blocks apart
    place_blocks(Block("stone_bricks").record(0, y, 0) for y in range(6))
```

## update

`update(*families, existing=True)`: inside it, each placement takes its connection properties from its neighbours, and neighbouring blocks of an enabled family are rewritten to match, following vanilla placement rules.

- Default families (`update.DEFAULT`): `stairs` (sets `shape`), `fences`, `panes`, `bars` (the four side booleans), `walls` (sides and `up`), `gates` (`in_wall`).
- Naming families replaces the defaults: `update("fences")`. To add: `update(*update.DEFAULT, "chests")`.
- Optional families: `chests` (pairs same-facing chests into doubles), `mushrooms`, `snowy` (grass, podzol, mycelium under snow), `vines` (head and body of vines and kelp).
- `existing=False` never rewrites blocks this run did not place.
- In a `region` or `mask`, a rewrite of a block the world already had is skipped silently when the region or mask rejects it.

```python
with update():
    place_block(0, 0, 0, Block("oak_stairs", facing="north"))
    place_block(1, 0, 0, Block("oak_stairs", facing="west"))   # becomes shape=outer_right
    for x in range(10):
        place_block(x, 1, 3, "oak_fence")                       # each fence connects to the next
```

## Record helpers: shifted, rotated, mirrored

Pure functions over lists of records. They return new records, moving positions and states together, and place nothing.

| Signature | Behaviour |
| --- | --- |
| `shifted(blocks, dx, dy, dz)` | Moves every record. |
| `rotated(blocks, turns, around=(0, 0, 0))` | 90° clockwise steps seen from above, about the vertical axis through `around` `(x, y, z)` or `(x, z)`. `(1, 0, 0)` facing north becomes `(0, 0, 1)` facing east after one turn. |
| `mirrored(blocks, axis, at=0)` | Reflects across the plane `axis=at`. |

`around` and `at` follow the integer-or-half rule above.

## regions and catalog

- `regions.get(name) -> Box`: a named region of the world (`buildex region put`, or `/region put` in game), in the current frame. `regions.list(tag=None)` gives `NamedRegion(name, description, box, tags, color)` for each, or for those with one tag: `regions.list("from_player")`. Both show the world as it was when the run started, and the regions as the run's branch has them: on the worktree `other`, `gate` is the one a script saved there, if any, and otherwise that of `main`. `regions.get("gate+other")` works on every branch.

  ```python
  yard = regions.get("yard")
  with region(yard):
      place_block(*yard.anchor("bottom-center"), "lantern")
  ```

- `save_region(box, name, *, tags=(), color=None, description=None)` keeps a `Box` as a region that players see. `save_layout(plan, *, depth=None, tags=(), color=None)` keeps every named part of a solved plan, named by its path with dots; see [layout.md](layout.md).
  - Regions are sent when the script ends without an exception, and replace those of its last run on the same branch. Only what is saved becomes a region. `run --preview` saves them without committing blocks and `run --no-regions` commits without them.
  - A plain `Volume` is refused: pass `volume.bounds` or one of `volume.boxes`.
  - Saving a name twice in one run, or a name that belongs to a player, the CLI or another script, raises `RegionError`. On a worktree that goes for the names of `main` too.
  - Name and tag rules are in [cli.md](cli.md) under "region".

- `catalog.query(name=None, *, tags=(), properties=None, color=None, face="all", limit=20)` lists blocks of the server: `[e["id"] for e in catalog.query("stair", tags="wooden_stairs")]`. See [catalog.md](catalog.md).

## Limits

2,000,000 unique placed positions and 2,000,000 unique read positions per run. `place_array` does not count cells that hold their block already, and `get_array` has no limit.
