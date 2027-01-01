"""Plan a build as a tree of named parts, solve their sizes and positions exactly, and get a Box
for every part. It places nothing and reads nothing.

    from buildex import layout
    from buildex.layout import inside, level

    walls = {"sides": 1, "down": 1}
    floor = layout.Part("floor", axis="x", dx=18, dy=5, dz=9)
    hall = floor.add("hall", dx=7, pad=walls)
    bedroom = floor.add("bedroom", pad=walls)               # dx free: 18 - 7 = 11
    bedroom.add("wardrobe", dx=1, dy=3, dz=5)
    door = floor.add_floating("door", axis="x", dy=2, dz=1)
    near = door.add("near", dx=1, empty=True)
    door.add("opening")                                     # free: as long as the walls are thick
    far = door.add("far", dx=1, empty=True)
    floor.require(inside(near, hall), inside(far, bedroom), level(door, hall.inner, "down"))

    plan = floor.solve(at=(0, 0, 0))
    plan[door].box                  # by handle: at z 6, past the wardrobe
    plan["door/opening"].box        # or by path
    print(plan.dump())

Rules
- A part with an `axis` lays its children end to end along it: x runs west to east, y bottom
  to top, z north to south. On the other two axes a child without a size fills the parent, and
  a child with a size is positioned by its `align`.
- A part without an axis positions each child on all three axes by the child's own size and
  `align`.
- A size (dx, dy, dz) is a number or left free. Along the parent's axis, a free child whose own
  children run along the same axis and all have sizes is their sum; every other free child
  shares the remaining positions equally. A free root is sized from its children: the sum along
  its axis, the largest child across it.
- `pad` is the shell around the children (walls, floor slab): an int for all six sides, or a
  dict with north/south/east/west/up/down, "sides" (the four walls) or "all".
- `gap` is the number of positions between neighbouring children (partition walls, posts).
- `align` positions a sized child across the parent: "start" (west, bottom, north), "center"
  or "end". A dict sets it per axis, where a value may also be an int offset from the start:
  align={"x": "center", "y": 2}.
- `out` makes a child stick out of the place its parent gives it: a dict of sides (as for pad)
  with the number of positions. The parent lays the child out without them, then the child
  grows by them. dx/dy/dz are the child's full size, `out` included. A child whose `out` equals
  its size takes no room in the parent and lies wholly outside it.
- Parts must not share positions, unless one is inside the other in the tree, or one of them
  (or a part around it) has overlap=True. This holds across the whole tree.
- group=True makes a part the shape of its children: it claims their positions, with its pad
  around them, and not the rest of its box. Other parts may use the rest. A space in a group
  claims nothing.
- empty=True marks positions planned to stay unfilled. Two empty parts may share positions.
- add_floating() adds a part that the rules of require() place. It may pass through the parts
  its inside rules name, and is otherwise kept apart from every other part.
- Rules also decide the free sizes of the parts they name when equal shares do not satisfy them.
  They never change a size, offset or order that is set.
- Nothing is rounded. Anything that does not fit exactly is a problem; solve() raises
  LayoutError with the problems and sizes or moves that would work.
"""
from . import _core, _layout_search
from ._region import Box, Volume, _SIDES, _combine, _make, _point
from .errors import LayoutError

__all__ = ["Part", "Row", "Solved", "LayoutError", "inside", "level", "centered", "touching"]

AXES = ("x", "y", "z")
_INDEX = {"x": 0, "y": 1, "z": 2}
_WORD = {"x": "dx", "y": "dy", "z": "dz"}

# Side names are those of _region._SIDES: name -> (axis index, -1 for the min side or +1 for the
# max side). The lookups below are derived from it.
_SIDE = {name: (AXES[index], 0 if sign < 0 else 1) for name, (index, sign) in _SIDES.items()}
_LOW = {AXES[index]: name for name, (index, sign) in _SIDES.items() if sign < 0}
_HIGH = {AXES[index]: name for name, (index, sign) in _SIDES.items() if sign > 0}
_TOWARD = {a: (_LOW[a], _HIGH[a]) for a in AXES}
_WALLS = tuple(name for name, (index, _) in _SIDES.items() if index != 1)


def _pad(pad):
    """Six sides from a pad or out option: an int for all six, or a dict of sides."""
    out = dict.fromkeys(_SIDES, 0)
    if isinstance(pad, int) and not isinstance(pad, bool):
        pad = {"all": pad}
    if not isinstance(pad, dict):
        raise TypeError(f"pad and out take an int or a dict of sides, got {type(pad).__name__}")
    for key, n in pad.items():
        if key == "all":
            keys = tuple(_SIDES)
        elif key == "sides":
            keys = _WALLS
        elif key in _SIDES:
            keys = (key,)
        else:
            raise LayoutError(f"Unknown pad side {key!r}; valid: {', '.join(_SIDES)}, sides, all")
        _core.check_int(n, f"pad {key}")
        for k in keys:
            out[k] = n
    return out


def _candidates(v):
    if v is None:
        return None
    return [v] if isinstance(v, int) else list(v)


# Description ---------------------------------------------------------------------------------

_OPTIONS = ("name", "axis", "dx", "dy", "dz", "pad", "gap", "align", "out", "overlap", "group",
            "empty")


def _checked(key, value):
    """An option value, checked."""
    if key == "name":
        if value is None:
            return None
        if not isinstance(value, str):
            raise TypeError(f"a part name must be a string, got {type(value).__name__}")
        if not value or "/" in value:
            raise LayoutError(f"A part name must be non-empty and cannot contain '/', got "
                              f"{value!r}")
    elif key == "axis":
        if value not in (None, "x", "y", "z"):
            raise LayoutError(f"axis must be 'x', 'y' or 'z', got {value!r}")
    elif key in ("dx", "dy", "dz"):
        if value is not None:
            _core.check_int(value, key)
    elif key == "gap":
        _core.check_int(value, key)
    elif key in ("pad", "out"):
        _pad(value)
    elif key == "align":
        if isinstance(value, int):
            raise TypeError(f"align takes 'start', 'center', 'end' or a dict per axis; for an "
                            f"offset name the axis, for example align={{'x': {value}}}")
    return value


