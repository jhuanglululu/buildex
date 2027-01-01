# layout

`buildex.layout` plans a build as a tree of named parts, solves their sizes and positions exactly, and returns a `Box` for every part. It places nothing and reads nothing; build with ordinary calls on the boxes it returns. It computes boxes only: whether the build looks right is still decided by looking at pictures.

Plan everything that connects rooms, doors and stairs above all, in the same tree as the rooms and the furniture. Say with `require` where each end has to be, and `solve()` finds the place, or tells you that there is none. Do not work out the position of a door or a staircase yourself: that is how a door ends up behind a wardrobe and a staircase in the wrong room.

```python
from buildex import layout
from buildex.layout import inside, level

WALLS = {"sides": 1, "down": 1}
floor = layout.Part("floor", axis="x", dx=18, dy=5, dz=9)
hall = floor.add("hall", dx=7, pad=WALLS)
bedroom = floor.add("bedroom", pad=WALLS)            # dx free: 18 - 7 = 11
bedroom.add("wardrobe", dx=1, dy=3, dz=5)            # against the wall to the hall

door = floor.add_floating("door", axis="x", dy=2, dz=1)
near = door.add("near", dx=1, empty=True)            # the position in front of it, in the hall
door.add("opening")                                  # dx free: as long as the walls are thick
far = door.add("far", dx=1, empty=True)              # the position behind it, in the bedroom
floor.require(inside(near, hall), inside(far, bedroom), level(door, hall.inner, "down"))

plan = floor.solve()
plan[door].box                                       # by handle: Box(5, 1, 6, 8, 2, 6)
plan["door/opening"].box                             # by path:   Box(6, 1, 6, 7, 2, 6)
print(plan.dump())
```

```
floor                    18x5x9     0 0 0 .. 17 4 8
  hall                   7x5x9      0 0 0 .. 6 4 8
  bedroom                11x5x9     7 0 0 .. 17 4 8
    wardrobe             1x3x5      8 1 1 .. 8 3 5
  door                   4x2x1      5 1 6 .. 8 2 6
    near                 1x2x1      5 1 6 .. 5 2 6
    opening              2x2x1      6 1 6 .. 7 2 6
    far                  1x2x1      8 1 6 .. 8 2 6
```

The door went to z 6, past the wardrobe. With a wardrobe of `dz=7` there is no place left, and `solve()` raises:

```
LayoutError: floor/door: 7 places satisfy its rules, and each overlaps floor/bedroom/wardrobe. Move or shorten what is in the way. A part that door may pass through must be named by an inside rule.
```

## Declaring the tree

- `layout.Part(name=None, *, axis=None, dx=None, dy=None, dz=None, pad=0, gap=0, align="start", out=0, overlap=False, group=False, empty=False)` makes a root.
- `part.add(name=None, **options)` makes a child with the same options and returns it. The returned part is the child's handle, for lookups and rules. Children are made this way only; the constructor takes none.
- `part.add(other_part, name=None)` adds a copy of a part made elsewhere (for example a helper that returns a furnished room), with its children and its `require` rules, and returns the copy; `name` renames the copy. Rules inside the copied part that refer to parts inside it refer to the copies. Later changes to `other_part` do not change copies already added. Add the same part twice to get two independent copies.
- `part.add_floating(name=None, **options)` and `part.add_floating(other_part, name=None)` add a part whose place the rules decide: see "Floating parts".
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

Rooms that each have a `pad` have walls 2 thick between them. For walls 1 thick, give the `pad` to the floor and a `gap=1` to it, and none to the rooms. The walls between the rooms are then the positions no room claims, and doors pass through them like through any wall:

```python
floor = layout.Part("floor", axis="x", dx=18, dy=5, dz=9, pad={"sides": 1, "down": 1}, gap=1)
hall, bedroom = floor.add("hall", dx=6), floor.add("bedroom")
plan = floor.solve()
partitions = plan[floor].inner - plan[hall].volume - plan[bedroom].volume     # also right around an L
walls = plan[floor].shell | partitions
```

## Floating parts

`part.add_floating(...)` takes what `add` takes and returns the handle. The part lies somewhere within the box of the part it was added to, which makes no room for it. Its sections are ordinary children. Use it for whatever belongs to no single room (doors, stairs, a flue, a water channel) and for furniture that only has to stand somewhere.

