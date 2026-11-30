"""Inclusive axis-aligned boxes. A box keeps the frame it was created in, so it names the same
world positions whatever offsets are active when it is used."""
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


class Region:
    """Region(x1, y1, z1, x2, y2, z2): any two corners, normalized to an inclusive box.

    The coordinates are in the frame active at creation, and the region records that frame.
    Regions derived from it stay in its frame, wherever they are derived."""
    __slots__ = ("min", "max", "_frame")

    def __init__(self, x1, y1, z1, x2, y2, z2):
        a = tuple(_core.check_int(n, name) for n, name in ((x1, "x1"), (y1, "y1"), (z1, "z1")))
        b = tuple(_core.check_int(n, name) for n, name in ((x2, "x2"), (y2, "y2"), (z2, "z2")))
        self.min = tuple(min(p, q) for p, q in zip(a, b))
        self.max = tuple(max(p, q) for p, q in zip(a, b))
        # World position of this region's (0, 0, 0).
        self._frame = _core.frame_offset()

    def _derived(self, *corners):
        """A Region from corners in this region's frame, whatever frame is active."""
        made = Region(*corners)
        made._frame = self._frame
        return made

    def _world(self):
        return (tuple(n + f for n, f in zip(self.min, self._frame)),
                tuple(n + f for n, f in zip(self.max, self._frame)))

    def _corners_of(self, other):
        """Another region's (min, max) in this region's frame."""
        delta = tuple(theirs - ours for theirs, ours in zip(other._frame, self._frame))
        return (tuple(n + d for n, d in zip(other.min, delta)),
                tuple(n + d for n, d in zip(other.max, delta)))

    @classmethod
    def from_corners(cls, a, b):
        """Region from two (x, y, z) corners in any order."""
        return cls(*_point(a, "corner"), *_point(b, "corner"))

    @classmethod
    def around(cls, positions):
        """Smallest region holding every (x, y, z) position or {x, y, z} record."""
        points = [_point(p, "position") for p in positions]
        if not points:
            raise ValueError("Region.around needs at least one position")
        lo = [min(p[i] for p in points) for i in range(3)]
        hi = [max(p[i] for p in points) for i in range(3)]
        return cls(*lo, *hi)

    @property
    def size(self):
        return tuple(hi - lo + 1 for lo, hi in zip(self.min, self.max))

    @property
    def center(self):
        """Middle of the box as floats; n.5 when a side has an even length."""
        return tuple((lo + hi) / 2 for lo, hi in zip(self.min, self.max))

    @property
    def volume(self):
        x, y, z = self.size
        return x * y * z

    def __len__(self):
        return self.volume

    def contains(self, x, y=None, z=None):
        """contains(x, y, z) for a position or contains(region) for a whole box."""
        if y is None and z is None and isinstance(x, Region):
            return all(lo <= a and b <= hi for a, b, lo, hi
                       in zip(*self._corners_of(x), self.min, self.max))
        if y is None or z is None:
            raise TypeError("contains takes x, y, z or a Region")
        return all(lo <= n <= hi for n, lo, hi in zip((x, y, z), self.min, self.max))

    def overlaps(self, other):
        return self.intersection(other) is not None

    def intersection(self, other):
        """The shared box, or None when the regions are disjoint."""
        if not isinstance(other, Region):
            raise TypeError("intersection takes a Region")
        other_min, other_max = self._corners_of(other)
        lo = [max(a, b) for a, b in zip(self.min, other_min)]
        hi = [min(a, b) for a, b in zip(self.max, other_max)]
        if any(l > h for l, h in zip(lo, hi)):
            return None
        return self._derived(*lo, *hi)

    def bounding(self, other):
        """Smallest region holding both boxes."""
        if not isinstance(other, Region):
            raise TypeError("bounding takes a Region")
        other_min, other_max = self._corners_of(other)
        return self._derived(*(min(a, b) for a, b in zip(self.min, other_min)),
                             *(max(a, b) for a, b in zip(self.max, other_max)))

    def positions(self):
        """Every position, x fastest, then z, then y."""
        (x0, y0, z0), (x1, y1, z1) = self.min, self.max
        for y in range(y0, y1 + 1):
            for z in range(z0, z1 + 1):
                for x in range(x0, x1 + 1):
                    yield (x, y, z)

    def shifted(self, dx, dy, dz):
        (x0, y0, z0), (x1, y1, z1) = self.min, self.max
        return self._derived(x0 + dx, y0 + dy, z0 + dz, x1 + dx, y1 + dy, z1 + dz)

    def expanded(self, *amounts, north=None, south=None, east=None, west=None, up=None,
                 down=None):
        """expanded(n) on every side, expanded(x, y, z) per axis on both sides, or per named
        side (north is -z, east is +x, up is +y). Negative amounts shrink."""
        sides = dict(north=north, south=south, east=east, west=west, up=up, down=down)
        named = any(n is not None for n in sides.values())
        if len(amounts) == 1:
            amounts = amounts * 3
        if (len(amounts) == 3) == named or len(amounts) not in (0, 3):
            raise TypeError("expanded takes n, (x, y, z) or named sides")
        if amounts:
            x, y, z = (_core.check_int(n, what) for n, what in zip(amounts, "xyz"))
            north = south = z
            east = west = x
            up = down = y
        else:
            north, south, east, west, up, down = (
                0 if n is None else _core.check_int(n, name) for name, n in sides.items())
        (x0, y0, z0), (x1, y1, z1) = self.min, self.max
        lo = (x0 - west, y0 - down, z0 - north)
        hi = (x1 + east, y1 + up, z1 + south)
        if any(l > h for l, h in zip(lo, hi)):
            raise ValueError("Region shrinks to nothing")
        return self._derived(*lo, *hi)

    def rotated(self, turns, around=(0, 0)):
        """Rotate by 90-degree clockwise steps about the vertical axis through around=(x, z),
        mapping positions like the records helper rotated(). The two coordinates must both be
        integers or both halves (n.5); with one of each, odd turns land between blocks and raise
        ValueError. An (x, y, z) around also works; y is ignored."""
        turns = _core.check_int(turns, "turns") % 4
        if not isinstance(around, (tuple, list)) or len(around) not in (2, 3):
            raise TypeError("around must be (x, z) or (x, y, z)")
        cx2, cz2 = _doubled(around[0], "around x"), _doubled(around[-1], "around z")
        corners = []
        for x, z in ((self.min[0], self.min[2]), (self.max[0], self.max[2])):
            dx2, dz2 = 2 * x - cx2, 2 * z - cz2
            for _ in range(turns):
                dx2, dz2 = -dz2, dx2
            if (cx2 + dx2) % 2 or (cz2 + dz2) % 2:
                raise ValueError("around must be two integers or two halves (n.5) "
                                 "for a quarter turn")
            corners.append(((cx2 + dx2) // 2, (cz2 + dz2) // 2))
        (ax, az), (bx, bz) = corners
        return self._derived(ax, self.min[1], az, bx, self.max[1], bz)

    def mirrored(self, axis, at=0):
        """Mirror across the plane axis=at ("x" or "z"); at is an integer or a half (n.5)."""
        if axis not in ("x", "z"):
            raise ValueError("axis must be 'x' or 'z'")
        at2 = _doubled(at, "at")
        index = 0 if axis == "x" else 2
        lo, hi = list(self.min), list(self.max)
        lo[index], hi[index] = at2 - self.max[index], at2 - self.min[index]
        return self._derived(*lo, *hi)

    def layer(self, y):
        """The one-block-thick slice at height y, which must be inside the box."""
        if not self.min[1] <= _core.check_int(y, "y") <= self.max[1]:
            raise ValueError(f"y={y} is outside {self!r}")
        return self._derived(self.min[0], y, self.min[2], self.max[0], y, self.max[2])

    def layers(self):
        """Every layer, bottom to top."""
        return [self.layer(y) for y in range(self.min[1], self.max[1] + 1)]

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

    def blocks(self):
        from .api import get_blocks
        # Read in this region's frame; the records carry this region's coordinates.
        delta = tuple(ours - now for ours, now in zip(self._frame, _core.frame_offset()))
        records = get_blocks((x + delta[0], y + delta[1], z + delta[2])
                             for x, y, z in self.positions())
        if any(delta):
            for record, (x, y, z) in zip(records, self.positions()):
                record.update(x=x, y=y, z=z)
        return records

    def __iter__(self):
        return self.positions()

    def __eq__(self, other):
        """Equal when both name the same world box."""
        return isinstance(other, Region) and self._world() == other._world()

    def __hash__(self):
        return hash(self._world())

    def __repr__(self):
        return f"Region{self.min + self.max}"