class Part:
    """Part(name=None, *, axis=None, dx=None, dy=None, dz=None, pad=0, gap=0, align="start",
    out=0, overlap=False, group=False, empty=False): a part of a plan, here a root. Children are made with
    add(), add_space() and add_row(); each returns the child, which is its handle.

    The options are also attributes and can be changed later; solve() reads them when called."""

    _options = _OPTIONS

    def __init__(self, name=None, *, axis=None, dx=None, dy=None, dz=None, pad=0, gap=0,
                 align="start", out=0, overlap=False, group=False, empty=False):
        object.__setattr__(self, "_children", [])
        object.__setattr__(self, "_floating", [])
        object.__setattr__(self, "_rules", [])
        object.__setattr__(self, "_handles", frozenset({self}))
        values = dict(name=name, axis=axis, dx=dx, dy=dy, dz=dz, pad=pad, gap=gap, align=align,
                      out=out, overlap=overlap, group=group, empty=empty)
        for key, value in values.items():
            setattr(self, key, value)

    def __setattr__(self, key, value):
        if key not in self._options:
            raise AttributeError(f"{type(self).__name__} has no option {key!r}; options: "
                                 f"{', '.join(self._options)}")
        object.__setattr__(self, key, _checked(key, value))

    def __repr__(self):
        return f"{type(self).__name__}({self.name!r})" if self.name else f"{type(self).__name__}()"

    # Children ---------------------------------------------------------------------------

    def add(self, part=None, name=None, **options):
        """add(name=None, **options) makes a child with the options of Part and returns it.
        add(other_part, name=None) adds a copy of a part made elsewhere, with its children and
        rules, and returns the copy; name renames the copy."""
        child = self._made("add", part, name, options)
        self._children.append(child)
        return child

    def add_floating(self, part=None, name=None, **options):
        """Add a part whose place the rules decide, anywhere within this part, which makes no room
        for it: a door, a staircase, a table. Takes what add() takes and returns the handle.

        It may pass through the parts that its inside rules name, the parts around those and
        their pads; everything else is in its way. Without such a rule it is inside this part.
        align picks among the places that are left. A size that is free and does not follow from
        its children is the smallest that works."""
        child = self._made("add_floating", part, name, options)
        self._floating.append(child)
        return child

    @staticmethod
    def _made(call, part, name, options):
        """The child that the arguments of add() or add_floating() describe."""
        if isinstance(part, Part):
            if options:
                raise TypeError(f"{call}(part) takes only name=, got {', '.join(options)}")
            child = _copy(part)
            if name is not None:
                child.name = name
            return child
        if part is not None and name is not None:
            raise TypeError(f"{call}() takes the name once")
        return Part(part if part is not None else name, **options)

    def add_space(self, n=None):
        """Add an unnamed child of n positions along this part's axis; free when n is omitted.
        Two free spaces around a child centre it. Returns the space."""
        if n is not None:
            _core.check_int(n, "n")
        child = _Space(n)
        self._children.append(child)
        return child

    def add_row(self, name, *, count=None, size=None, gap=0, axis=None, **options):
        """Add a row of equal children name0, name1, ... along axis (default: this part's axis)
        and return it. Give count, size or both; either may be a list of candidates tried in
        order. row.item is the part every child is a copy of."""
        child = Row(name, count=count, size=size, gap=gap, axis=axis, **options)
        self._children.append(child)
        return child

    # Rules and solving ------------------------------------------------------------------

    @property
    def inner(self):
        """The inside of this part, without its pad, for a rule: level(bed, room.inner, "north")
        puts the bed against the north wall of room."""
        return _Inner(self)

    def require(self, *rules):
        """Relations between parts under this part that solve() has to satisfy. They decide the
        places of floating parts, and free sizes that equal shares do not fit. Returns the part."""
        for rule in rules:
            if not isinstance(rule, _Rule):
                raise TypeError(f"require takes rules made by inside, level, centered or "
                                f"touching, got {type(rule).__name__}")
        self._rules.extend(rules)
        return self

    def solve(self, at=(0, 0, 0), on=None, *, unique=False):
        """Solve the tree and return the solved root, a read-only Solved.

        at is the minimum corner, in the frame active now; the plan's boxes are in that frame.
        on is a Box the root must fill exactly; the plan's boxes are then in on's frame.
        The same description always gives the same plan. With unique=True it is a problem when
        floating parts have more than one place, and the error's .plans iterates over every plan.
        Raises LayoutError with the problems found. The description is not changed."""
        if on is not None:
            if not isinstance(on, Box):
                if isinstance(on, Volume):
                    raise TypeError("solve(on=) takes a Box, and this Volume is not one box: "
                                    "pass volume.bounds or one of volume.boxes")
                raise TypeError(f"solve(on=) takes a Box, got {type(on).__name__}")
            frame, at = on._frame, list(on.min)
        else:
            frame, at = _core.frame(), list(_point(at, "at"))
        root, size = _rooted(self, on, frame)

        def search(skip=frozenset(), limit=_layout_search.LIMIT, sizes=None):
            return _layout_search.Search(root, at, size, inside, _Ref, skip, limit, sizes)
        return _layout_search.solve(search, unique,
                                    _Plans(self, at, on, frame) if unique else ())