- It may pass through the parts that its `inside` rules name, the parts around those, and their walls and slabs. **Everything else is in its way**: other rooms, the children of the rooms it may enter, other floating parts. So stairs to the hallway keep out of the bedroom by themselves. Spaces are not in the way.
- Without an `inside` rule on all three axes it stays inside the part it was added to. A table needs no rule.
- A floating part cannot be in another one. Relate the two with a rule.
- `align` picks among the places that are left: `"start"` the lowest (the default), `"end"` the highest, `"center"` the middle one, or a dict per axis. y is picked first, then z, then x. An int offset in the dict fixes the position, counted from the inside of the part it was added to. A door with the default ends up in a corner of the wall; give it `align={"z": "center"}` to have it in the middle.
- A size that is free and does not follow from the children is the smallest that works, like the `dx` of the door above.
- Parts are placed in the order of `dump()`, which lists the floating parts of `house` before those of the `site` around it. A first choice that leaves no place for a later part is changed, but otherwise an earlier part takes its preferred place and a later one goes around it: a window can push a staircase away from its wall. Say where the parts that matter most have to be (`level(stairs, corridor.inner, "west")`), and add doors and stairs before windows and furniture.
- A part without `group=True` claims its whole box. Give a part whose sections differ in height `group=True`, such as a cabinet with a free strip in front of it: otherwise it also claims the air above the cabinet, and nothing can hang there.
- Added to a group, a floating part stays within the real shape: a bench in an L-shaped corridor is never in the corner.

### Recipes

A door through a wall, on the axis it is walked through. Put it in a function; `a` is the room on the west or north side:

```python
def add_door(host, name, a, b, axis, width=1, **options):
    across = "dz" if axis == "x" else "dx"
    along = "dx" if axis == "x" else "dz"
    door = host.add_floating(name, axis=axis, dy=2, **{across: width}, **options)
    near = door.add("near", empty=True, **{along: 1})
    door.add("opening")
    far = door.add("far", empty=True, **{along: 1})
    host.require(inside(near, a), inside(far, b), level(door, a.inner, "down"))
    return door
```

Stairs, climbing `north`, `east`, `south` or `west` by `rise` blocks, the height from floor to floor. Each step keeps the 3 positions above it free:

```python
def add_stairs(host, name, low, high, rise, climb="east", width=1, **options):
    axis = "x" if climb in ("east", "west") else "z"
    along, across = ("dx", "dz") if axis == "x" else ("dz", "dx")
    sections = [("entry", dict(dy=3, empty=True))]
    sections += [(f"step{i}", dict(dy=4, align={"y": i})) for i in range(rise)]
    sections += [("top", dict(dy=3, align={"y": rise}, empty=True))]
    if climb in ("west", "north"):                   # children run from west to east, north to south
        sections.reverse()
    stairs = host.add_floating(name, axis=axis, group=True, **options)
    part = {key: stairs.add(key, **{along: 1, across: width}, **rest) for key, rest in sections}
    host.require(inside(part["entry"], low), level(part["entry"], low.inner, "down"),
                 inside(part["top"], high), level(part["top"], high.inner, "down"))
    return stairs
```

The block of a step goes at the bottom of its box: `plan["stairs/step0"].box.floor()`. Cut the slab with `shell - plan["stairs"].volume`. The hole in the upper floor needs a railing on its open sides, or a place against a wall: `level(stairs, high.inner, "west")`.

A window: a pane in the outside wall and a free strip inside, which keeps tall furniture from standing in front of it. Here in the south wall of `host`, seen from `room`; `y` is its lowest row, counted from the bottom of `host`:

```python
def add_window(host, name, room, y, width=2, height=2, align="center"):
    window = host.add_floating(name, axis="z", dx=width, dy=height, align={"x": align, "y": y})
    view = window.add("view", dz=1, empty=True)
    window.add("pane", dz=1)                         # for a north wall, add the pane first
    host.require(inside(view, room), level(window, host, "south"))
    return window
```

Furniture that stands together, against a wall:

```python
bed = bedroom.add_floating("bed", dx=2, dy=1, dz=3)
stand = bedroom.add_floating("stand", dx=1, dy=1, dz=1)
bedroom.require(level(bed, bedroom.inner, "south"), touching(bed, stand), level(bed, stand, "south"))
```

A flue from a hearth up through the floor above, with a `chase` planned there for it. The height between its ends is free:

