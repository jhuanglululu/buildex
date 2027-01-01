# layout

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

## Declaring the tree

- `layout.Part(name=None, *, axis=None, dx=None, dy=None, dz=None, pad=0, gap=0, align="start", out=0, overlap=False, group=False, empty=False)` makes a root.
- `part.add(name=None, **options)` makes a child with the same options and returns it. The returned part is the child's handle, for lookups and rules. Children are made this way only; the constructor takes none.
- `part.add(other_part, name=None)` adds a copy of a part made elsewhere (for example a helper that returns a furnished room), with its children and its `require` rules, and returns the copy; `name` renames the copy. Rules inside the copied part that refer to parts inside it refer to the copies. Later changes to `other_part` do not change copies already added. Add the same part twice to get two independent copies.
- `part.add_space(n=None)` adds an unnamed child of `n` positions along the parent's axis, free when `n` is omitted, and returns it. Two free spaces around a child centre it. The parent must have an axis.
- `part.add_row(name, *, count=None, size=None, gap=0, axis=None, **options)` adds a row of equal children `name0`, `name1`, ... along `axis`, which defaults to the parent's axis, and returns the row. Give `count`, `size` or both; either may be a list of candidates, tried in order until one fills the row exactly.
- `row.item` is the part every child of the row is a copy of. Add to it to put the same parts in every child: `bays.item.add("window", dx=1, dy=2, align={"x": "center", "y": 1})`. Set its size along the axis in place of `size=`: `posts.item.dx = 1`. A row has no children of its own: `row.add(...)` raises `LayoutError("The children of a row are copies of row.item; add to row.item.")`.
- `layout.Row(name, *, count=None, size=None, gap=0, axis=None, **options)` makes a row as a root.
- The options are attributes and can be changed after the part is made: `house.dx = 22`, `rooms.count = 5`, `row.item.pad = {"down": 1}`. Each value is checked when set. Setting a name that is not an option raises `AttributeError` listing the options.
- Sibling names must be unique (a problem reported by `solve()`). A name cannot contain `/` (`LayoutError` at the call). Unnamed parts show as `-` in `dump()` and as `(part)` or `(space)` in paths.
- `solve()` never changes the description. Extend it or change options and solve it again.

## Rules of the solver

- A part with an `axis` lays its children end to end along it: x runs west to east, y bottom to top, z north to south. On the other two axes a child without a size fills the parent, and a child with a size is positioned by its `align`.
- A part without an axis positions each child on all three axes by the child's own size and `align`.
- A size (`dx`, `dy`, `dz`) is an integer or left free (`None`). Along the parent's axis, a free child whose own children run along the same axis and all have sizes is their sum; every other free child shares the remaining positions equally. A free root is sized from its children: the sum along its axis, the largest child across it.
- `pad` is the shell around the children (walls, floor slab): an int for all six sides, or a dict with `north`, `south`, `east`, `west`, `up`, `down`, `"sides"` (the four walls) or `"all"`. Later keys override earlier ones: `{"all": 1, "up": 0}`.
- `gap` is the number of positions between neighbouring children (partition walls, posts). The solved boxes between children are the node's `.gaps`.
- `align` positions a sized child across the parent: `"start"` (west, bottom, north), `"center"` or `"end"`. A dict sets it per axis, where a value may also be an int offset from the start, and axes it leaves out are `"start"`: `align={"x": "center", "y": 2}`. A plain int is refused with `TypeError`, because it would not say which axis it offsets.
- `out` makes a child stick out of the place its parent gives it: a dict of sides (as for `pad`) with the number of positions. The parent lays the child out without them, then the child grows by them, so an upper floor with `out={"north": 1}` overhangs the floor below by one. `dx`/`dy`/`dz` are the child's full size, `out` included. A child whose `out` equals its size takes no room in the parent and lies wholly outside it (a chimney stack on an outside wall).
- Parts must not share positions. Two parts that overlap are a problem unless one is inside the other in the tree, or one of them (or a part around it) has `overlap=True` (a rug under a table). This holds across the whole tree, so a part that sticks out into a cousin is found. Do not use `overlap=True` to silence a problem: it also hides the next thing placed there.
- `group=True` makes a part the shape of its children (an L-shaped corridor, a room with a bay): it claims their positions with its `pad` around them, and not the rest of its box, which other parts may use. A space in a group only positions its siblings. See "Parts made of several boxes".
- `empty=True` marks positions planned to stay unfilled, such as the floor in front of a door. Two empty parts may share positions; an empty part and any other part may not. It is about the plan only: layout never looks at blocks.
- Nothing is rounded. Anything that does not fit exactly is a problem, reported with sizes or moves that would work.

## Parts made of several boxes

A `group` with a `pad` has walls that follow its outline, so a room that is not one box is still one part:

```python
floor = layout.Part("floor", dx=16, dy=5, dz=12)
corridor = floor.add("corridor", group=True, pad={"sides": 1, "down": 1})      # an L
corridor.add("west", dx=2)
corridor.add("south", dx=12, dz=2, align={"x": "end", "z": "end"})
room = floor.add("room", dx=12, dz=8, align={"x": "end"}, pad={"sides": 1, "down": 1})
plan = floor.solve()
plan[corridor].inner            # c below: a Volume, the two legs as one space
plan[corridor].shell            # the # around them: the walls and the floor slab of the L
```