def _rooted(part, on, frame):
    """The tree of nodes for a root part, and the size of the root."""
    errors = []
    root = _build(part, None, errors, frame)
    if on is not None:
        for a in AXES:
            i = _INDEX[a]
            if root.want[i] not in (None, on.size[i]):
                errors.append(f"{root.path}: {_WORD[a]}={root.want[i]} but the box it is "
                              f"solved on is {on.size[i]}.")
            root.want[i] = on.size[i]
        root.pinned = True
    size = [root._content(a) for a in AXES]
    errors += [root._why_free(a) for a, v in zip(AXES, size) if v is None]
    if None in size:
        raise LayoutError(dict.fromkeys(errors))
    root.reported = errors                      # found before any place is known
    return root, size


class _Plans:
    """Every plan of a description as it is now, solved one at a time while iterating."""

    def __init__(self, part, at, on, frame):
        self._part, self._at, self._on, self._frame = _copy(part), at, on, frame

    def __iter__(self):
        root, size = _rooted(self._part, self._on, self._frame)

        def search(limit=_layout_search.LIMIT):
            return _layout_search.Search(root, self._at, size, inside, _Ref, limit=limit)
        return _layout_search.every(search)


class Row(Part):
    """Row(name, *, count=None, size=None, gap=0, axis=None, **options): a row of equal
    children name0, name1, ... along axis, here a root. Give count, size or both; either may be
    a list of candidates tried in order. Without size, row.item's own size along the axis is
    used.

    row.item is the part every child is a copy of: add to it to put the same parts in each
    child."""

    _options = _OPTIONS + ("count", "size")

    def __init__(self, name, *, count=None, size=None, gap=0, axis=None, **options):
        if name is None:
            raise TypeError("a row needs a name: its children are named name0, name1, ...")
        object.__setattr__(self, "_item", Part())
        super().__init__(name, axis=axis, gap=gap, **options)
        self.count = count
        self.size = size

    @property
    def item(self):
        """The part every child of the row is a copy of."""
        return self._item

    def add(self, *args, **kwargs):
        raise LayoutError("The children of a row are copies of row.item; add to row.item.")

    add_space = add_row = add_floating = add


class _Space(Part):
    """An unnamed child of n positions along its parent's axis; free when n is None."""

    _options = _OPTIONS + ("n",)

    def __init__(self, n=None):
        super().__init__()
        self.n = n

    def __repr__(self):
        return "Space()" if self.n is None else f"Space({self.n})"

    def add(self, *args, **kwargs):
        raise LayoutError("A space has no children.")

    add_space = add_row = add_floating = add


def _copy(part):
    """A copy of a part's subtree. Rules in it that refer to parts in it refer to the copies.
    Every copy keeps the handles of the part it copies, so they find it in a solved tree."""
    copies = {}

    def copy(old):
        new = object.__new__(type(old))
        for key in old._options:
            value = getattr(old, key)
            if isinstance(value, (dict, list)):     # pad, out, align, count, size
                value = type(value)(value)
            object.__setattr__(new, key, value)
        object.__setattr__(new, "_handles", old._handles | {new})
        object.__setattr__(new, "_children", [copy(c) for c in old._children])
        object.__setattr__(new, "_floating", [copy(c) for c in old._floating])
        if isinstance(old, Row):
            object.__setattr__(new, "_item", copy(old._item))
        copies[old] = new
        return new

    root = copy(part)
    for old, new in copies.items():
        object.__setattr__(new, "_rules", [rule._mapped(copies) for rule in old._rules])
    return root


# Relations -----------------------------------------------------------------------------------

class _Inner:
    """The inside of a part, as a rule refers to it."""

    def __init__(self, part):
        self.part = part

    def __repr__(self):
        return f"{self.part!r}.inner"


def _lookup(node, ref, part_of):
    """The node under node for a handle, a path, or a name that is unique under it. part_of
    gives the part a node was made from."""
    if isinstance(ref, Part):
        found = [n for n in node.walk() if ref in part_of(n)._handles]
        if not found:
            raise KeyError(f"{ref!r} is not under {node.path}.")
        if len(found) > 1:
            raise KeyError(f"{ref!r} was copied, so it has {len(found)} solved nodes under "
                           f"{node.path}: {', '.join(n.path for n in found)}. Look it up "
                           f"under a node that holds one of them.")
        return found[0]
    if not isinstance(ref, str):
        raise TypeError(f"look up a part by handle or path, got {type(ref).__name__}")
    root = node
    for n, name in enumerate(ref.split("/")):
        if n == 0 and name == root.name and not any(
                c.name == name for c in root.walk() if c is not root):
            continue                                  # a path may start at the node itself
        direct = [c for c in node.members if c.name == name]
        found = direct or [d for d in node.walk() if d.name == name and d is not node]
        if len(found) != 1:
            names = sorted({d.name for d in node.walk() if d.name and d is not node})
            why = "no" if not found else f"{len(found)}"
            raise KeyError(f"{why} node named {name!r} under {node.path}; names: "
                           f"{', '.join(names)}")
        node = found[0]
    return node


class _Ref:
    """One side of a rule in a tree being solved: the whole of a part or its inside, or a box
    that is already fixed."""

    def __init__(self, label, node=None, inner=False, fixed=None):
        self.label, self.node, self.inner, self.fixed = label, node, inner, fixed

    @property
    def volume(self):
        if self.node is None:
            return self.fixed
        return self.node.inside if self.inner else self.node.body


