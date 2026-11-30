# Buildex Python API reference

Every public name of the `buildex` package, with its exact signature.

## Contents

- [How a script runs](#how-a-script-runs)
- [Reading and placing](#reading-and-placing)
- [Block](#block)
- [Blocks with data: Banner, Head, Shelf, Bookshelf, Sign](#blocks-with-data-banner-head-shelf-bookshelf-sign)
- [Region](#region)
- [Contexts: offset, region, mask, batch](#contexts-offset-region-mask-batch)
- [Copy contexts: mirror, symmetry, repeat](#copy-contexts-mirror-symmetry-repeat)
- [update](#update)
- [Record helpers: shifted, rotated, mirrored](#record-helpers-shifted-rotated-mirrored)
- [catalog](#catalog)
- [regions](#regions)
- [schematics](#schematics)
- [Errors](#errors)
- [Limits](#limits)

```python
from buildex import (get_block, get_blocks, place_block, place_blocks, world_height,
                     Block, Banner, Head, Shelf, Bookshelf, Sign, Region,
                     offset, region, mask, batch, mirror, symmetry, repeat, update,
                     shifted, rotated, mirrored, catalog, regions, schematics,
                     BuildexError, BlockError, RegionError, MaskError, LimitError, FileError,
                     PluginError)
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
from buildex import Region, Block, place_block, place_blocks, region, update

parser = argparse.ArgumentParser()
parser.add_argument("--height", type=int, default=4)
height = parser.parse_args().height

base = Region(0, 0, 0, 2, height - 1, 2)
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
from buildex import get_blocks, place_blocks, shifted, Region

# Copy a 5x4x5 box 10 blocks east. Chests lose their contents (see Block data).
records = get_blocks(Region(0, 0, 0, 4, 3, 4))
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

## Region

`Region(x1, y1, z1, x2, y2, z2)`: an inclusive box from any two corners, stored as `.min` and `.max` tuples. Creating one does not read or place anything.

A region records the frame it was made in (the run's origin plus the offsets active at that moment) and keeps naming the same world box afterwards. Its coordinates (`.min`, `.max`, `.positions()`, `.anchor()`, and the arguments of `.contains(x, y, z)`, `.layer`, `.column`, `.rotated` and `.mirrored`) are numbers in that frame. Every region derived from it (`.shifted`, `.expanded`, `.face`, ...) stays in that frame, whatever offset is active when it is derived. `region(r)` guards the box `r` was made for and `r.blocks()` reads it, also inside another `offset`. Two regions are equal when they name the same world box; `.contains(region)`, `.overlaps`, `.intersection` and `.bounding` compare world boxes and return a result in the frame of the region they are called on.

| Signature | Result |
| --- | --- |
| `Region.from_corners(a, b)` | From two `(x, y, z)` corners in any order. |
| `Region.around(positions)` | Smallest box holding every `(x, y, z)` or record. `ValueError` when empty. |
| `.min`, `.max` | Corner tuples. |
| `.size` | `(dx, dy, dz)` counts of blocks. `Region(0,0,0,4,2,6).size == (5, 3, 7)` |
| `.center` | Floats; `n.5` on an even length. `(2.0, 1.0, 3.0)` |
| `.volume`, `len(r)` | Number of positions. |
| `.contains(x, y, z)`, `.contains(region)` | Position or whole-box test. |
| `.overlaps(other)` | True when the boxes share a position. |
| `.intersection(other)` | The shared box, or `None`. |
| `.bounding(other)` | Smallest box holding both. |
| `.positions()`, `iter(r)` | Every `(x, y, z)`, x fastest, then z, then y. |
| `.blocks()` | Records of every position, read in the region's frame, with the region's coordinates. |
| `.shifted(dx, dy, dz)` | Moved box, in the same frame. |
| `.expanded(n)`, `.expanded(x, y, z)`, `.expanded(north=, south=, east=, west=, up=, down=)` | Grown on every side, per axis on both sides, or per named side. Negative shrinks; shrinking to nothing raises `ValueError`. `Region(0,0,0,4,2,6).expanded(north=2, up=1) == Region(0,0,-2,4,3,6)` |
| `.rotated(turns, around=(0, 0))` | Rotated by 90° clockwise steps about the vertical axis through `around` `(x, z)` or `(x, y, z)`. Both around coordinates must be integers or both halves (`n.5`). |
| `.mirrored(axis, at=0)` | Mirrored across the plane `axis=at`, `axis` `"x"` or `"z"`, `at` an integer or a half. `Region(0,0,0,4,2,6).mirrored("x", at=0.5) == Region(-3,0,0,1,2,6)` |
| `.layer(y)`, `.layers()` | The one-block-thick horizontal slice at `y`; every slice bottom to top. |
| `.column(x, z)` | The full-height column at `(x, z)`. |
| `.face(side)` | The one-block-thick slab on `north`, `east`, `south`, `west`, `up` or `down`. |
| `.faces()` | Dict of all six faces by side name. |
| `.walls()` | List of the four vertical faces: north, east, south, west. Corner columns appear in two walls. |
| `.floor()`, `.ceiling()` | `face("down")`, `face("up")`. |
| `.anchor(name)` | An integer position: `min`, `max`, `center`, `bottom-center`, `top-center`, `north-center`, `east-center`, `south-center`, `west-center`. Middles of even lengths round toward min. |

```python
room = Region(0, 0, 0, 8, 4, 6)
place_blocks(Block("oak_planks").record(*p) for p in room.floor())
for wall in room.walls():
    place_blocks(Block("stone_bricks").record(*p) for p in wall)
door = room.anchor("south-center")                   # (4, 0, 6)
place_block(door[0], 1, door[2], "air")
```

A region made in one frame guards the same box in another:

```python
kitchen = Region(10, 1, 5, 15, 4, 9)
with offset(*kitchen.min):                 # (0, 0, 0) is now the kitchen's corner
    with region(kitchen):                  # still the box at (10, 1, 5)..(15, 4, 9) of the outer frame
        place_block(0, 0, 0, "stone")      # the kitchen's corner: accepted
    here = Region(0, 0, 0, 5, 3, 4)        # the same box, written in this frame
    assert here == kitchen
```

Coordinates taken out of a region are plain numbers in the region's frame. Pass them to `place_block` in that frame, not inside another `offset`.

## Contexts: offset, region, mask, batch

All are used with `with`. They nest.

### offset

`offset(x, y, z)`: shifts the frame for every read, placement, `Region` creation and mask inside. Offsets add up when nested. A `Region` keeps the frame it was created in after the offset exits.

```python
def window(): ...                  # draws a window at its own (0, 0, 0)
for x in (2, 6, 10):
    with offset(x, 2, 0):
        window()
```

### region

`region(x1, y1, z1, x2, y2, z2, violation="error")` or `region(Region, violation="error")`: six integers are in the current frame, a `Region` is in the frame it was made in. Placements outside the box raise `RegionError` (`violation="error"`) or are skipped and not counted (`violation="skip"`). Reads are not restricted. The `with` statement yields the `Region`.

```python
with region(0, 0, 0, 10, 8, 10):
    place_block(11, 0, 0, "stone")
# RegionError: place_block(11, 0, 0) is outside region (0, 0, 0)-(10, 8, 10)
```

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
| `regions.get(name) -> Region` | The named region's box in the current frame. `RegionError("No region named 'nope'. Known regions: plot, yard.")` when there is none. |
| `regions.list() -> list[NamedRegion]` | Every region, sorted by name, as `NamedRegion(name, description, region)`. |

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
| `PluginError` | The plugin answered a request with an error. `.code` is its snake_case code (for example `world_not_found`), `.message` its sentence, `.error` the whole error object. |

Plain `TypeError` and `ValueError` come from argument checks: non-`int` coordinates, positions outside the world height, a bad `violation`, axis or family name.

## Limits

- 2,000,000 unique placed positions and 2,000,000 unique read positions per run.
- Coordinates: world height from the server (usually y -64 to 319; `world_height()` gives it in the current frame); `|x|` and `|z|` at most 29,999,984.
- A schematic is at most 65535 per side and 2,000,000 blocks.