```
################
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc#############
#cc#############
#cccccccccccccc#
#cccccccccccccc#
################
```

The children are the inside of the room; do not give them a `pad`. A bay that juts out is a child with `out`, and it opens into the room without cutting a wall:

```python
upper = house.add("upper", group=True, pad={"sides": 1, "down": 1})
upper.add("main")
upper.add("bay", dx=4, dz=2, out={"north": 2}, align={"x": "center"})
```

## Relations

`part.require(*rules)` states relations between two parts. `solve()` checks them; they move nothing. It returns the part, so it can be chained.

| Rule | Holds when |
| --- | --- |
| `inside(a, b, axes="xyz")` | `a` lies within the inside of `b`, without its pad, along those axes. |
| `level(a, b, side="down")` | `a` and `b` have that side (`north`, `east`, `south`, `west`, `up`, `down`) at the same coordinate. |
| `centered(a, b, axis)` | `a` and `b` have the same middle along the axis. |
| `touching(a, b)` | `a` and `b` share a face without overlapping. |

- `a` and `b` are each a handle, a path under the part `require` was called on (or a name unique under it, or that part's own name), a solved node, or a `Box`. A solved node or a `Box` relates the plan to another plan or to boxes made elsewhere; a `Box` is read in its own frame.
- A handle must be under the part `require` was called on (that part itself counts); otherwise `solve()` reports a problem such as `house: require(Part('other')): Part('other') is not under house.`
- `part.inner` refers to the inside of a part, without its pad: `level(door, room.inner, "down")` stands the door on the floor, `level(bed, room.inner, "north")` puts the bed against the north wall. `inside` always means the inside of `b`; the other rules compare whole parts, walls included, unless given `.inner`.
- Relations compare the real positions: a part in the empty corner of an L-shaped group is not inside it. What sticks out of a part does not count: a chimney does not change where a wall is. They are checked only when the tree has no other problem, because positions are meaningless before that; a wrong path in a rule is reported at that point too.
- A plain `Volume` is not accepted: `TypeError("inside() relates boxes, and this Volume is not one box: pass volume.bounds or one of volume.boxes")`.

## Solving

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

## Solved nodes

A solved node is read-only: it has no `add`, `require` or `solve`, and assigning to any member raises `AttributeError("a solved node is read-only")`.

| Member | Result |
| --- | --- |
| `.name`, `.path` | Its name (`None` for an unnamed part) and its `/`-joined path from the root. |
| `.size` | `(dx, dy, dz)`. |
| `.box` | The whole box. `None` for a part that solved to no positions (a free space with nothing left). |
| `.inner` | The box inside the pad. For a `group` the union of its children, a `Volume` (a `Box` when it is one box; `.layer(y)` works on both, `.floor()` on a `Box` only). |
| `.bounds` | The box together with every descendant that sticks out of it. |
| `.gaps` | A tuple of the Boxes between neighbouring children. |
| `.shell` | The pad positions as a `Volume`: `box - inner`, or for a `group` the pad around its children. Empty without a pad. |
| `.volume` | The positions of the part and everything below it, as a `Volume`, including what sticks out (an overhang, a bay). For a `group`, its children and the pad around them. The empty `Volume` when `.box` is `None`. |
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

## Errors

`solve()` collects every problem before raising `LayoutError` (a `BuildexError` and a `ValueError`). `.problems` is the list of messages; the exception text is the list joined by newlines. Each message names the part by path and, where one exists, a fix:

```
house/upper/room: count 4 with gap 1 does not fill 20 cells along x. 20 cells with gap 1 divide as: 1 x 20, 3 x 6, 7 x 2. Or make house/upper/room 19 or 23 along x (now 20): it has no dx of its own, its size comes from house.
```

Bad arguments (an unknown axis or side, a name containing `/`, a non-`int` size, `add` on a row) raise `LayoutError`, `TypeError` or `AttributeError` at the call that made them, not at `solve()`.

## Using the plan

Solving uses boxes only. Volumes come in on the result: `shell`, `volume` and `gaps` give the positions a script would otherwise compute by hand.

```python
"""A two-room L-shaped cottage planned with layout and built from the plan."""
from buildex import Volume, fill, layout, region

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

## Showing the plan

Before building, show the plan to the player: add `save_layout(plan)` after `solve()` and run with `--preview`. Each named part appears in the world as a box with its name, and no block is placed.

- `save_layout(plan)` saves the part and everything under it by path: `house`, `house.upper`, `house.upper.room.room2` (a row is a part too). `depth=1` saves only the part and its children, `depth=0` only the part. Save one node to show a detail: `save_layout(plan[upper])`.
- Unnamed parts, spaces and parts without positions are left out. Names are lowercased and every character outside `a-z 0-9 _ -` becomes `_` (`Ground Floor` is `ground_floor`); two parts that get the same region name raise `RegionError`, as does a name longer than 64 characters.
- To save two plans in one script, give their roots different names.