class _Rule:
    """A relation between two parts."""

    def __init__(self, kind, a, b, arg):
        for ref in (a, b):
            if isinstance(ref, Volume) and not isinstance(ref, Box):
                raise TypeError(f"{kind}() relates boxes, and this Volume is not one box: pass "
                                "volume.bounds or one of volume.boxes")
            if not isinstance(ref, (Part, _Inner, str, Solved, Box)):
                raise TypeError(f"{kind}() takes a part, a path, a solved node or a Box, got "
                                f"{type(ref).__name__}")
        self.kind, self.a, self.b, self.arg = kind, a, b, arg

    def _mapped(self, copies):
        def mapped(ref):
            if isinstance(ref, _Inner):
                return _Inner(mapped(ref.part))
            return copies.get(ref, ref) if isinstance(ref, Part) else ref
        return _Rule(self.kind, mapped(self.a), mapped(self.b), self.arg)

    def _refs(self, scope, frame):
        """The two sides as _Refs. scope is the node of the part require() was called on."""
        return (self._ref(scope, self.a, frame, False),
                self._ref(scope, self.b, frame, self.kind == "inside"))

    @staticmethod
    def _ref(scope, ref, frame, inner):
        """inner makes a part stand for its inside, as the second side of inside() does."""
        if isinstance(ref, Box):
            box = Box._of(*ref._in(frame)[0], frame)
            return _Ref(repr(box), fixed=box)
        if isinstance(ref, Solved):
            volume = ref.inner if inner else ref._body
            if not volume:
                raise LayoutError(f"{ref.path}: is empty, so it cannot be used in require().")
            return _Ref(ref.path, fixed=_make(volume._in(frame), frame))
        named = isinstance(ref, _Inner)
        try:
            node = _lookup(scope, ref.part if named else ref, lambda n: n.part)
        except KeyError as e:
            raise LayoutError(f"{scope.path}: require({ref!r}): {e.args[0]}") from None
        return _Ref(f"{node.path}.inner" if named else node.path, node, inner or named)

    @property
    def side(self):
        """The side of a level rule: (axis index, 1 for the high side or 0 for the low one)."""
        axis, high = _SIDE[self.arg]
        return _INDEX[axis], high

    def _problem(self, a, b):
        """A message when the relation does not hold between two placed _Refs, else None."""
        for ref in (a, b):
            if not ref.volume:
                return f"{ref.label}: is empty, so it cannot be used in require()."
        an, bn, av, bv = a.label, b.label, a.volume, b.volume
        ab, bb = av.bounds, bv.bounds
        span = lambda r, ax: (r.min[_INDEX[ax]], r.max[_INDEX[ax]])
        if self.kind == "inside":
            whole = bn
            if b.node is not None and b.node.inside != b.node.body and not bn.endswith(".inner"):
                bn = f"the inside of {bn}"
            bad = []
            for ax in self.arg:
                (al, ah), (bl, bh) = span(ab, ax), span(bb, ax)
                if bl <= al and ah <= bh:
                    continue
                if ah - al > bh - bl:
                    fix = f"{an} is {(ah - al) - (bh - bl)} longer than {bn} there"
                else:
                    move = bl - al if al < bl else bh - ah
                    fix = f"move {an} {abs(move)} {_TOWARD[ax][move > 0]}"
                bad.append(f"along {ax} {an} spans {al}..{ah} and {bn} spans {bl}..{bh} ({fix})")
            if bad:
                return f"{an} is not inside {whole}: " + "; ".join(bad) + "."
            out = _flat(av, self.arg) - _flat(bv, self.arg)
            if not out:
                return None
            where = ", ".join("{} {}..{}".format(ax, *span(out.bounds, ax)) for ax in self.arg)
            return (f"{an} is not inside {whole}: it is within the box around it, but covers "
                    f"positions that do not belong to it ({where}).")
        if self.kind == "level":
            ax, hi = _SIDE[self.arg]
            av, bv = span(ab, ax)[hi], span(bb, ax)[hi]
            if av == bv:
                return None
            return (f"{an} and {bn} are not level on the {self.arg} side: {ax}={av} and {ax}={bv}. "
                    f"Move {an} {abs(bv - av)} {_TOWARD[ax][bv > av]}.")
        if self.kind == "centered":
            ax = self.arg
            d2 = sum(span(bb, ax)) - sum(span(ab, ax))
            if d2 == 0:
                return None
            if d2 % 2:
                return (f"{an} cannot be centered on {bn} along {ax}: their sizes are "
                        f"{ab.size[_INDEX[ax]]} and {bb.size[_INDEX[ax]]}, one odd and one even. "
                        f"Change one of them by 1.")
            return (f"{an} is not centered on {bn} along {ax}. "
                    f"Move {an} {abs(d2) // 2} {_TOWARD[ax][d2 > 0]}.")
        # touching
        if not isinstance(av, Box) or not isinstance(bv, Box):
            if av.overlaps(bv):
                return f"{an} and {bn} do not touch face to face: they overlap."
            if any(av.expanded(*(int(ax == k) for k in AXES)).overlaps(bv) for ax in AXES):
                return None
            return f"{an} and {bn} do not share a face."
        apart = {ax: max(span(ab, ax)[0] - span(bb, ax)[1],
                         span(bb, ax)[0] - span(ab, ax)[1]) - 1 for ax in AXES}
        flush = [ax for ax in AXES if apart[ax] == 0]
        if len(flush) == 1 and all(apart[ax] < 0 for ax in AXES if ax != flush[0]):
            return None
        if all(v < 0 for v in apart.values()):
            deep = ", ".join(f"{-apart[k]} along {k}" for k in AXES)
            return (f"{an} and {bn} do not touch face to face: they overlap ({deep}). Move or "
                    f"shorten one by that much along the axis they should meet on.")
        far = ", ".join(f"{v} apart along {ax}" for ax, v in apart.items() if v > 0)
        return f"{an} and {bn} do not share a face" + (
            f": {far}." if far else ": they only meet at an edge.")


def _flat(volume, axes):
    """The volume projected on the axes: position 0 on every other axis."""
    if axes == "xyz":
        return volume
    keep = [a in axes for a in AXES]
    flat = lambda p: tuple(n if k else 0 for n, k in zip(p, keep))
    return _make(_combine([[(flat(lo), flat(hi)) for lo, hi in volume._parts]], any),
                 volume._frame)


