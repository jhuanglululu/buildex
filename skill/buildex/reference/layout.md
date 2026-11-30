# Buildex Python API reference

Every public name of the `buildex` package, with its exact signature.

## Contents

- [How a script runs](#how-a-script-runs)
- [Reading and placing](#reading-and-placing)
- [Block](#block)
- [Blocks with data: Banner, Head, Shelf, Bookshelf, Sign](#blocks-with-data-banner-head-shelf-bookshelf-sign)
- [Box](#box)
- [Volume](#volume)
- [Contexts: offset, region, mask, batch](#contexts-offset-region-mask-batch)
- [Copy contexts: mirror, symmetry, repeat](#copy-contexts-mirror-symmetry-repeat)
- [update](#update)
- [Record helpers: shifted, rotated, mirrored](#record-helpers-shifted-rotated-mirrored)
- [catalog](#catalog)
- [regions](#regions)
- [schematics](#schematics)
- [layout](#layout)
- [Errors](#errors)
- [Limits](#limits)

```python
from buildex import (get_block, get_blocks, place_block, place_blocks, world_height,
                     Block, Banner, Head, Shelf, Bookshelf, Sign, Box, Volume,
                     offset, region, mask, batch, mirror, symmetry, repeat, update,
                     shifted, rotated, mirrored, catalog, regions, schematics, layout,
                     BuildexError, BlockError, RegionError, MaskError, LimitError, FileError,
                     PluginError, LayoutError)
from buildex.layout import Part, Row, inside, level, centered, touching
```

## How a script runs

A script is an ordinary Python file run with `buildex run SCRIPT --origin X Y Z [--worktree NAME] [-- ARGS...]`.

- Coordinates in a script are integers relative to `--origin`: `(0, 0, 0)` is the origin. `y` is up, north is `-z`, east is `+x`. Non-`int` coordinates (floats, numpy integers) raise `TypeError`; convert with `int()`.
- Placements are staged in memory and sent to the plugin as one checkpoint when the script ends without an exception. Nothing appears in the world while the script runs. An uncaught exception commits nothing.
- The script runs as `__main__` inside the `buildex` process. `sys.argv` is `[script, *ARGS]`, so `argparse` works. The script's folder is on `sys.path`, so it can import helper modules next to it. Only packages installed in the `buildex` environment can be imported (by default just the standard library and `websockets`).
- The working directory is the shell's directory, not the script's. Relative paths (for `schematics`) are relative to it.
- Reads go to the branch the run is on: on a worktree, cells the worktree changed read as the worktree's blocks, and other cells read as live `main`.
- The commit checks every cell the script read. If one changed since it was read, nothing is committed (`error world_changed`) and the script can be run again.
- Outside `buildex run` (for example `python script.py`), any world access raises `BuildexError("No world is connected. Run this script with `buildex run SCRIPT --origin X Y Z`.")`, and `Block` does not validate ids or fill default properties.

A complete script:

```python
"""A hollow stone tower with an oak stair on top. Usage: tower.py [--height N]"""
import argparse
from buildex import Box, Block, place_block, place_blocks, region, update

parser = argparse.ArgumentParser()
parser.add_argument("--height", type=int, default=4)
height = parser.parse_args().height

base = Box(0, 0, 0, 2, height - 1, 2)
with region(base.expanded(0, 1, 0)):          # refuse placements outside the plan
    for wall in base.walls():
        place_blocks(Block("stone").record(x, y, z) for x, y, z in wall)
    with update():                             # stair shapes follow their neighbours
        place_block(1, height, 1, Block("oak_stairs", facing="north"))
```

```
$ buildex run tower.py --origin 100 0 100 -- --height 3
main cp-1  placed 25  replaced 0  box 100 0 100 .. 102 3 102
palette  stone 24  oak_stairs 1
```

## Reading and placing

A record is a dict `{"x": int, "y": int, "z": int, "state": str}` with an optional `"data"` key for the five kinds of block that carry data.

| Signature | Behaviour |
| --- | --- |
| `get_block(x, y, z) -> Block` | The block at a position. Sees this run's earlier placements, except inside a `batch`. |
| `get_blocks(positions) -> list[dict]` | Records for an iterable of `(x, y, z)`, in input order. Fetches sections in bulk; use it for many reads. |
| `place_block(x, y, z, block) -> int` | Stages a `Block` or state string. Returns the number of positions placed, counting copies from copy contexts; 0 when a region or mask skipped it. The last placement at a position wins. |
| `place_blocks(records) -> int` | Stages an iterable of records. Returns the number of positions placed. |
| `world_height() -> (int, int)` | The lowest and highest y of the world, inclusive, in the current frame. With origin y 64 in a -64..319 world: `(-128, 255)`. |

```python
from buildex import get_blocks, place_blocks, shifted, Box

# Copy a 5x4x5 box 10 blocks east. Chests lose their contents (see Block data).
records = get_blocks(Box(0, 0, 0, 4, 3, 4))
place_blocks(shifted(records, 10, 0, 0))
```

Positions outside the world height raise `ValueError("Block y outside world height -64..319: (0, 0, 0)")` (the position shown is local). To read down to the world floor, clamp with `world_height()`:

```python
low, high = world_height()
column = get_blocks((0, y, 0) for y in range(max(low, -40), 1))
```

## Block

`Block` is a subclass of `str`: the canonical block state, with every property filled in and sorted. It compares equal to the state string.

| Signature | Behaviour |
| --- | --- |
| `Block(id, **props)` | `Block("oak_stairs", facing="east")` is `"minecraft:oak_stairs[facing=east,half=bottom,shape=straight,waterlogged=false]"`. The `minecraft:` prefix is optional; other namespaces raise `BlockError`. Values may be `str`, `int` or `bool`. Unknown ids, properties and values raise `BlockError` naming the valid choices. |
| `Block.parse(state, data=None, validate=True)` | Parses `"oak_stairs[facing=west]"` into a `Block`, filling defaults. Returns a `Banner`, `Head`, `Shelf`, `Bookshelf` or `Sign` for those ids. |
| `.id` | `"minecraft:oak_stairs"` |
| `.name` | `"oak_stairs"` |
| `.props` | `{"facing": "east", "half": "bottom", ...}` (a copy; values are strings) |
| `.data` | Block-entity data as a dict for the five data kinds, else `None`. |
| `.tags` | `frozenset` of block tags, for example `{"minecraft:stairs", "minecraft:wooden_stairs", ...}`. |
| `.is_air` | True for air, cave air and void air. |
| `.is_(id)` | `block.is_("oak_stairs")` compares the id, ignoring properties. |
| `.set(**props) -> Block` | A copy with properties changed, validated. |
| `.rotated(turns) -> Block` | Rotates directional properties (`facing`, `axis`, `rotation`, rail `shape`, the four side connections) by 90° clockwise steps seen from above. |
| `.mirrored(axis) -> Block` | Mirrors directional properties across the plane perpendicular to `"x"` or `"z"` (`facing`, `rotation`, stair and rail `shape`, door `hinge`, chest `type`, side connections, shelf slot order). |
| `.record(x, y, z) -> dict` | `{"x", "y", "z", "state", "data"?}` |

Errors look like this:

```
BlockError: Unknown block id: minecraft:granit
BlockError: stone has no property axis; properties: none
BlockError: oak_stairs has no facing=up; valid: east, north, south, west
BlockError: Only minecraft: block ids are supported: modded:thing
```

Stairs `facing` is the direction the stair rises toward: its full-height back is on that side. `update()` does not set door `hinge`; give the two doors of a double door opposite hinges.

### Block data

Scripts can write block-entity data for five kinds only: banners, heads, shelves, chiseled bookshelves and signs. Reading a block of one of those kinds returns its data, and placing it again places an exact copy (a sign's text as plain text, see Sign). Every other block entity (chests, barrels, pots, spawners and the rest) reads as a plain block: placing it writes the block with no contents and no sherds. Copying a room with `get_blocks` and `place_blocks` therefore empties its chests in the copy.

## Blocks with data: Banner, Head, Shelf, Bookshelf, Sign

All five are `Block` subclasses and can be passed to `place_block` and stored in records.

### Banner

`Banner(color, patterns=(), wall=False, facing="north", rotation=0)`

- `color`: one of the 16 dye colors `white orange magenta light_blue yellow lime pink gray light_gray cyan purple blue brown green red black`.
- `patterns`: up to 16 `(pattern, color)` pairs, bottom layer first. Pattern names are checked against the server's list (`"stripe_top"` or `"minecraft:stripe_top"`).
- A standing banner (`wall=False`) uses `rotation` 0 to 15 (0 faces south, 4 west, 8 north, 12 east). A wall banner uses `facing`.
- Read back: `.color`, `.patterns` (list of tuples), `.wall`, `.data` (`{"patterns": [["minecraft:stripe_top", "white"], ...]}`).

```python
place_block(0, 2, 0, Banner("red", [("stripe_top", "white"), ("border", "black")],
                            wall=True, facing="south"))
```

### Head

`Head(kind="player", texture=None, player=None, wall=False, facing="north", rotation=0)`

- `kind`: `player`, `zombie`, `skeleton`, `wither_skeleton`, `creeper`, `dragon` or `piglin`.
- Player heads only: `texture` is the base64 `textures` profile value (at most 4096 characters); `player` is a player name (1 to 16 characters). Other kinds raise `BlockError` when given either.
- `wall=True` gives the wall variant with `facing`; otherwise `rotation` 0 to 15.
- Read back: `.kind`, `.texture`, `.player`, `.wall`.
- In pictures, a player head given a `texture` is drawn with that skin (`buildex picture` downloads it from textures.minecraft.net). The renderer draws skins only from texture data: a head whose data holds only a `player` name and no texture is drawn with the default skin.

```python
place_block(0, 1, 0, Head("player", player="Notch", rotation=8))
place_block(1, 1, 0, Head("creeper", wall=True, facing="east"))
```

### Shelf

`Shelf(wood="oak", items=(), align_items_to_bottom=False, **props)`

- `wood`: the wood type (`"spruce"`) or the full id (`"spruce_shelf"`). `props` are block properties such as `facing="east"`.
- `items`: up to 3 slots (slot 0, 1, 2). Each is an item id string, a dict `{"id": str, "count": 1..99, "components": {...}}`, or `None` for an empty slot.
- `components` may hold only these visual item components: `profile`, `dyed_color`, `enchantment_glint_override`, `item_model`, `banner_patterns`, `base_color`, `pot_decorations` (`{"back"|"left"|"right"|"front": item id or {"id", "count"}}`). Others raise `BlockError`.
- Read back: `.items` (three entries, `None` for empty).

```python
place_block(0, 1, 0, Shelf("spruce", facing="east", items=[
    "lantern", None,
    {"id": "leather_helmet", "components": {"dyed_color": 16711680}}]))
```

### Bookshelf

`Bookshelf(items=(), last_interacted_slot=-1, **props)`

- A chiseled bookshelf. `items`: up to 6 slots (0 to 2 the top row, 3 to 5 the bottom row), each a book id (`book`, `written_book`, `writable_book`, `enchanted_book`, `knowledge_book`) or `None`. Count is always 1. Other items raise `BlockError("Chiseled bookshelf slots require books")`.
- The `slot_N_occupied` properties are set from `items`.
- `last_interacted_slot`: -1 to 5.

```python
place_block(0, 1, 0, Bookshelf(items=["book", None, "enchanted_book"], facing="west"))
```

### Sign

`Sign(wood="oak", front=(), back=(), wall=False, hanging=False, facing="north", rotation=0, color="black", glowing=False, back_color=None, back_glowing=None, waxed=False)`

- The kind: a standing sign by default, with `rotation` 0 to 15 (0 faces south, 4 west, 8 north, 12 east; the front text faces that way). `wall=True` gives a wall sign with `facing`, the direction its front faces. `hanging=True` gives a hanging sign hung from the block above, with `rotation`; `hanging=True, wall=True` gives a wall hanging sign with `facing`.
- `wood`: the wood type, such as `"oak"`, `"spruce"`, `"cherry"`, `"bamboo"`, `"crimson"`. Checked against the server's blocks during a run: `BlockError: Unknown hanging sign wood 'stone'; valid: acacia, bamboo, ...`.
- `front`, `back`: the text of each side, a string (one line) or a list of up to 4 strings. Fewer lines are filled with empty lines at the bottom. Each line is at most 256 characters.
- Text is plain strings only. Dicts, JSON text components and other non-strings raise `BlockError`, and so do the formatting sign `§` and control characters such as a newline (use a separate line instead). A sign placed by a script never carries formatting or a click event, so it cannot run a command when clicked.
- `color`: the dye color of the front text, one of the 16 dye colors (see Banner); `glowing=True` makes it glow. `back_color` and `back_glowing` default to the front's. `waxed=True` stops players from editing it.
- How much text fits on one line depends on the letters: about 15 characters on a sign and about 10 on a hanging sign. The game and pictures cut off the part of a line that does not fit.
- Read back: `.wood`, `.front` and `.back` (tuples of 4 strings), `.wall`, `.hanging`, `.color`, `.glowing`, `.back_color`, `.back_glowing`, `.waxed`, `.data` (`{"front": {"lines": [...4], "color": "black", "glowing": False}, "back": {...}, "waxed": False}`).
- `get_block` on a sign in the world returns a `Sign`. Text that was formatted in game (colours, bold, click events) reads as its plain text, so placing that `Sign` elsewhere writes the plain text only. Placing it back where it was read changes nothing.

```python
place_block(0, 1, 0, Sign(front=["Welcome", "to the", "harbour"], back="Closed",
                          color="blue", glowing=True, rotation=8))
place_block(2, 2, 0, Sign("spruce", wall=True, facing="south", front=["", "Shop"]))
place_block(4, 3, 0, Sign("cherry", hanging=True, front="Tea"))
```

## Box

`Box(x1, y1, z1, x2, y2, z2)`: an inclusive box from any two corners, stored as `.min` and `.max` tuples. Creating one does not read or place anything.

`Box` is a subclass of [`Volume`](#volume): the set operations (`|`, `&`, `-`, `^`), `in`, `len` and every other `Volume` member work on a box, and anything that takes a `Volume` takes a `Box`. A set operation whose result is exactly one box returns a `Box`; any other result is a plain `Volume`.

A box records the frame it was made in (the run's origin plus the offsets active at that moment) and keeps naming the same world box afterwards. Its coordinates (`.min`, `.max`, `.positions()`, `.anchor()`, and the arguments of `.contains(x, y, z)`, `.layer`, `.column`, `.rotated` and `.mirrored`) are numbers in that frame. Every box derived from it (`.shifted`, `.expanded`, `.face`, ...) stays in that frame, whatever offset is active when it is derived. `region(b)` guards the box `b` was made for and `b.blocks()` reads it, also inside another `offset`. Two boxes are equal when they name the same world positions; `.contains(volume)`, `.overlaps`, `.intersection` and `.bounding` compare world positions and return a result in the frame of the box they are called on.

| Signature | Result |
| --- | --- |
| `Box.from_corners(a, b)` | From two `(x, y, z)` corners in any order. |
| `Box.around(positions)` | Smallest box holding every `(x, y, z)` or record. `ValueError` when empty. |
| `.min`, `.max` | Corner tuples. |
| `.size` | `(dx, dy, dz)` counts of blocks. `Box(0,0,0,4,2,6).size == (5, 3, 7)` |
| `.center` | Floats; `n.5` on an even length. `(2.0, 1.0, 3.0)` |
| `len(b)` | Number of positions. There is no `.volume` member. |
| `.contains(x, y, z)`, `.contains(volume)` | Position test, or whether a whole `Volume` (a `Box` included) lies inside. Non-`int` coordinates raise `TypeError`. |
| `.overlaps(other)` | True when the box and a `Volume` share a position. |
| `.intersection(*others)`, `b & other` | The shared positions: a `Box` when they overlap, the empty `Volume` when they do not. Never `None`; the empty `Volume` is falsy, so test with `if not room & other:`. |
| `.bounding(other)` | Smallest box holding both boxes. `other` must be a `Box` (`TypeError` otherwise); for a `Volume`, use `.bounds`. |
| `.positions()`, `iter(b)` | Every `(x, y, z)`, x fastest, then z, then y. |
| `.blocks()` | Records of every position, read in the box's frame, with the box's coordinates. |
| `.shifted(dx, dy, dz)` | Moved box, in the same frame. |
| `.expanded(n)`, `.expanded(x, y, z)`, `.expanded(north=, south=, east=, west=, up=, down=)` | Grown on every side, per axis on both sides, or per named side. Negative shrinks; shrinking to nothing gives the empty `Volume`. `Box(0,0,0,4,2,6).expanded(north=2, up=1) == Box(0,0,-2,4,3,6)` |
| `.rotated(turns, around=(0, 0))` | Rotated by 90° clockwise steps about the vertical axis through `around` `(x, z)` or `(x, y, z)`. Both around coordinates must be integers or both halves (`n.5`). |
| `.mirrored(axis, at=0)` | Mirrored across the plane `axis=at`, `axis` `"x"` or `"z"`, `at` an integer or a half. `Box(0,0,0,4,2,6).mirrored("x", at=0.5) == Box(-3,0,0,1,2,6)` |
| `.layer(y)`, `.layers()` | The one-block-thick horizontal slice at `y` (`ValueError` when `y` is outside the box); every slice bottom to top. |
| `.column(x, z)` | The full-height column at `(x, z)`. |
| `.face(side)` | The one-block-thick slab on `north`, `east`, `south`, `west`, `up` or `down`. |
| `.faces()` | Dict of all six faces by side name. |
| `.walls()` | List of the four vertical faces: north, east, south, west. Corner columns appear in two walls. |
| `.floor()`, `.ceiling()` | `face("down")`, `face("up")`. |
| `.anchor(name)` | An integer position: `min`, `max`, `center`, `bottom-center`, `top-center`, `north-center`, `east-center`, `south-center`, `west-center`. Middles of even lengths round toward min. |

```python
room = Box(0, 0, 0, 8, 4, 6)
place_blocks(Block("oak_planks").record(*p) for p in room.floor())
for wall in room.walls():
    place_blocks(Block("stone_bricks").record(*p) for p in wall)
door = room.anchor("south-center")                   # (4, 0, 6)
place_block(door[0], 1, door[2], "air")
```

A box made in one frame guards the same world box in another:

```python
kitchen = Box(10, 1, 5, 15, 4, 9)
with offset(*kitchen.min):                 # (0, 0, 0) is now the kitchen's corner
    with region(kitchen):                  # still the box at (10, 1, 5)..(15, 4, 9) of the outer frame
        place_block(0, 0, 0, "stone")      # the kitchen's corner: accepted
    here = Box(0, 0, 0, 5, 3, 4)           # the same box, written in this frame
    assert here == kitchen
```

Coordinates taken out of a box are plain numbers in the box's frame. Pass them to `place_block` in that frame, not inside another `offset`.

## Volume

A `Volume` is any set of positions, including none: a wall with a doorway cut out, the shell of a room, an L-shaped footprint. A `Box` is a `Volume` that is one box. Volumes are computed in Python; making one reads and places nothing.

```python
from buildex import Block, Box, Volume, place_blocks, region

room = Box(0, 0, 0, 8, 4, 6)
door = Box(4, 1, 6, 4, 2, 6)

shell = room - room.expanded(-1)                 # walls, floor and ceiling: 210 positions
wall = room.face("south") - door                 # the south wall without the doorway
place_blocks(Block("stone_bricks").record(*p) for p in shell - door)
left, right = (room.face("south") - door.expanded(0, 9, 0)).boxes
# left == Box(0, 0, 6, 3, 4, 6), right == Box(5, 0, 6, 8, 4, 6): the wall either side of the door

footprint = room | Box(9, 0, 2, 14, 4, 6)        # an L: Volume(Box(0, 0, 0, 8, 4, 6), Box(9, 0, 2, 14, 4, 6))
with region(footprint):                          # placements outside the L raise RegionError
    place_blocks(Block("oak_planks").record(*p) for p in footprint.layer(0))
```

### Operations

| Operator | Method | Result |
| --- | --- | --- |
| `a \| b` | `a.union(*others)` | Positions in `a` or in any of the others. |
| `a & b` | `a.intersection(*others)` | Positions in `a` and in every one of the others. |
| `a - b` | `a.difference(*others)` | Positions in `a` and in none of the others. |
| `a ^ b` | none | Positions in exactly one of the two. |
| `p in a` | `a.contains(x, y, z)` | True when the position is in `a`. `p` is an `(x, y, z)` tuple or list, or a record (any dict with `x`, `y`, `z`). Non-`int` coordinates raise `TypeError`; a `Volume` on the left raises `TypeError("'in' takes a position; use contains() for a whole Volume")`. |

- An operator and its method give the same result. Operands must be Volumes (a `Box` is one); anything else raises `TypeError`.
- **Result type**: a result that is exactly one box is a `Box`. Any other result, including the empty one, is a plain `Volume`. `isinstance(v, Box)` therefore answers "is this one box". `Box(0, 0, 0, 3, 0, 0) | Box(0, 0, 1, 3, 0, 1)` is `Box(0, 0, 0, 3, 0, 1)`.
- The intersection of two boxes is a `Box` when they overlap and the empty `Volume` when they do not, never `None`. The empty `Volume` is falsy.

### Members

| Member | Result |
| --- | --- |
| `Volume(*parts)` | The union of any Volumes, in the frame of the first. `Volume()` is empty, in the frame active when it is made. Non-Volumes raise `TypeError`. `Volume(box)` gives a `Box` equal to `box`. |
| `.boxes` | A list of disjoint Boxes that together cover the volume. The same set of positions always gives the same list, however it was built. A `Box` gives `[itself]`; the empty volume gives `[]`. |
| `.bounds` | The smallest `Box` holding the volume; `None` when it is empty. A `Box` gives itself. |
| `len(v)`, `bool(v)` | The number of positions. The empty volume is falsy. |
| `.contains(x, y, z)`, `.contains(volume)` | Position test, or whether every position of another `Volume` is in this one. The empty volume is inside every volume. |
| `.overlaps(other)` | True when they share a position. |
| `.positions()`, `iter(v)` | Every `(x, y, z)`: x fastest, then z, then y. |
| `.blocks()` | Records of every position, read in the volume's frame, with the volume's coordinates. |
| `.shifted(dx, dy, dz)`, `.rotated(turns, around=(0, 0))`, `.mirrored(axis, at=0)` | As on `Box`, with the same argument checks. |
| `.expanded(...)` | The arguments of `Box.expanded`. Growing adds every position within the amounts of the volume, as if each of its boxes grew. Shrinking a side removes every position that has a position outside the volume within that amount in that direction. When some sides grow and others shrink, growing is applied first. Shrinking to nothing gives the empty `Volume`. |
| `.layer(y)`, `.layers()` | The one-block-thick slice at height `y`, empty when the volume has a hole at that height (`ValueError` when `y` is outside `.bounds`); every slice from the bottom of `.bounds` to the top. |
| `repr(v)` | `Volume(Box(...), Box(...))`, listing `.boxes`; the empty one is `Volume()`. |

Members only a `Box` has: `min`, `max`, `size`, `center`, `face`, `faces`, `walls`, `floor`, `ceiling`, `column`, `anchor`, `bounding`, `from_corners`, `around`. On a plain `Volume` they raise `AttributeError`; go through `.bounds` or `.boxes`.

### Frames and equality

- A volume records a frame, as a `Box` does, and keeps naming the same world positions inside any later `offset`. A result is in the frame of its left operand (for `Volume(*parts)`, of the first part); the other operands are converted.
- Two volumes are equal when they name the same world positions, however they were built: `Volume(room) == room`, and `room - door` equals the union of its `.boxes`. Equal volumes have the same hash.
- A volume is stored as boxes, so operations cost by the number of boxes, not by the number of positions: a 50 × 30 × 50 plot minus a few rooms stays cheap.

## Contexts: offset, region, mask, batch

All are used with `with`. They nest.

### offset

`offset(x, y, z)`: shifts the frame for every read, placement, `Box` or `Volume` creation, layout `solve(at=...)` and mask inside. Offsets add up when nested. A `Box` or `Volume` keeps the frame it was created in after the offset exits.

```python
def window(): ...                  # draws a window at its own (0, 0, 0)
for x in (2, 6, 10):
    with offset(x, 2, 0):
        window()
```

### region

`region(x1, y1, z1, x2, y2, z2, violation="error")` or `region(volume, violation="error")`: six integers are a box in the current frame; a `Volume` (a `Box` included) is in the frame it was made in. Placements at positions not in the volume raise `RegionError` (`violation="error"`) or are skipped and not counted (`violation="skip"`). Reads are not restricted. The `with` statement yields the `Volume` (for six integers, the `Box`). Any other arguments raise `TypeError("region takes six integers or a Volume")`.

```python
with region(0, 0, 0, 10, 8, 10):
    place_block(11, 0, 0, "stone")
# RegionError: place_block(11, 0, 0) is outside region (0, 0, 0)-(10, 8, 10)

ell = Box(0, 0, 0, 6, 0, 2) | Box(0, 0, 0, 2, 0, 6)
with region(ell):                         # only the L, not its bounding box
    place_block(4, 0, 4, "stone")
# RegionError: place_block(4, 0, 4) is outside region of 2 boxes within (0, 0, 0)-(6, 0, 6)
```

An empty `Volume` rejects every placement: `RegionError: place_block(0, 1, 0) is outside an empty region`.

A region opened outside a copy context bounds the original and every copy. A region opened inside a copy context bounds only the original.

### mask

`mask(where, violation="skip")`: each placement is made only when `where(x, y, z, current)` returns true, where `current` is the `Block` there now (including this run's earlier placements). Otherwise it is skipped (`"skip"`) or raises `MaskError` (`"error"`).

```python
with mask(lambda x, y, z, current: current.is_air):   # never overwrite anything
    place_blocks(records)

with mask(lambda x, y, z, current: "minecraft:logs" in current.tags):
    ...                                                # only replace logs
```

### batch

`batch()`: freezes what reads see at entry. Placements inside are held until the batch exits and then applied together; reads and masks inside do not see them. An exception inside discards the batch's placements.

```python
with batch():
    place_block(5, 0, 0, "stone")
    get_block(5, 0, 0)        # minecraft:air: the batch's own placement is not visible
get_block(5, 0, 0)            # minecraft:stone
```

Use it when a pass over the world must read the state from before the pass, for example a cellular-automaton step or "add moss where the neighbours were stone".

## Copy contexts: mirror, symmetry, repeat

Inside these, every placement is also placed at transformed positions with transformed states. They nest: a `mirror` inside a `symmetry(4)` gives 8 placements per call. `place_block` returns the number of positions placed, copies included.

| Signature | Behaviour |
| --- | --- |
| `mirror(axis="x", at=0)` | Also places the reflection across the plane `axis=at` (`"x"` or `"z"`; `at` an integer or a half, in the current frame), with states mirrored. With `at=10`, x 8 is copied to x 12. With `at=0.5`, x 0 and x 1 swap. |
| `symmetry(turns=4, around=(0, 0))` | Also places rotated copies about the vertical axis through `around` `(x, z)` or `(x, y, z)`. `turns` is 2 (one copy at 180°) or 4 (three copies at 90° steps). Both around coordinates must be integers or both halves. |
| `repeat(count, dx, dy, dz)` | Places `count` copies in total including the original, at `k * (dx, dy, dz)` for k in 0..count-1. |

```python
with symmetry(4, around=(0.5, 0.5)):      # a 2x2 centre: four identical corners
    place_block(5, 0, 5, Block("oak_stairs", facing="north"))

with repeat(5, 4, 0, 0):                  # five pillars 4 blocks apart
    place_blocks(Block("stone_bricks").record(0, y, 0) for y in range(6))
```

## update

`update(*families, existing=True)`: inside it, each placement takes its connection properties from its neighbours, and neighbouring blocks of an enabled family are rewritten to match, following vanilla placement rules. Copies and `place_blocks` are included.

- No families: the defaults in `update.DEFAULT`, `('stairs', 'fences', 'walls', 'panes', 'bars', 'gates')`.
- Naming families replaces the defaults: `update("fences")`. To add to them: `update(*update.DEFAULT, "chests")`.
- Optional families: `chests` (pairs same-facing chests into doubles), `mushrooms` (mushroom block faces against the same block), `snowy` (grass, podzol and mycelium under snow), `vines` (weeping, twisting and cave vines and kelp switch between head and body).
- Tag names are accepted too: `minecraft:stairs`, `minecraft:fences`, `minecraft:walls`, `minecraft:fence_gates`, `minecraft:bars`.
- What each default family sets: stairs `shape`; fences and panes/bars the four side booleans; walls the sides (`none`, `low`, `tall` from the block above) and `up`; gates `in_wall`.
- `existing=False`: never rewrites blocks this run did not place.
- Rewrites read the neighbours (they become read dependencies of the commit). In a `region` or `mask`, a rewrite of a block the world already had is skipped silently when the region or mask rejects it, never raised; blocks the script placed are always rewritten, since their placement already passed. Inside a `batch`, updates happen when the outermost batch exits.
- Raises `BuildexError` when one placement causes more than 4096 rewrites, and `ValueError` for an unknown family.

```python
with update():
    place_block(0, 0, 0, Block("oak_stairs", facing="north"))
    place_block(1, 0, 0, Block("oak_stairs", facing="west"))
# (1, 0, 0) becomes oak_stairs[facing=west,...,shape=outer_right]

with update():
    for x in range(10):
        place_block(x, 1, 0, "oak_fence")    # each fence connects to the next
```

Without `update()`, blocks are placed exactly as written: a row of `oak_fence` stays as separate posts, and stairs stay `straight`.

## Record helpers: shifted, rotated, mirrored

Pure functions over lists of records. They return new records; positions and states move together. They place nothing.

| Signature | Behaviour |
| --- | --- |
| `shifted(blocks, dx, dy, dz)` | Moves every record. |
| `rotated(blocks, turns, around=(0, 0, 0))` | Rotates by 90° clockwise steps (seen from above) about the vertical axis through `around` `(x, y, z)` or `(x, z)` (y is ignored), rotating states too. `(1, 0, 0)` facing north becomes `(0, 0, 1)` facing east after one turn. |
| `mirrored(blocks, axis, at=0)` | Reflects across the plane `axis=at` (`axis` `"x"` or `"z"`), mirroring states. |

`around` and `at` are integers or halves (`n.5`); the results always have integer coordinates. A half centre or plane swaps blocks on either side of a block boundary: `mirrored(records, "x", at=0.5)` swaps x 0 and x 1, and `rotated(records, 1, around=(0.5, 0.5))` turns a 2 × 2 centre onto itself.

- For an odd number of turns, the two `around` coordinates must both be integers or both be halves; one of each raises `ValueError("around must be two integers or two halves (n.5) for a quarter turn")`. Two turns accept any mix.
- Any other fraction raises `ValueError`, for example `around x must be an integer or a half (n.5), got 0.25` or `at must be an integer or a half (n.5), got 0.3`.
- `turns` must be an `int` (`TypeError` otherwise); `around` must be a 2- or 3-item tuple or list (`TypeError`); `axis` must be `"x"` or `"z"` (`ValueError`).

```python
gate = schematics.load("gate.schem")
place_blocks(shifted(rotated(gate, 1), 20, 0, 0))
```

## catalog

The server's block registry. Results are metadata, never placements.

`catalog.get(name) -> dict`: one block's entry, or `BlockError("Unknown block id: ...")`.

```python
>>> catalog.get("stone")
{'id': 'minecraft:stone', 'default_state': 'minecraft:stone', 'properties': {},
 'tags': ['minecraft:base_stone_overworld'], 'sturdy': 'all', 'cover': 'all'}
```

`properties` maps each property to its allowed values. `sturdy` and `cover` are face data that `update()` uses. In a run with face colors (see below), an entry also has `faces`.

`catalog.query(name=None, *, tags=(), properties=None, color=None, face="all", limit=20) -> list[dict]`: entries whose id contains `name` (case-insensitive), that have every tag in `tags` (a string or a list; `"logs"`, `"minecraft:logs"` and `"#minecraft:logs"` are the same), and that allow every `{property: value}` in `properties`. Each result is an entry plus `"score"`; results are sorted by score, then id (without `color` every score is 0). `limit` is 1 to 4096.

```python
[e["id"] for e in catalog.query("stair", tags="wooden_stairs", limit=50)]
catalog.query(tags=["minecraft:logs"], properties={"axis": "y"})
```

`color` searches by the average color of a block face: an `(r, g, b)` triple of numbers 0 to 255, or `"#RRGGBB"`. `face` is `all` (every face of the block together, the default), `up`, `down`, `north`, `south`, `east` or `west`. Only blocks that have that face are returned, nearest first. `score` is the distance in the Oklab color space, which follows how different two colors look to a person: 0 is the same color, 1 is black against white.

```python
# Five blocks nearest a sandy beige, by their top face.
for e in catalog.query(color="#d8c89a", face="up", limit=5):
    print(e["id"], e["faces"]["up"]["color"], round(e["score"], 3))
```

Each matching entry has `faces`: `{face: {"color": [r, g, b], "variation": v}}`. The colors are measured from the vanilla textures of the block's default state, before biome tint and lighting, so tinted blocks (grass block tops, leaves, grass, vines, lily pads) have the grey of their texture, not the green seen in game. `variation` (0 for a flat color, about 0.04 for stone, more for patterned textures) is how much the texture's pixels differ from the average; it is not a recommendation. Blocks drawn from their block entity without a model face, and fluids, have no faces and are never returned. Results are candidates to look at: check the chosen blocks in a picture.

The colors come from `face-colors.json`, which `buildex assets extract` writes beside the vanilla assets with the renderer; `buildex run` reads it for the server's Minecraft version. Without it, `catalog.query(color=...)` raises `BuildexError("Color search is not available: there are no face colors for Minecraft 26.3 ... Run `buildex assets extract` with the renderer built ...")`; the owner runs that command once. Searching by name, tags and properties works without it.

## regions

Named regions of the world (made with `buildex region put` or in game with `/region put`), converted to the script's frame: the run's origin plus any active `offset`. `buildex run` fetches the list once when the run starts.

| Signature | Behaviour |
| --- | --- |
| `regions.get(name) -> Box` | The named region's box in the current frame. `RegionError("No region named 'nope'. Known regions: plot, yard.")` when there is none. |
| `regions.list() -> list[NamedRegion]` | Every region, sorted by name, as `NamedRegion(name, description, box)`. |

```python
from buildex import regions, region, place_block
yard = regions.get("yard")                       # a world box, now in script coordinates
with region(yard):
    x, y, z = yard.anchor("bottom-center")
    place_block(x, y, z, "lantern")
```

## schematics

Sponge `.schem` files at ordinary paths (relative to the working directory). Paths must end in `.schem`.

| Signature | Behaviour |
| --- | --- |
| `schematics.load(path) -> list[dict]` | Records for every cell, air included, with the minimum corner at `(0, 0, 0)`, in x, then z, then y order. Reads Sponge versions 2 and 3. Places nothing. States are validated against the catalog inside a run. |
| `schematics.save(path, records, overwrite=False)` | Writes the records as a Sponge version 3 file, moved so the minimum corner is `(0, 0, 0)`. Cells no record names are air. An existing file raises `FileError` unless `overwrite=True`. |

Only banners, heads, shelves, chiseled bookshelves and signs keep their data through a file; other block entities load as plain blocks. Signs keep their text as plain text: a sign in a file saved by WorldEdit loads with the plain text of each line, without colours, formatting or click events.

```python
from buildex import schematics, place_blocks, shifted
tree = schematics.load("trees/oak.schem")
place_blocks(r for r in shifted(tree, 4, 0, 4) if r["state"] != "minecraft:air")   # skip air
```

## layout

`buildex.layout` plans a build as a tree of named parts, solves their sizes and positions exactly, and returns a `Box` for every part. It places nothing and reads nothing; build with ordinary calls on the boxes it returns. It computes boxes only: whether the build looks right is still decided by looking at pictures.

State the relations the plan must keep with `require`, and `solve()` checks them, instead of checking boxes by hand after solving:

```python
from buildex import layout
from buildex.layout import inside

house = layout.Part("house", axis="y", dx=21, dy=11, dz=13)
ground = house.add("ground", dy=5, pad={"sides": 1, "down": 1})
upper = house.add("upper", axis="x", pad={"sides": 1, "down": 1})   # dy free: 11 - 5 = 6
rooms = upper.add_row("room", count=4, gap=1)                       # room width solved from 21
stair = ground.add("stair", dx=2, dz=4, align={"x": "end"})
house.require(inside(stair, "upper/room3", axes="xz"))              # the stair opens into room3

plan = house.solve(at=(0, 0, 0))
plan[stair].box                 # by handle: Box(18, 1, 1, 19, 4, 4)
plan["upper/room3"].box         # by path:   Box(16, 6, 1, 19, 10, 11)
print(plan.dump())
```

```
house                    21x11x13   0 0 0 .. 20 10 12
  ground                 21x5x13    0 0 0 .. 20 4 12
    stair                2x4x4      18 1 1 .. 19 4 4
  upper                  21x6x13    0 5 0 .. 20 10 12
    room                 19x5x11    1 6 1 .. 19 10 11
      room0              4x5x11     1 6 1 .. 4 10 11
      room1              4x5x11     6 6 1 .. 9 10 11
      room2              4x5x11     11 6 1 .. 14 10 11
      room3              4x5x11     16 6 1 .. 19 10 11
```

With `rooms.count = 5` the rooms narrow to 3, and `solve()` raises:

```
LayoutError: house/ground/stair is not inside house/upper/room/room3: along x house/ground/stair spans 18..19 and house/upper/room/room3 spans 13..15 (move house/ground/stair 4 west).
```

### Declaring the tree

- `layout.Part(name=None, *, axis=None, dx=None, dy=None, dz=None, pad=0, gap=0, align="start", out=0, overlap=False, group=False)` makes a root.
- `part.add(name=None, **options)` makes a child with the same options and returns it. The returned part is the child's handle, for lookups and rules. Children are made this way only; the constructor takes none.
- `part.add(other_part, name=None)` adds a copy of a part made elsewhere (for example a helper that returns a furnished room), with its children and its `require` rules, and returns the copy; `name` renames the copy. Rules inside the copied part that refer to parts inside it refer to the copies. Later changes to `other_part` do not change copies already added. Add the same part twice to get two independent copies.
- `part.add_space(n=None)` adds an unnamed child of `n` positions along the parent's axis, free when `n` is omitted, and returns it. Two free spaces around a child centre it. The parent must have an axis.
- `part.add_row(name, *, count=None, size=None, gap=0, axis=None, **options)` adds a row of equal children `name0`, `name1`, ... along `axis`, which defaults to the parent's axis, and returns the row. Give `count`, `size` or both; either may be a list of candidates, tried in order until one fills the row exactly.
- `row.item` is the part every child of the row is a copy of. Add to it to put the same parts in every child: `bays.item.add("window", dx=1, dy=2, align={"x": "center", "y": 1})`. Set its size along the axis in place of `size=`: `posts.item.dx = 1`. A row has no children of its own: `row.add(...)` raises `LayoutError("The children of a row are copies of row.item; add to row.item.")`.
- `layout.Row(name, *, count=None, size=None, gap=0, axis=None, **options)` makes a row as a root.
- The options are attributes and can be changed after the part is made: `house.dx = 22`, `rooms.count = 5`, `row.item.pad = {"down": 1}`. Each value is checked when set. Setting a name that is not an option raises `AttributeError` listing the options.
- Sibling names must be unique (a problem reported by `solve()`). A name cannot contain `/` (`LayoutError` at the call). Unnamed parts show as `-` in `dump()` and as `(part)` or `(space)` in paths.
- `solve()` never changes the description. Extend it or change options and solve it again.

### Rules of the solver

- A part with an `axis` lays its children end to end along it: x runs west to east, y bottom to top, z north to south. On the other two axes a child without a size fills the parent, and a child with a size is positioned by its `align`.
- A part without an axis positions each child on all three axes by the child's own size and `align`.
- A size (`dx`, `dy`, `dz`) is an integer or left free (`None`). Along the parent's axis, a free child whose own children run along the same axis and all have sizes is their sum; every other free child shares the remaining positions equally. A free root is sized from its children: the sum along its axis, the largest child across it.
- `pad` is the shell around the children (walls, floor slab): an int for all six sides, or a dict with `north`, `south`, `east`, `west`, `up`, `down`, `"sides"` (the four walls) or `"all"`. Later keys override earlier ones: `{"all": 1, "up": 0}`.
- `gap` is the number of positions between neighbouring children (partition walls, posts). The solved boxes between children are the node's `.gaps`.
- `align` positions a sized child across the parent: `"start"` (west, bottom, north), `"center"` or `"end"`. A dict sets it per axis, where a value may also be an int offset from the start, and axes it leaves out are `"start"`: `align={"x": "center", "y": 2}`. A plain int is refused with `TypeError`, because it would not say which axis it offsets.
- `out` makes a child stick out of the place its parent gives it: a dict of sides (as for `pad`) with the number of positions. The parent lays the child out without them, then the child grows by them, so an upper floor with `out={"north": 1}` overhangs the floor below by one. `dx`/`dy`/`dz` are the child's full size, `out` included. A child whose `out` equals its size takes no room in the parent and lies wholly outside it (a chimney stack on an outside wall).
- Parts must not share positions. Two parts that overlap are a problem unless one is inside the other in the tree, or one of them (or a part around it) has `overlap=True` (a rug under a table). This holds across the whole tree, so a part that sticks out into a cousin is found. A space that must stay empty, such as the floor in front of a door, is just another child.
- `group=True` marks a part that only holds its children and claims no positions itself (an L-shaped house whose box has an empty corner). Other parts may use positions of a group that none of its children occupy.
- Nothing is rounded. Anything that does not fit exactly is a problem, reported with sizes or moves that would work.

### Relations

`part.require(*rules)` states relations between two parts. `solve()` checks them; they move nothing. It returns the part, so it can be chained.

| Rule | Holds when |
| --- | --- |
| `inside(a, b, axes="xyz")` | `a` lies within `b` along those axes. |
| `level(a, b, side="down")` | `a` and `b` have that side (`north`, `east`, `south`, `west`, `up`, `down`) at the same coordinate. |
| `centered(a, b, axis)` | `a` and `b` have the same middle along the axis. |
| `touching(a, b)` | `a` and `b` share a face without overlapping. |

- `a` and `b` are each a handle, a path under the part `require` was called on (or a name unique under it, or that part's own name), a solved node, or a `Box`. A solved node or a `Box` relates the plan to another plan or to boxes made elsewhere; a `Box` is read in its own frame.
- A handle must be under the part `require` was called on (that part itself counts); otherwise `solve()` reports a problem such as `house: require(Part('other')): Part('other') is not under house.`
- Relations compare the parts' boxes. They are checked only when the tree has no other problem, because positions are meaningless before that; a wrong path in a rule is reported at that point too.
- A plain `Volume` is not accepted: `TypeError("inside() relates boxes, and this Volume is not one box: pass volume.bounds or one of volume.boxes")`.

### Solving

`part.solve(at=(0, 0, 0), on=None)` solves the tree under `part` and returns the solved root, a `layout.Solved`.

- `at` is the minimum corner, in the frame active when `solve()` is called. The plan's boxes are in that frame.
- `on` is a `Box` the root must fill exactly (a wall slab, a room of another plan); `at` is then ignored. The plan's boxes are in `on`'s frame, whatever frame is active. A size the root sets that differs from `on` is a problem. A `Volume` that is not one box raises `TypeError("solve(on=) takes a Box, and this Volume is not one box: pass volume.bounds or one of volume.boxes")`.

```python
from buildex import Box, layout

wall = Box(0, 0, 0, 13, 4, 0)                      # for example plan[hall].box.face("north")
front = layout.Part("front", axis="x")
front.add_space()
door = front.add("door", dx=2, dy=2, align={"y": 1})
front.add_space()
entrance = front.solve(on=wall)
entrance[door].box                                 # Box(6, 1, 0, 7, 2, 0): centred by the two spaces
```

### Solved nodes

A solved node is read-only: it has no `add`, `require` or `solve`, and assigning to any member raises `AttributeError("a solved node is read-only")`.

| Member | Result |
| --- | --- |
| `.name`, `.path` | Its name (`None` for an unnamed part) and its `/`-joined path from the root. |
| `.size` | `(dx, dy, dz)`. |
| `.box` | The whole box. `None` for a part that solved to no positions (a free space with nothing left). |
| `.inner` | The box inside the pad. |
| `.bounds` | The box together with every descendant that sticks out of it. |
| `.gaps` | A tuple of the Boxes between neighbouring children. |
| `.shell` | The pad positions, `box - inner`, as a `Volume`. Empty without a pad. |
| `.volume` | The positions the part claims, as a `Volume`: its box, or for a `group` the union of its children's volumes. The empty `Volume` when `.box` is `None`. |
| `.children`, `.walk()` | A tuple of child nodes; every node below, itself first. |
| `node[ref]` | A descendant by handle, by path (`"upper/room3"`, which may start with the node's own name), or by a name that is unique under the node. A handle also finds the node itself. A missing name raises `KeyError` listing the names under the node. |
| `.dump()` | The tree as text, one line per node with name, size and box. |

A handle that was copied has several solved nodes: a part inside a row's `item`, or a part added in two places. Looking it up from the root raises `KeyError`; look it up under a node that holds one copy:

```python
wall = layout.Part("wall", axis="x", dx=11, dy=3, dz=1)
bays = wall.add_row("bay", count=3, gap=1)
window = bays.item.add("window", dx=1, dy=1, align={"x": "center", "y": 1})
plan = wall.solve()

plan[bays].children[2][window]          # the window of bay2: Box(9, 1, 0, 9, 1, 0)
plan["bay2/window"]                     # the same node by path
plan[window]
# KeyError: "Part('window') was copied, so it has 3 solved nodes under wall: wall/bay/bay0/window,
#   wall/bay/bay1/window, wall/bay/bay2/window. Look it up under a node that holds one of them."
```

### Errors

`solve()` collects every problem before raising `LayoutError` (a `BuildexError` and a `ValueError`). `.problems` is the list of messages; the exception text is the list joined by newlines. Each message names the part by path and, where one exists, a fix:

```
house/upper/room: count 4 with gap 1 does not fill 20 cells along x. 20 cells with gap 1 divide as: 1 x 20, 3 x 6, 7 x 2. Or make house/upper/room 19 or 23 along x (now 20): it has no dx of its own, its size comes from house.
```

Errors in the arguments raise at the call that made them, not at `solve()`:

- `LayoutError`: a name that is empty or contains `/`, an axis other than `"x"`, `"y"`, `"z"`, an unknown `pad` or `out` side, an unknown `level` side, `inside` axes or `centered` axis that are not from `"xyz"`, and `add` on a row or a space.
- `TypeError`: a size, gap or pad amount that is not an `int`, a name that is not a string, a `Row` without a name, a rule ref that is not a handle, path, solved node or `Box`, and a non-box `on=`.
- `AttributeError`: setting an attribute that is not an option.

A space or row without an axis to run along, an unknown `align` value, and duplicate sibling names are problems reported by `solve()`.

### Using the plan

Solving uses boxes only. Volumes come in on the result: `shell`, `volume` and `gaps` give the positions a script would otherwise compute by hand.

```python
"""A two-room L-shaped cottage planned with layout and built from the plan."""
from buildex import Block, Volume, layout, place_blocks, region

house = layout.Part("house", axis="z", dx=14, dy=5, group=True)   # an L: its box has an empty corner
hall = house.add("hall", dz=6, pad={"sides": 1, "down": 1})
kitchen = house.add("kitchen", dx=7, dz=6, pad={"sides": 1, "down": 1})
table = kitchen.add("table", dx=3, dy=1, dz=2, align={"x": "center", "z": "center"})
plan = house.solve()

front = layout.Part("front", axis="x")                # a second plan, on the hall's north wall
front.add_space()
door = front.add("door", dx=2, dy=2, align={"y": 1})
front.add_space()
entrance = front.solve(on=plan[hall].box.face("north"))


def fill(positions, block):
    place_blocks(Block(block).record(*p) for p in positions)


with region(plan[house].volume):                      # the L, not its bounding box
    fill(plan[hall].shell - entrance[door].box, "stone_bricks")    # walls and floor, no doorway
    fill(plan[kitchen].shell, "stone_bricks")
    fill(plan[table].box, "oak_planks")
    free_floor = plan[kitchen].inner.floor() - Volume(*(c.box for c in plan[kitchen].children))
    print(len(free_floor), "free floor positions in the kitchen")      # 14
```

- `Volume(*node.gaps)` is every partition between a node's children, for example the posts between the bays of a row.
- `plan[house].volume.layer(y)` is the L-shaped slice at height `y`; `layer.expanded(1, 0, 1) - layer` is the ring of eaves around it.
- `Volume(*(c.box for c in node.children))` raises `TypeError` when a child solved to no positions (its `.box` is `None`); use `c.volume` to include such children.

## Errors

All Buildex errors derive from `BuildexError`. Messages name the bad value and the valid choices.

| Error | Raised when |
| --- | --- |
| `BuildexError` | World access outside `buildex run`; a `batch` left open; `update()` without the plugin's face data or with more than 4096 rewrites from one placement; `catalog.query(color=...)` without face colors. |
| `BlockError` (also `ValueError`) | Unknown block id, property, value, banner pattern, dye color, head kind, or invalid block data. |
| `RegionError` | A placement outside a `region(..., violation="error")`; an unknown name in `regions.get`. |
| `MaskError` | A placement rejected by a `mask(..., violation="error")`. |
| `LimitError` | More than 2,000,000 unique placed positions or 2,000,000 unique reads in a run; a schematic over 2,000,000 blocks. |
| `FileError` (also `ValueError`) | A schematic path that does not end in `.schem`, an unreadable or invalid file, an existing file without `overwrite=True`, a missing parent folder. |
| `LayoutError` (also `ValueError`) | `solve()` found problems in a layout plan (`.problems` lists them), or a layout argument has a bad value: a name with `/`, an unknown axis, side or pad side. |
| `PluginError` | The plugin answered a request with an error. `.code` is its snake_case code (for example `world_not_found`), `.message` its sentence, `.error` the whole error object. |

Plain `TypeError` and `ValueError` come from argument checks: non-`int` coordinates, positions outside the world height, a bad `violation`, axis or family name, an operand of a set operation that is not a `Volume`, a `y` outside `Volume.layer`.

## Limits

- 2,000,000 unique placed positions and 2,000,000 unique read positions per run.
- Coordinates: world height from the server (usually y -64 to 319; `world_height()` gives it in the current frame); `|x|` and `|z|` at most 29,999,984.
- A schematic is at most 65535 per side and 2,000,000 blocks.