```python
chase = upper.add("chase", dx=3)                     # a part of the upper floor, beside its rooms
flue = house.add_floating("flue", axis="y", dx=1, dz=1)
hearth = flue.add("hearth", dy=2)
flue.add("shaft")
top = flue.add("top", dy=1)
house.require(inside(hearth, kitchen), level(hearth, kitchen.inner, "down"),
              inside(top, chase), level(top, chase, "up"))
```

The same shape serves everything with two ends, such as a light shaft or a channel between two rooms: one section for each end, a free section between them, and a rule for each end.

## Relations

`part.require(*rules)` states relations between two parts, and returns the part, so it can be chained. `solve()` satisfies them or reports a problem.

| Rule | Holds when |
| --- | --- |
| `inside(a, b, axes="xyz")` | `a` lies within the inside of `b`, without its pad, along those axes. |
| `level(a, b, side="down")` | `a` and `b` have that side (`north`, `east`, `south`, `west`, `up`, `down`) at the same coordinate. |
| `centered(a, b, axis)` | `a` and `b` have the same middle along the axis. |
| `touching(a, b)` | `a` and `b` share a face without overlapping. |

Rules decide the places of floating parts, and free sizes:

```python
house = layout.Part("house", axis="y", dx=18, dz=9)
ground = house.add("ground", axis="x", dy=4)
upper = house.add("upper", axis="x", dy=4)
lobby, kitchen = ground.add("lobby"), ground.add("kitchen")          # both free
hallway, room = upper.add("hallway", dx=7), upper.add("room")
house.require(level(lobby, hallway, "east"))                         # the walls line up
house.solve()[lobby].size                                            # (7, 4, 9), not half of 18
```

