"""Volumes and boxes. A Volume is any set of positions; a Box is a Volume that is one inclusive
axis-aligned box. Both keep the frame they were created in, so they name the same world
positions whatever offsets are active when they are used.

A volume is stored as disjoint boxes in canonical form: the same set of positions always gives
the same boxes. Operations work on the boxes, so they cost by the number of boxes, not by the
number of positions."""
from . import _core

# Side name -> (axis index, +1 for the max side or -1 for the min side). North is -z, east is +x.
_SIDES = {"north": (2, -1), "east": (0, 1), "south": (2, 1), "west": (0, -1),
          "up": (1, 1), "down": (1, -1)}
_ANCHORS = ("min", "max", "center", "bottom-center", "top-center",
            "north-center", "east-center", "south-center", "west-center")


def _doubled(value, name):
    """Twice a plane coordinate that must be an integer or a half (n.5)."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise TypeError(f"{name} must be an integer or a half (n.5)")
    doubled = value * 2
    if doubled != int(doubled):
        raise ValueError(f"{name} must be an integer or a half (n.5), got {value}")
    return int(doubled)


def _point(p, what):
    try:
        x, y, z = (p["x"], p["y"], p["z"]) if isinstance(p, dict) else p
    except (KeyError, TypeError, ValueError):
        raise TypeError("position must be (x, y, z) or {x, y, z}") from None
    return (_core.check_int(x, what + " x"), _core.check_int(y, what + " y"),
            _core.check_int(z, what + " z"))


# Box lists ----------------------------------------------------------------------------------
# A part is (lo, hi): two (x, y, z) tuples, lo <= hi on every axis, both corners inclusive.

def _moved(parts, delta):
    """Parts shifted by delta."""
    if not any(delta):
        return parts
    return tuple((tuple(n + d for n, d in zip(lo, delta)), tuple(n + d for n, d in zip(hi, delta)))
                 for lo, hi in parts)


def _combine(operands, keep):
    """Canonical parts of the positions where keep(memberships) is true.

    operands is a list of part lists in one frame; memberships is a tuple of booleans, one per
    operand. keep(all False) must be False. The positions are cut into a grid along every box
    side; each grid cell is wholly inside or outside each operand."""
    every = [part for parts in operands for part in parts]
    if not every:
        return ()
    cuts = [sorted({lo[a] for lo, _ in every} | {hi[a] + 1 for _, hi in every}) for a in range(3)]
    index = [{c: i for i, c in enumerate(axis)} for axis in cuts]
    found = {}
    for which, parts in enumerate(operands):
        for lo, hi in parts:
            ranges = [range(index[a][lo[a]], index[a][hi[a] + 1]) for a in range(3)]
            for i in ranges[0]:
                for j in ranges[1]:
                    for k in ranges[2]:
                        found.setdefault((i, j, k), set()).add(which)
    count = len(operands)
    cells = {cell for cell, inside in found.items()
             if keep(tuple(n in inside for n in range(count)))}
    return _canonical(cells, cuts)


def _canonical(cells, cuts):
    """The canonical parts of a set of grid cells.

    First the grid is reduced to the cuts the set itself has: a cut stays only where the slices
    on its two sides differ, so the grid depends on the positions and not on how they were built.
    Then cells are joined into boxes in a fixed order: from the lowest y, then z, then x, each box
    is grown along x, then z, then y as far as unused cells allow."""
    for axis in range(3):
        cells, cuts[axis] = _reduced(cells, cuts[axis], axis)
    used = set()
    parts = []
    for cell in sorted(cells, key=lambda c: (c[1], c[2], c[0])):
        if cell in used:
            continue
        i0, j0, k0 = cell
        i1 = i0
        while (i1 + 1, j0, k0) in cells and (i1 + 1, j0, k0) not in used:
            i1 += 1
        k1 = k0
        while all((i, j0, k1 + 1) in cells and (i, j0, k1 + 1) not in used
                  for i in range(i0, i1 + 1)):
            k1 += 1
        j1 = j0
        while all((i, j1 + 1, k) in cells and (i, j1 + 1, k) not in used
                  for i in range(i0, i1 + 1) for k in range(k0, k1 + 1)):
            j1 += 1
        used.update((i, j, k) for i in range(i0, i1 + 1) for j in range(j0, j1 + 1)
                    for k in range(k0, k1 + 1))
        xs, ys, zs = cuts
        parts.append(((xs[i0], ys[j0], zs[k0]), (xs[i1 + 1] - 1, ys[j1 + 1] - 1, zs[k1 + 1] - 1)))
    return tuple(parts)


def _reduced(cells, cuts, axis):
    """Cells and cuts with every cut on axis removed whose two sides hold the same cells."""
    slices = {}
    for cell in cells:
        slices.setdefault(cell[axis], set()).add(cell[:axis] + cell[axis + 1:])
    empty = frozenset()
    # The cells of every slice, with an empty slice before the first and after the last.
    signature = [empty] + [frozenset(slices.get(i, empty)) for i in range(len(cuts) - 1)] + [empty]
    kept = [c for i, c in enumerate(cuts) if signature[i] != signature[i + 1]]
    # Slice i of the old grid becomes slice (number of kept cuts at or below cuts[i]) - 1.
    renumber, position = [], -1
    kept_set = set(kept)
    for i in range(len(cuts) - 1):
        if cuts[i] in kept_set:
            position += 1
        renumber.append(position)
    moved = set()
    for cell in cells:
        cell = list(cell)
        cell[axis] = renumber[cell[axis]]
        moved.add(tuple(cell))
    return moved, kept


def _bounds_of(parts):
    return (tuple(min(lo[a] for lo, _ in parts) for a in range(3)),
            tuple(max(hi[a] for _, hi in parts) for a in range(3)))


def _make(parts, frame):
    """A Box when parts is exactly one box, else a plain Volume. parts must be canonical."""
    if len(parts) == 1:
        (lo, hi), = parts
        return Box._of(lo, hi, frame)
    volume = object.__new__(Volume)
    volume._parts = tuple(parts)
    volume._frame = frame
    return volume


def _turn(turns, around):
    """(turns % 4, doubled around x, doubled around z) for rotated(), checked."""
    turns = _core.check_int(turns, "turns") % 4
    if not isinstance(around, (tuple, list)) or len(around) not in (2, 3):
        raise TypeError("around must be (x, z) or (x, y, z)")
    cx2, cz2 = _doubled(around[0], "around x"), _doubled(around[-1], "around z")
    # A quarter turn about a centre with one integer and one half coordinate moves every block
    # centre between blocks.
    if turns % 2 and (cx2 + cz2) % 2:
        raise ValueError("around must be two integers or two halves (n.5) for a quarter turn")
    return turns, cx2, cz2


def _sides(amounts, sides):
    """(north, south, east, west, up, down) from expanded() arguments."""
    named = any(n is not None for n in sides.values())
    if len(amounts) == 1:
        amounts = amounts * 3
    if (len(amounts) == 3) == named or len(amounts) not in (0, 3):
        raise TypeError("expanded takes n, (x, y, z) or named sides")
    if amounts:
        x, y, z = (_core.check_int(n, what) for n, what in zip(amounts, "xyz"))
        return z, z, x, x, y, y
    return tuple(0 if sides[name] is None else _core.check_int(sides[name], name)
                 for name in ("north", "south", "east", "west", "up", "down"))


class Volume:
    """Volume(*parts): the union of any Volumes. Volume() is empty.

    A volume is in the frame of its first part, or in the frame active at creation when it has
    none. A result that is exactly one box is a Box; any other result, including the empty one,
    is a plain Volume."""
    __slots__ = ("_parts", "_frame")

    def __new__(cls, *parts):
        for part in parts:
            if not isinstance(part, Volume):
                raise TypeError(f"Volume takes Volumes, got {type(part).__name__}")
        frame = parts[0]._frame if parts else _core.frame()
        return _make(_combine([p._in(frame) for p in parts], any), frame)

    # Frames ---------------------------------------------------------------------------------

    def _in(self, frame):
        """This volume's parts in another frame."""
        if self._frame == frame:
            return self._parts
        if self._frame[3] == 0 == frame[3]:
            return _moved(self._parts, tuple(a - b for a, b in zip(self._frame[:3], frame)))
        parts = []
        for corners in self._parts:
            a, b = (_core.into_frame(_core.from_frame(p, self._frame), frame) for p in corners)
            parts.append((tuple(map(min, a, b)), tuple(map(max, a, b))))
        # The same volume is cut into other boxes once it is turned.
        return tuple(parts) if len(parts) == 1 else _combine([parts], any)

    def _world(self):
        """The parts in world coordinates."""
        return self._in((0, 0, 0, 0))

    def _world_positions(self):
        """Every position in world coordinates, in the order of positions()."""
        return (_core.from_frame(p, self._frame) for p in self.positions())

    def _check(self, others, what):
        for other in others:
            if not isinstance(other, Volume):
                raise TypeError(f"{what} takes Volumes, got {type(other).__name__}")
        return [self._parts] + [other._in(self._frame) for other in others]

    def _same_frame(self, parts):
        return _make(parts, self._frame)

    # Set operations -------------------------------------------------------------------------

    def union(self, *others):
        """Positions in this volume or any of the others."""
        return self._same_frame(_combine(self._check(others, "union"), any))

    def intersection(self, *others):
        """Positions in this volume and in every one of the others."""
        return self._same_frame(_combine(self._check(others, "intersection"), all))

    def difference(self, *others):
        """Positions in this volume and in none of the others."""
        return self._same_frame(_combine(self._check(others, "difference"),
                                         lambda inside: inside[0] and not any(inside[1:])))

    def __or__(self, other):
        return self.union(other) if isinstance(other, Volume) else NotImplemented

    def __and__(self, other):
        return self.intersection(other) if isinstance(other, Volume) else NotImplemented

    def __sub__(self, other):
        return self.difference(other) if isinstance(other, Volume) else NotImplemented

    def __xor__(self, other):
        if not isinstance(other, Volume):
            return NotImplemented
        return self._same_frame(_combine(self._check((other,), "^"),
                                         lambda inside: inside[0] != inside[1]))

    # Members --------------------------------------------------------------------------------

    @property
    def boxes(self):
        """Disjoint Boxes that together cover the volume. The same volume gives the same list."""
        return [Box._of(lo, hi, self._frame) for lo, hi in self._parts]

    @property
    def bounds(self):
        """The smallest Box holding the volume; None when it is empty."""
        if not self._parts:
            return None
        return Box._of(*_bounds_of(self._parts), self._frame)

    def __len__(self):
        return sum((hi[0] - lo[0] + 1) * (hi[1] - lo[1] + 1) * (hi[2] - lo[2] + 1)
                   for lo, hi in self._parts)

    def __bool__(self):
        return bool(self._parts)

    def contains(self, x, y=None, z=None):
        """contains(x, y, z) for a position or contains(volume) for a whole Volume."""
        if y is None and z is None and isinstance(x, Volume):
            return not x.difference(self)
        if y is None or z is None:
            raise TypeError("contains takes x, y, z or a Volume")
        _core.check_int(x, "x"), _core.check_int(y, "y"), _core.check_int(z, "z")
        return any(lo[0] <= x <= hi[0] and lo[1] <= y <= hi[1] and lo[2] <= z <= hi[2]
                   for lo, hi in self._parts)

    def __contains__(self, position):
        if isinstance(position, Volume):
            raise TypeError("'in' takes a position; use contains() for a whole Volume")
        return self.contains(*_point(position, "position"))

    def overlaps(self, other):
        """True when the two volumes share a position."""
        if not isinstance(other, Volume):
            raise TypeError(f"overlaps takes a Volume, got {type(other).__name__}")
        return bool(self.intersection(other))

    def positions(self):
        """Every position, x fastest, then z, then y."""
        parts = self._parts
        if not parts:
            return
        (_, y0, _), (_, y1, _) = _bounds_of(parts)
        for y in range(y0, y1 + 1):
            level = [p for p in parts if p[0][1] <= y <= p[1][1]]
            if not level:
                continue
            for z in range(min(lo[2] for lo, _ in level), max(hi[2] for _, hi in level) + 1):
                for x0, x1 in sorted((lo[0], hi[0]) for lo, hi in level if lo[2] <= z <= hi[2]):
                    for x in range(x0, x1 + 1):
                        yield (x, y, z)

    def __iter__(self):
        return self.positions()

    def blocks(self):
        """Records of every position, read in this volume's frame, with its coordinates."""
        from .api import get_blocks
        _core._offsets.append(self._frame)
        try:
            return get_blocks(self.positions())
        finally:
            _core._offsets.pop()

    def shifted(self, dx, dy, dz):
        delta = (_core.check_int(dx, "dx"), _core.check_int(dy, "dy"), _core.check_int(dz, "dz"))
        return self._same_frame(_moved(self._parts, delta))

    def expanded(self, *amounts, north=None, south=None, east=None, west=None, up=None,
                 down=None):
        """expanded(n) on every side, expanded(x, y, z) per axis on both sides, or per named
        side (north is -z, east is +x, up is +y). Growing adds every position within the
        amounts of the volume; shrinking (negative amounts) removes every position within the
        amounts of the outside. Growing is applied before shrinking."""
        n, s, e, w, u, d = _sides(amounts, dict(north=north, south=south, east=east, west=west,
                                                up=up, down=down))
        grow = [max(v, 0) for v in (n, s, e, w, u, d)]
        cut = [max(-v, 0) for v in (n, s, e, w, u, d)]
        gn, gs, ge, gw, gu, gd = grow
        parts = _combine([[((lo[0] - gw, lo[1] - gd, lo[2] - gn),
                            (hi[0] + ge, hi[1] + gu, hi[2] + gs)) for lo, hi in self._parts]], any)
        if parts and any(cut):
            cn, cs, ce, cw, cu, cd = cut
            reach = max(cut)
            lo, hi = _bounds_of(parts)
            around = ((tuple(v - reach for v in lo), tuple(v + reach for v in hi)),)
            outside = _combine([around, parts], lambda inside: inside[0] and not inside[1])
            # A position is removed when an outside position lies within the amounts on a
            # shrinking side, so the outside grows by each amount toward the opposite side.
            near = [((lo[0] - ce, lo[1] - cu, lo[2] - cs), (hi[0] + cw, hi[1] + cd, hi[2] + cn))
                    for lo, hi in outside]
            parts = _combine([parts, near], lambda inside: inside[0] and not inside[1])
        return self._same_frame(parts)

    def rotated(self, turns, around=(0, 0)):
        """Rotate by 90-degree clockwise steps about the vertical axis through around=(x, z),
        mapping positions like the records helper rotated(). The two coordinates must both be
        integers or both halves (n.5); with one of each, odd turns land between blocks and raise
        ValueError. An (x, y, z) around also works; y is ignored."""
        turns, cx2, cz2 = _turn(turns, around)
        parts = []
        for lo, hi in self._parts:
            corners = []
            for x, z in ((lo[0], lo[2]), (hi[0], hi[2])):
                dx2, dz2 = 2 * x - cx2, 2 * z - cz2
                for _ in range(turns):
                    dx2, dz2 = -dz2, dx2
                corners.append(((cx2 + dx2) // 2, (cz2 + dz2) // 2))
            (ax, az), (bx, bz) = corners
            parts.append(((min(ax, bx), lo[1], min(az, bz)), (max(ax, bx), hi[1], max(az, bz))))
        return self._same_frame(_combine([parts], any))

    def mirrored(self, axis, at=0):
        """Mirror across the plane axis=at ("x" or "z"); at is an integer or a half (n.5)."""
        if axis not in ("x", "z"):
            raise ValueError("axis must be 'x' or 'z'")
        at2 = _doubled(at, "at")
        index = 0 if axis == "x" else 2
        parts = []
        for lo, hi in self._parts:
            lo, hi = list(lo), list(hi)
            lo[index], hi[index] = at2 - hi[index], at2 - lo[index]
            parts.append((tuple(lo), tuple(hi)))
        return self._same_frame(_combine([parts], any))

    def layer(self, y):
        """The one-block-thick slice at height y, which must be inside .bounds."""
        bounds = self.bounds
        if bounds is None or not bounds.min[1] <= _core.check_int(y, "y") <= bounds.max[1]:
            raise ValueError(f"y={y} is outside {self!r}")
        return self._same_frame(_combine([[((lo[0], y, lo[2]), (hi[0], y, hi[2]))
                                           for lo, hi in self._parts if lo[1] <= y <= hi[1]]], any))

    def layers(self):
        """Every layer, bottom to top."""
        bounds = self.bounds
        if bounds is None:
            return []
        return [self.layer(y) for y in range(bounds.min[1], bounds.max[1] + 1)]

    def __eq__(self, other):
        """Equal when both name the same world positions."""
        return isinstance(other, Volume) and self._world() == other._world()

    def __hash__(self):
        return hash(self._world())

    def __reduce__(self):
        # For copy and pickle: the constructors take corners or volumes, not the stored parts.
        return _make, (self._parts, self._frame)

    def __repr__(self):
        return f"Volume({', '.join(repr(box) for box in self.boxes)})"


class Box(Volume):
    """Box(x1, y1, z1, x2, y2, z2): any two corners, normalized to an inclusive box.

    The coordinates are in the frame active at creation, and the box records that frame.
    Boxes derived from it stay in its frame, wherever they are derived."""
    __slots__ = ("min", "max")

    def __new__(cls, x1, y1, z1, x2, y2, z2):
        a = tuple(_core.check_int(n, name) for n, name in ((x1, "x1"), (y1, "y1"), (z1, "z1")))
        b = tuple(_core.check_int(n, name) for n, name in ((x2, "x2"), (y2, "y2"), (z2, "z2")))
        return cls._of(tuple(min(p, q) for p, q in zip(a, b)),
                       tuple(max(p, q) for p, q in zip(a, b)), _core.frame())

    @classmethod
    def _of(cls, lo, hi, frame):
        """A Box from normalized corners in a frame (see _core._offsets)."""
        box = object.__new__(cls)
        box.min, box.max, box._frame = lo, hi, frame
        return box

    @property
    def _parts(self):
        return ((self.min, self.max),)

    def _derived(self, *corners):
        """A Box from corners in this box's frame, whatever frame is active."""
        made = Box(*corners)
        made._frame = self._frame
        return made

    @classmethod
    def from_corners(cls, a, b):
        """Box from two (x, y, z) corners in any order."""
        return cls(*_point(a, "corner"), *_point(b, "corner"))

    @classmethod
    def around(cls, positions):
        """Smallest box holding every (x, y, z) position or {x, y, z} record."""
        points = [_point(p, "position") for p in positions]
        if not points:
            raise ValueError("Box.around needs at least one position")
        lo = [min(p[i] for p in points) for i in range(3)]
        hi = [max(p[i] for p in points) for i in range(3)]
        return cls(*lo, *hi)

    @property
    def boxes(self):
        return [self]

    @property
    def bounds(self):
        return self

    @property
    def size(self):
        return tuple(hi - lo + 1 for lo, hi in zip(self.min, self.max))

    @property
    def center(self):
        """Middle of the box as floats; n.5 when a side has an even length."""
        return tuple((lo + hi) / 2 for lo, hi in zip(self.min, self.max))

    def contains(self, x, y=None, z=None):
        """contains(x, y, z) for a position or contains(volume) for a whole Volume."""
        if y is None and z is None and isinstance(x, Volume):
            if not x:
                return True
            bounds = x.bounds
            return all(lo <= a and b <= hi for a, b, lo, hi
                       in zip(*bounds._in(self._frame)[0], self.min, self.max))
        if y is None or z is None:
            raise TypeError("contains takes x, y, z or a Volume")
        _core.check_int(x, "x"), _core.check_int(y, "y"), _core.check_int(z, "z")
        return all(lo <= n <= hi for n, lo, hi in zip((x, y, z), self.min, self.max))

    def overlaps(self, other):
        """True when the two volumes share a position."""
        if not isinstance(other, Box):
            return super().overlaps(other)
        (lo, hi), = other._in(self._frame)
        return all(a <= d and c <= b for a, b, c, d in zip(self.min, self.max, lo, hi))

    def bounding(self, other):
        """Smallest box holding both boxes."""
        if not isinstance(other, Box):
            raise TypeError("bounding takes a Box")
        (other_min, other_max), = other._in(self._frame)
        return self._derived(*(min(a, b) for a, b in zip(self.min, other_min)),
                             *(max(a, b) for a, b in zip(self.max, other_max)))

    def expanded(self, *amounts, north=None, south=None, east=None, west=None, up=None,
                 down=None):
        """expanded(n) on every side, expanded(x, y, z) per axis on both sides, or per named
        side (north is -z, east is +x, up is +y). Negative amounts shrink; shrinking to nothing
        gives the empty Volume."""
        n, s, e, w, u, d = _sides(amounts, dict(north=north, south=south, east=east, west=west,
                                                up=up, down=down))
        (x0, y0, z0), (x1, y1, z1) = self.min, self.max
        lo = (x0 - w, y0 - d, z0 - n)
        hi = (x1 + e, y1 + u, z1 + s)
        if any(l > h for l, h in zip(lo, hi)):
            return _make((), self._frame)
        return self._derived(*lo, *hi)

    def column(self, x, z):
        """The full-height column at (x, z), which must be inside the box."""
        _core.check_int(x, "x"), _core.check_int(z, "z")
        if not (self.min[0] <= x <= self.max[0] and self.min[2] <= z <= self.max[2]):
            raise ValueError(f"(x={x}, z={z}) is outside {self!r}")
        return self._derived(x, self.min[1], z, x, self.max[1], z)

    def face(self, side):
        """The one-block-thick slab on a side: north, east, south, west, up or down. A box one
        block thick on that axis is its own face on both sides."""
        if side not in _SIDES:
            raise ValueError(f"Unknown side {side!r}; valid: {', '.join(_SIDES)}")
        index, sign = _SIDES[side]
        lo, hi = list(self.min), list(self.max)
        if sign > 0:
            lo[index] = hi[index]
        else:
            hi[index] = lo[index]
        return self._derived(*lo, *hi)

    def faces(self):
        """Every face by side name: north, east, south, west, up, down."""
        return {side: self.face(side) for side in _SIDES}

    def walls(self):
        """The four vertical faces as a list: north, east, south, west. Corner columns are shared."""
        return [self.face(side) for side in ("north", "east", "south", "west")]

    def floor(self):
        return self.face("down")

    def ceiling(self):
        return self.face("up")

    def anchor(self, name):
        """An integer (x, y, z) inside the box: min, max, center, bottom-center, top-center, or
        <side>-center for north, east, south, west (the middle of that face). Middles of even
        lengths round toward min."""
        if not isinstance(name, str):
            raise TypeError(f"anchor name must be a string; valid: {', '.join(_ANCHORS)}")
        mid = tuple((lo + hi) // 2 for lo, hi in zip(self.min, self.max))
        if name == "min":
            return self.min
        if name == "max":
            return self.max
        if name == "center":
            return mid
        side = {"bottom-center": "down", "top-center": "up"}.get(name)
        if side is None and name.endswith("-center") and name[:-7] in _SIDES:
            side = name[:-7] if name[:-7] not in ("up", "down") else None
        if side is None:
            raise ValueError(f"Unknown anchor {name!r}; valid: {', '.join(_ANCHORS)}")
        index, sign = _SIDES[side]
        point = list(mid)
        point[index] = (self.max if sign > 0 else self.min)[index]
        return tuple(point)

    def __repr__(self):
        return f"Box{self.min + self.max}"