def _axes(axes):
    if not isinstance(axes, str) or not axes or any(a not in _INDEX for a in axes):
        raise LayoutError(f"axes must be letters from 'xyz', got {axes!r}")
    return axes


def inside(a, b, axes="xyz"):
    """a lies within the inside of b (without its pad) along those axes. a and b are each a
    handle, a path under the part require() is called on, a solved node or a Box."""
    return _Rule("inside", a, b, _axes(axes))


def level(a, b, side="down"):
    """a and b have that side (north, east, south, west, up, down) at the same coordinate. Use
    part.inner for the inside of a part: level(door, room.inner) stands the door on the floor."""
    if side not in _SIDE:
        raise LayoutError(f"Unknown side {side!r}; valid: {', '.join(_SIDE)}")
    return _Rule("level", a, b, side)


def centered(a, b, axis):
    """a and b have the same middle along the axis."""
    if axis not in _INDEX:
        raise LayoutError(f"axis must be 'x', 'y' or 'z', got {axis!r}")
    return _Rule("centered", a, b, axis)


def touching(a, b):
    """a and b share a face without overlapping."""
    return _Rule("touching", a, b, None)


# Solving -------------------------------------------------------------------------------------

class _Problem(str):
    """A problem of a node. nodes are the nodes whose sizes and places it comes from."""

    def __new__(cls, node, text, *others):
        problem = super().__new__(cls, f"{node.path}: {text}")
        problem.nodes = (node, *others)
        return problem


def _build(part, parent, errors, frame, name=None):
    """The solver's node for a part and its subtree, with the checks that need the parent.
    name replaces the part's name (the children of a row)."""
    if isinstance(part, _Space):
        node = _SpaceNode(part, parent, frame)
    elif isinstance(part, Row):
        node = _RowNode(part, parent, frame)
    else:
        node = _Node(part, parent, frame)
    if name is not None:
        node.name = name
    node._bind(errors)
    return node