- Free children share equally when that satisfies the rules. Otherwise the children a rule names, and the parts around those, get the sizes nearest to equal that do; the free ones no rule names share the rest equally. Parts inside a row stay equal.
- Rules never change what is set: a size, an offset, a `pad`, the order of children.
- `part.inner` refers to the inside of a part, without its pad: `level(door, room.inner, "down")` stands the door on the floor, `level(bed, room.inner, "north")` puts the bed against the north wall. `inside` always means the inside of `b`; the other rules compare whole parts, walls included, unless given `.inner`.
- Relations compare the real positions: a part in the empty corner of an L-shaped group is not inside it. What sticks out of a part does not count: a chimney does not change where a wall is.
- `a` and `b` are each a handle, `part.inner`, a path under the part `require` was called on (or a name unique under it, or that part's own name), a solved node, or a `Box`. A solved node or a `Box` relates the plan to another plan or to boxes made elsewhere; a `Box` is read in its own frame.
- A handle must be under the part `require` was called on (that part itself counts); otherwise `solve()` reports a problem such as `house: require(Part('other')): Part('other') is not under house.` Add rules between rooms to the part around both. A rule cannot name the children of a row that is inside a floating part.
- A plain `Volume` is not accepted: `TypeError("inside() relates boxes, and this Volume is not one box: pass volume.bounds or one of volume.boxes")`.

## Solving

`part.solve(at=(0, 0, 0), on=None, *, unique=False)` solves the tree under `part` and returns the solved root, a `layout.Solved`.

- `at` is the minimum corner, in the frame active when `solve()` is called. The plan's boxes are in that frame.
- `on` is a `Box` the root must fill exactly (a wall slab, a room of another plan); `at` is then ignored. The plan's boxes are in `on`'s frame, whatever frame is active. A size the root sets that differs from `on` is a problem. A `Volume` that is not one box raises `TypeError("solve(on=) takes a Box, and this Volume is not one box: pass volume.bounds or one of volume.boxes")`.

- The same description always gives the same plan. `unique=True` raises `LayoutError` when floating parts have more than one place. The message says which can be where, and `.plans` of the error iterates over every plan, the default one first. It is lazy, and there can be very many: use `itertools.islice`, and compare them by what you care about.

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
| `.children`, `.walk()` | A tuple of child nodes, the floating parts last; every node below, itself first. |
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

`solve()` collects the problems before raising `LayoutError` (a `BuildexError` and a `ValueError`). `.problems` is the list of messages; the exception text is the list joined by newlines. Each message names the part by path and, where one exists, a fix:

```
house/upper/room: count 4 with gap 1 does not fill 20 cells along x. 20 cells with gap 1 divide as: 1 x 20, 3 x 6, 7 x 2. Or make house/upper/room 19 or 23 along x (now 20): it has no dx of its own, its size comes from house.
```

When rules cannot be satisfied, the message names the smallest set that conflicts, or what is in the way:

```
floor/door: no place in floor satisfies these rules together:
  inside(floor/door/near, floor/hall)
  level(floor/door, floor/hall, "down")
```

Here `level` names the whole hall, whose lowest position is its floor slab; `hall.inner` was meant. Change the plan as the message says. Do not answer it with `overlap=True` or by placing the door by hand: the problem is then built into the house.

`stopped after ... steps` means that a plan may exist and was not found in reasonable time. Decide more: `level` and `centered` rules, offsets and sizes narrow the search most.

Bad arguments (an unknown axis or side, a name containing `/`, a non-`int` size, `add` on a row) raise `LayoutError`, `TypeError` or `AttributeError` at the call that made them, not at `solve()`.

## Using the plan

Solving uses boxes only. Volumes come in on the result: `shell`, `volume` and `gaps` give the positions a script would otherwise compute by hand.

```python
"""A two-room L-shaped cottage planned with layout and built from the plan."""
from buildex import fill, get_block, layout, region
from buildex.layout import inside, level

WALLS = {"sides": 1, "down": 1}
site = layout.Part("site", dx=14, dy=5, dz=13)
house = site.add("house", axis="z", group=True, dz=12, align={"z": "end"})     # an L
hall = house.add("hall", dz=6, pad=WALLS)
kitchen = house.add("kitchen", dx=7, dz=6, pad=WALLS)
kitchen.add_floating("table", dx=3, dy=1, dz=2, align={"x": "center", "z": "center"})
yard = site.add("yard", dz=1, empty=True)                                  # in front of the house


def add_door(name, a, b, **options):
    """A door walked through from north to south, from a to b."""
    door = site.add_floating(name, axis="z", dx=1, dy=2, **options)
    near = door.add("near", dz=1, empty=True)
    door.add("opening")
    far = door.add("far", dz=1, empty=True)
    site.require(inside(near, a), inside(far, b), level(door, hall.inner, "down"))


add_door("front", yard, hall, align={"x": "center"})
add_door("inner", hall, kitchen, align={"x": "center"})
plan = site.solve()
doors = [plan["front/opening"].box, plan["inner/opening"].box]

with region(plan[house].volume):                      # the L, not its bounding box
    for room in (hall, kitchen):
        fill(plan[room].shell.difference(*doors), "stone_bricks")     # walls and floor
    fill(plan["table"].box, "oak_planks")

blocked = [p for name in ("front", "inner") for p in plan[name].box if not get_block(*p).is_air]
if blocked:
    raise RuntimeError(f"something stands in a doorway: {blocked}")     # nothing is committed
```

- Layout never looks at blocks. What you place later can still close a doorway, so end the script with a check like the one above: read the positions of every opening and decide what may be there (`get_block(*p).is_air`, or a door: `"minecraft:doors" in get_block(*p).tags`). Raise to commit nothing, or print to go on. Reads see the placements of the run.
- `Volume(*node.gaps)` is every partition between a node's children, for example the posts between the bays of a row.
- `plan[house].volume.layer(y)` is the L-shaped slice at height `y`; `layer.expanded(1, 0, 1) - layer` is the ring of eaves around it.
- `Volume(*(c.box for c in node.children))` raises `TypeError` when a child solved to no positions (its `.box` is `None`); use `c.volume` to include such children.

## Showing the plan

Before building, show the plan to the player: add `save_layout(plan)` after `solve()` and run with `--preview`. Each named part appears in the world as a box with its name, and no block is placed.

- `save_layout(plan)` saves the part and everything under it by path: `house`, `house.upper`, `house.upper.room.room2` (a row is a part too). `depth=1` saves only the part and its children, `depth=0` only the part. Save one node to show a detail: `save_layout(plan[upper])`.
- Unnamed parts, spaces and parts without positions are left out. Names are lowercased and every character outside `a-z 0-9 _ -` becomes `_` (`Ground Floor` is `ground_floor`); two parts that get the same region name raise `RegionError`, as does a name longer than 64 characters.
- To save two plans in one script, give their roots different names.