class _Node:
    """A part being solved: a copy of its options, then its place."""
    label = "(part)"
    is_space = is_row = False

    def __init__(self, part, parent, frame):
        self.part = part
        self.parent = parent
        self.frame = frame
        self.name = part.name
        self.axis = part.axis
        self.want = [part.dx, part.dy, part.dz]
        self.pad = _pad(part.pad)
        self.gap = part.gap
        self.align = part.align
        self.out = _pad(part.out)
        self.overlap = part.overlap
        self.group = part.group
        self.empty = part.empty
        self.pinned = False       # the root of solve(on=...): its size cannot change
        self.floating = False     # the rules place it, not its parent
        self.chosen = None        # the size along the parent's axis that the rules decided
        self.children = []
        self.floats = []
        self._bounds = self._body = self._inside = None
        self.size = None
        self.box = None
        self.inner = None
        self.gaps = []

    @property
    def path(self):
        own = self.name or self.label
        return f"{self.parent.path}/{own}" if self.parent else own

    def _bind(self, errors):
        self.children = [_build(c, self, errors, self.frame) for c in self.part._children]
        self.floats = [_build(c, self, errors, self.frame) for c in self.part._floating]
        for c in self.floats:
            c.floating = True
        names = [c.name for c in self.members if c.name is not None]
        for name in dict.fromkeys(n for n in names if names.count(n) > 1):
            errors.append(_Problem(self, f"{names.count(name)} children are named {name!r}. "
                          f"Sibling names must be unique."))

    @property
    def bounds(self):
        """The box together with everything that sticks out of it."""
        if self._bounds is None:
            r = self.box
            for b in [c.bounds for c in self.members] + [self.body.bounds if self.group else None]:
                if b is not None:
                    r = b if r is None else r.bounding(b)
            self._bounds = r
        return self._bounds

    @property
    def members(self):
        """The children and the floating parts."""
        return [*self.children, *self.floats]

    @property
    def claiming(self):
        """The children that claim positions: a space in a group only positions its siblings."""
        if not self.group:
            return self.children
        return [c for c in self.children if not c.is_space]

    @property
    def inside(self):
        """The positions inside the pad; for a group the union of its children."""
        if self._inside is None:
            if self.group:
                self._inside = _make(_combine([c.body._parts for c in self.claiming], any),
                                     self.frame)
            else:
                self._inside = _make((), self.frame) if self.inner is None else self.inner
        return self._inside

    @property
    def body(self):
        """The positions of the part itself, without what sticks out of it: its box, or for a
        group its children with the pad around them."""
        if self._body is None:
            if self.group:
                self._body = self.inside.expanded(**self.pad) if self.inside else self.inside
            else:
                self._body = _make((), self.frame) if self.box is None else self.box
        return self._body

    @property
    def open(self):
        """The positions of the body and below that are planned to stay empty."""
        r = self.body if self.empty else _make((), self.frame)
        for c in self.claiming:
            if c.empty or any(n.empty for n in c.walk()):
                r = (r | c.open) - (c.body - c.open)
            elif r:
                r -= c.body
        return r

    def walk(self):
        """Every node below, itself first."""
        found, todo = [], [self]
        while todo:
            node = todo.pop()
            found.append(node)
            todo += node.floats[::-1]
            todo += node.children[::-1]
        return found

    def _freeze(self):
        solved = object.__new__(Solved)
        for key, value in (("_part", self.part), ("_name", self.name), ("_path", self.path),
                           ("_size", self.size), ("_box", self.box),
                           ("_inner", self.inside if self.group else self.inner),
                           ("_body", self.body), ("_bounds", self.bounds),
                           ("_gaps", tuple(self.gaps)), ("_frame", self.frame),
                           ("_children", tuple(c._freeze() for c in self.members))):
            object.__setattr__(solved, key, value)
        return solved

    def _align(self, a):
        if isinstance(self.align, dict):
            return self.align.get(a, "start")
        return self.align

    def _pads(self, a):
        return self.pad[_LOW[a]] + self.pad[_HIGH[a]]

    def _outs(self, a):
        return self.out[_LOW[a]] + self.out[_HIGH[a]]

    def _slot(self, a):
        """The part of the basis the parent makes room for: the basis without `out`."""
        v = self._basis(a)
        return None if v is None else v - self._outs(a)

    def _basis(self, a):
        """Size along `a` that the parent must respect: its own, or the sum of its children
        when they run along `a` and all have one. None means free."""
        if self.want[_INDEX[a]] is not None:
            return self.want[_INDEX[a]]
        if a != self.axis or not self.children:
            return None
        total = self.gap * (len(self.children) - 1) + self._pads(a)
        for c in self.children:
            v = c._slot(a)
            if v is None:
                return None
            total += v
        return total

    def _content(self, a):
        """Size along `a` implied by the children, used to size a free root."""
        if self.want[_INDEX[a]] is not None:
            return self.want[_INDEX[a]]
        if not self.children:
            return None
        if a == self.axis:
            total = self.gap * (len(self.children) - 1) + self._pads(a)
            for c in self.children:
                v = c._content(a)
                if v is None:
                    return None
                total += v - c._outs(a)
            return total
        known = []
        for c in self.children:
            v = c._content(a)
            if v is not None:
                off = c._align(a)
                known.append(v - c._outs(a) + (off if isinstance(off, int) else 0))
        return max(known) + self._pads(a) if known else None

    def _why_free(self, a):
        free = [c.path for c in self.walk() if c is not self and c.parent.axis == a
                and not c.floating and c._content(a) is None]
        hint = f" (free along {a}: {', '.join(free[:4])})" if free else ""
        return (f"{self.path}: {_WORD[a]} is free and cannot be calculated from its children"
                f"{hint}. Give {self.path} a {_WORD[a]}, or give every child along {a} a size.")

    def _resize(self, a, *sizes):
        """The part of a hint that proposes other sizes for this node along `a`."""
        now = self.size[_INDEX[a]]
        sizes = " or ".join(str(n) for n in sizes if n >= 1)
        if self.pinned:
            return (f" ({self.path} is {now} along {a} because of the box it is solved on; "
                    f"that cannot change.)")
        if not sizes:
            return ""
        if self.want[_INDEX[a]] is None and self.parent is not None:
            owner = self.parent
            while owner.parent is not None and owner.want[_INDEX[a]] is None and not owner.pinned:
                owner = owner.parent
            return (f" Or make {self.path} {sizes} along {a} (now {now}): it has no {_WORD[a]} "
                    f"of its own, its size comes from {owner.path}.")
        return f" Or use {self.path} {_WORD[a]}={sizes} (now {now})."

    def _overlaps(self, errors, seen):
        """Report parts that share positions, anywhere below this node."""
        kids = self.claiming
        row = isinstance(self, _RowNode)
        if row:                                 # equal children: one pair says it all
            kids = [] if self.failed else kids[:2]
        for i, a in enumerate(kids):
            for b in kids[i + 1:]:
                self._clash(a, b, errors, seen)
        for c in (kids[:1] if row else kids):
            c._overlaps(errors, seen)

    def _clash(self, a, b, errors, seen):
        """a and b are in different subtrees: report the outermost parts of them that overlap."""
        if a.overlap or b.overlap or (id(a), id(b)) in seen:
            return False
        seen.add((id(a), id(b)))
        if a.bounds is None or b.bounds is None or not a.bounds.overlaps(b.bounds):
            return False
        # A part that hits as a whole is reported once, not again for each part of it. A group is
        # its children, so those are named when they hit, and the group only when its pad does.
        whole = not a.group and not b.group
        if whole and self._report_shared(a, b, errors):
            return True
        found = [self._clash(c, b, errors, seen) for c in a.claiming]
        if not any(found):
            found = [self._clash(a, c, errors, seen) for c in b.claiming]
        return any(found) or (not whole and self._report_shared(a, b, errors))

    def _report_shared(self, a, b, errors):
        """Report the positions that a and b both claim and that are not left empty by both."""
        hit = a.body & b.body
        if hit:
            hit -= a.open & b.open
        if not hit:
            return False
        siblings = a.parent is b.parent
        an, bn = (a.name or "a child", b.name or "a child") if siblings else (a.path, b.path)
        around = hit.bounds
        size = ("x".join(map(str, hit.size)) if isinstance(hit, Box) else str(len(hit)))
        errors.append(_Problem(self, f"{an} and {bn} overlap in {size} "
                      f"cells at {' '.join(map(str, around.min))} .. "
                      f"{' '.join(map(str, around.max))}. Move or resize one, or give "
                      f"overlap=True to the one that may share cells.", a, b))
        return True

    def _unplace(self):
        """Take the place from every node below this one."""
        for c in self.members:
            c._forget()
            c._unplace()

    def _reset(self):
        """Go back to how the tree was before it was laid out."""
        self._forget()
        for c in self.members:
            c._reset()

    def _forget(self):
        self.size, self.box, self.inner, self.gaps = (0, 0, 0), None, None, []
        self._bounds = self._body = self._inside = None

    def _expand(self, inner_size, errors):
        pass

    def _place(self, origin, size, errors):
        self._forget()
        self.size = tuple(size)
        if min(size) < 1:
            self._unplace()
            return
        self.box = Box._of(tuple(origin), tuple(origin[i] + size[i] - 1 for i in range(3)),
                           self.frame)
        io = [origin[_INDEX[a]] + self.pad[_LOW[a]] for a in AXES]
        isz = [size[_INDEX[a]] - self._pads(a) for a in AXES]
        if min(isz) < 1:
            self._unplace()
            bad = [a for a in AXES if isz[_INDEX[a]] < 1][0]
            if self.children or self._pads(bad) >= size[_INDEX[bad]]:
                errors.append(_Problem(self, f"padding {self._pads(bad)} along {bad} leaves nothing "
                              f"inside {_WORD[bad]}={size[_INDEX[bad]]}."))
            return
        self.inner = Box._of(tuple(io), tuple(io[i] + isz[i] - 1 for i in range(3)), self.frame)
        m = self.axis
        self._expand(isz, errors)
        if not self.children:
            return

        # along the axis: sized children keep their size, free children share the rest equally
        share, basis = 0, [None] * len(self.children)
        if m is not None:
            mi = _INDEX[m]
            basis = [c._slot(m) if c.chosen is None else c.chosen for c in self.children]
            flex = [c for c, b in zip(self.children, basis) if b is None]
            fixed = sum(b for b in basis if b is not None) + self.gap * (len(self.children) - 1)
            rest = isz[mi] - fixed
            names = ", ".join(c.name or "space" for c in flex)
            if rest < 0:
                errors.append(_Problem(self, f"children and gaps need {fixed} along {m} but only "
                              f"{isz[mi]} is available. Shrink them by {-rest}."
                              f"{self._resize(m, size[mi] - rest)}"))
            elif not flex and rest > 0:
                errors.append(_Problem(self, f"children and gaps take {fixed} along {m}, leaving "
                              f"{rest} of {isz[mi]} unassigned. Add a free child or add_space()."
                              f"{self._resize(m, size[mi] - rest)}"))
            elif flex:
                share, odd = divmod(rest, len(flex))
                if odd:
                    k = len(flex)
                    errors.append(_Problem(self, f"after the sized children and gaps, {rest} cells "
                                  f"are left along {m} for {k} free children ({names}), which do "
                                  f"not split equally. Change a sized child by +{odd} or "
                                  f"{odd - k}."
                                  f"{self._resize(m, size[mi] - odd, size[mi] + k - odd)}"))
                elif share < 1 and any(not isinstance(c, _SpaceNode) for c in flex):
                    errors.append(_Problem(self, f"no cells left along {m} for the free children "
                                  f"({names}). Sized children and gaps already take {fixed} of "
                                  f"{isz[mi]}."))
            cursor = io[mi]
        for n, (c, b) in enumerate(zip(self.children, basis)):
            # the children of a row are equal, so only the first one reports; none do when the
            # row itself did not fit, since their sizes are then meaningless
            row = isinstance(self, _RowNode)
            quiet = row and (n or self.failed)
            sink = [] if row and n else errors
            csize = [0, 0, 0]
            corigin = [0, 0, 0]
            if m is not None:
                csize[mi] = share if b is None else b
                corigin[mi] = cursor
            for a in AXES:
                if a == m:
                    continue
                i = _INDEX[a]
                want, mode, room = c.want[i], c._align(a), isz[i]
                off = mode if isinstance(mode, int) else 0
                free = want is None
                if free:
                    want = room - off
                else:
                    want -= c._outs(a)
                if free and want < 1:
                    sink.append(_Problem(c, f"its offset {off} along {a} is past the {room} cells "
                                f"inside {self.path}. Use an offset below {room}."))
                    want = 1
                elif off + want > room:
                    fix = (f"Use {_WORD[a]}={room - off + c._outs(a)} or less" if room - off >= 1
                           else f"Its offset {off} is already past the {room} cells there; use "
                                f"an offset below {room}")
                    sink.append(_Problem(c, f"needs {off + want} along {a} but {self.path} has "
                                f"{room} inside. {fix}."))
                    want = max(1, room - off)
                if mode == "end":
                    off = room - want
                elif mode == "center":
                    off, odd = divmod(room - want, 2)
                    if odd:
                        fix = " or ".join(str(w) for w in (want - 1, want + 1) if 1 <= w <= room)
                        sink.append(_Problem(c, f"{_WORD[a]}={want} has no centre position in "
                                    f"{room} cells along {a} (inside {self.path}). Use "
                                    f"{_WORD[a]}={fix}, or change {self.path} by 1 along {a}."))
                elif not isinstance(mode, int) and mode != "start":
                    sink.append(_Problem(c, f"unknown align {mode!r}; valid: start, center, end, "
                                f"or an int offset in a dict per axis."))
                csize[i] = want
                corigin[i] = io[i] + off
            if min(csize) < 0:
                sink.append(_Problem(c, f"its out is larger than its size. dx, dy and dz are the "
                            f"full size, out included: with out {max(c._outs(a) for a in AXES)} "
                            f"the size must be at least that."))
            c._place([corigin[_INDEX[a]] - c.out[_LOW[a]] for a in AXES],
                     [csize[_INDEX[a]] + c._outs(a) for a in AXES], [] if quiet else errors)
            if m is None:
                continue
            cursor += csize[mi]
            if self.gap and n < len(self.children) - 1:
                lo, hi = list(self.inner.min), list(self.inner.max)
                lo[mi], hi[mi] = cursor, cursor + self.gap - 1
                self.gaps.append(Box._of(tuple(lo), tuple(hi), self.frame))
                cursor += self.gap


class _SpaceNode(_Node):
    label = "(space)"
    is_space = True

    def _bind(self, errors):
        super()._bind(errors)
        if self.parent is None or self.parent.axis is None:
            errors.append(_Problem(self, "add_space() needs a parent with an axis."))
        else:
            self.want[_INDEX[self.parent.axis]] = self.part.n


class _RowNode(_Node):
    label = "(row)"
    is_row = True

    def __init__(self, part, parent, frame):
        super().__init__(part, parent, frame)
        self.failed = False
        self.count = part.count
        self.item_size = part.size
        self.item = None

    def _bind(self, errors):
        super()._bind(errors)
        if self.axis is None:
            self.axis = self.parent.axis if self.parent is not None else None
        if self.axis is None:
            errors.append(_Problem(self, "a row needs axis='x', 'y' or 'z', or a parent with an "
                          f"axis."))
            self.axis = "x"
        # the item stands for every child; its own problems are reported by the first child
        self.item = _build(self.part.item, self, [], self.frame)

    def _reset(self):
        super()._reset()
        self.children = []

    def _sizes(self):
        if self.item_size is None:
            return _candidates(self.item._basis(self.axis))
        return _candidates(self.item_size)

    def _basis(self, a):
        if self.children or a != self.axis or self.want[_INDEX[a]] is not None:
            return _Node._basis(self, a)
        counts, sizes = _candidates(self.count), self._sizes()
        if counts and sizes and len(counts) == 1 and len(sizes) == 1:
            return counts[0] * sizes[0] + (counts[0] - 1) * self.gap + self._pads(a)
        return None

    def _content(self, a):
        if self.children or self.want[_INDEX[a]] is not None:
            return _Node._content(self, a)
        if a == self.axis:
            return self._basis(a)
        v = self.item._content(a)
        return None if v is None else v + self._pads(a)

    def _fit(self, room):
        """(count, size) that fills `room` cells exactly, or None."""
        g = self.gap
        counts, sizes = _candidates(self.count), self._sizes()
        if counts is None and sizes is None:
            return None
        if sizes is None:
            for n in counts:
                s, odd = divmod(room - (n - 1) * g, n)
                if s >= 1 and not odd:
                    return n, s
        elif counts is None:
            for s in sizes:
                n, odd = divmod(room + g, s + g)
                if n >= 1 and not odd:
                    return n, s
        else:
            for n in counts:
                for s in sizes:
                    if n * s + (n - 1) * g == room:
                        return n, s
        return None

    def _expand(self, inner_size, errors):
        a, g = self.axis, self.gap
        room = inner_size[_INDEX[a]]
        fit = self._fit(room)
        self.failed = fit is None
        if fit is None:
            counts, sizes = _candidates(self.count), self._sizes()
            if counts is None and sizes is None:
                errors.append(_Problem(self, "give count= or size= (either may be a list of "
                              f"candidates)."))
            else:
                asked = " and ".join(p for p in (
                    f"count {' or '.join(map(str, counts))}" if counts else "",
                    f"size {' or '.join(map(str, sizes))}" if sizes else "") if p)
                near = [r for d in range(1, room + 8) for r in (room - d, room + d)
                        if r >= 1 and self._fit(r)][:2]
                other = []
                for n in range(1, room + 1):
                    s, odd = divmod(room - (n - 1) * g, n)
                    if s >= 1 and not odd:
                        other.append(f"{n} x {s}")
                hint = (f" {room} cells with gap {g} divide as: {', '.join(other)}." if other
                        else f" No count and size fill {room} cells with gap {g}.")
                grow = self.size[_INDEX[a]] - room
                errors.append(_Problem(self, f"{asked} with gap {g} does not fill {room} cells "
                              f"along {a}.{hint}"
                              f"{self._resize(a, *(r + grow for r in sorted(near)))}"))
            fit = (1, room)
        n, s = fit
        self.children = []
        for k in range(n):
            c = _build(self.part.item, self, errors if k == 0 else [], self.frame,
                       name=f"{self.name}{k}")
            c.want[_INDEX[a]] = s
            self.children.append(c)


# Results -------------------------------------------------------------------------------------

class Solved:
    """A solved part. Read-only: it has no add, require or solve, and its members cannot be
    assigned. Boxes are in the frame of the plan (see Part.solve)."""
    __slots__ = ("_part", "_name", "_path", "_size", "_box", "_inner", "_bounds", "_gaps",
                 "_body", "_frame", "_children")

    def __setattr__(self, key, value):
        raise AttributeError("a solved node is read-only")

    @property
    def name(self):
        return self._name

    @property
    def path(self):
        """The /-joined path from the root."""
        return self._path

    @property
    def size(self):
        """(dx, dy, dz)."""
        return self._size

    @property
    def box(self):
        """The whole box; None for a part that solved to no positions."""
        return self._box

    @property
    def inner(self):
        """The box inside the pad. For a group the union of its children, as a Volume."""
        return self._inner

    @property
    def bounds(self):
        """The box together with every descendant that sticks out of it."""
        return self._bounds

    @property
    def gaps(self):
        """The Boxes between neighbouring children."""
        return self._gaps

    @property
    def children(self):
        """The children in the order they were added, then the floating parts."""
        return self._children

    members = children

    @property
    def shell(self):
        """The pad positions as a Volume: box - inner, or for a group the pad around its
        children. Empty without a pad."""
        return self._body if self._inner is None else self._body - self._inner

    @property
    def volume(self):
        """The positions of the part and of everything below it: its box, or for a group its
        children with the pad around them, and whatever sticks out."""
        below = [c for c in self._children if c._box is not None
                 and not isinstance(c._part, _Space)]
        return Volume(self._body, *(c.volume for c in below))

    def walk(self):
        """Every node below, itself first."""
        yield self
        for c in self._children:
            yield from c.walk()

    def __getitem__(self, ref):
        """A descendant by handle, by path, or by a name that is unique under this node."""
        return _lookup(self, ref, lambda n: n._part)

    def dump(self, depth=0):
        """The tree as text: one line per node with its size and box."""
        if self._box is None:
            where = "empty"
        else:
            where = "{} {} {} .. {} {} {}".format(*self._box.min, *self._box.max)
        size = "x".join(str(n) for n in self._size)
        name = self._name or "-"
        lines = [f"{'  ' * depth}{name:<{max(1, 24 - 2 * depth)}} {size:<10} {where}"]
        for c in self._children:
            lines.append(c.dump(depth + 1))
        return "\n".join(lines)

    def __repr__(self):
        return f"<Solved {self._path} {self._box!r}>"
