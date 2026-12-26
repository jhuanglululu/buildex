"""Context managers: offset, region, mask, batch, mirror, symmetry, repeat."""
from collections import OrderedDict
from contextlib import contextmanager

from . import _core
from ._region import Box, Volume


@contextmanager
def offset(x, y, z, turns=0):
    """Shift the frame for every read, placement, Volume and mask created inside. Offsets stack.

    With turns, the frame is also turned by quarter turns, clockwise seen from above, about its
    new (0, 0, 0): with turns=1 its north is the outer east. Positions and block states turn
    together, and a block read inside is as it looks from there.

    A Volume keeps the frame it was created in after the offset exits or another is entered."""
    now = _core.frame()
    turns = _core.check_int(turns, "turns")
    _core._offsets.append((*_core.to_world(x, y, z), (now[3] + turns) % 4))
    try:
        yield
    finally:
        _core._offsets.pop()


class _RegionContext:
    def __init__(self, volume, violation):
        if violation not in ("error", "skip"):
            raise ValueError("violation must be 'error' or 'skip'")
        self.volume = volume
        self.violation = violation
        self._entry = None

    def __enter__(self):
        # The volume's own frame, not the one active here: a Volume made outside an offset
        # and opened inside it guards the positions it was made for.
        self._entry = (self.volume._world(), self.violation, len(_core._copies))
        _core._regions.append(self._entry)
        return self.volume

    def __exit__(self, *exc):
        _core._regions.remove(self._entry)
        return False


def region(*corners, violation="error"):
    """with region(x1, y1, z1, x2, y2, z2) or region(volume): placements outside raise (or skip).

    Six integers are a box in the current frame; a Volume (a Box included) is in the frame it
    was created in. An empty Volume rejects every placement."""
    if len(corners) == 1 and isinstance(corners[0], Volume):
        volume = corners[0]
    elif len(corners) == 6:
        volume = Box(*corners)
    else:
        raise TypeError("region takes six integers or a Volume")
    return _RegionContext(volume, violation)


@contextmanager
def mask(where, violation="skip"):
    """Only place where where(x, y, z, current) is true; otherwise skip (default) or raise."""
    if not callable(where):
        raise TypeError("mask takes a callable where(x, y, z, current)")
    if violation not in ("error", "skip"):
        raise ValueError("violation must be 'error' or 'skip'")
    entry = (where, violation)
    _core._masks.append(entry)
    try:
        yield
    finally:
        _core._masks.remove(entry)


@contextmanager
def batch():
    """Freeze the visible world at entry; placements inside apply to the parent level on exit.

    update() placements inside settle when the outermost batch exits, against the view that
    includes every placement of the batch."""
    level = OrderedDict()
    _core._levels.append(level)
    _core._deferred.append([])
    try:
        yield
    except BaseException:
        _core._levels.pop()
        _core._deferred.pop()
        raise
    else:
        _core._levels.pop()
        pending = _core._deferred.pop()
        _core._levels[-1].update(level)
        if len(_core._levels) == 1:
            for pos in level:
                _core._rewritten.pop(pos, None)
        if pending and len(_core._levels) > 1:
            _core._deferred[-1].extend(pending)
        elif pending:
            from ._update import settle
            settle(pending, level)


@contextmanager
def _copy(transform):
    _core._copies.append(transform)
    try:
        yield
    finally:
        _core._copies.pop()


def _plane(value, name):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise TypeError(f"{name} must be an integer or a half (n.5)")
    doubled = value * 2
    if doubled != int(doubled):
        raise ValueError(f"{name} must be an integer or a half (n.5), got {value}")
    return int(doubled)


def mirror(axis="x", at=0):
    """Also place the reflection across the plane axis=at, with states mirrored."""
    if axis not in ("x", "z"):
        raise ValueError("axis must be 'x' or 'z'")
    doubled = _plane(at, "at")
    # The plane in the world: a quarter turn swaps the axes.
    frame = _core.frame()
    x2, z2 = _core.turned(*((doubled, 0) if axis == "x" else (0, doubled)), frame[3])
    if frame[3] % 2:
        axis = "z" if axis == "x" else "x"
    index = 0 if axis == "x" else 2
    world2 = (x2 if axis == "x" else z2) + 2 * frame[index]

    def transform(pos, block):
        p = list(pos)
        p[index] = world2 - pos[index]
        return [(tuple(p), block.mirrored(axis))]
    return _copy(transform)


def symmetry(turns=4, around=(0, 0)):
    """Also place rotational copies about the vertical axis through around=(x, z) or (x, y, z)."""
    if turns not in (2, 4):
        raise ValueError("turns must be 2 or 4")
    cx2, cz2 = _plane(around[0], "around x"), _plane(around[-1], "around z")
    if (cx2 % 2) != (cz2 % 2):
        raise ValueError("around coordinates must both be integers or both halves")
    frame = _core.frame()
    cx2, cz2 = _core.turned(cx2, cz2, frame[3])
    cx2 += 2 * frame[0]
    cz2 += 2 * frame[2]
    step = 4 // turns

    def transform(pos, block):
        copies = []
        dx2, dz2 = 2 * pos[0] - cx2, 2 * pos[2] - cz2
        b = block
        for turn in range(step, 4, step):
            dx2, dz2 = (-dz2, dx2) if step == 1 else (-dx2, -dz2)
            b = b.rotated(step)
            copies.append((((cx2 + dx2) // 2, pos[1], (cz2 + dz2) // 2), b))
        return copies
    return _copy(transform)


def repeat(count, dx, dy, dz):
    """Also place copies at k*(dx, dy, dz) for k in 1..count-1."""
    count = _core.check_int(count, "count")
    if count < 1:
        raise ValueError("count must be at least 1")
    dx, dz = _core.turned(_core.check_int(dx, "dx"), _core.check_int(dz, "dz"), _core.frame()[3])
    step = (dx, _core.check_int(dy, "dy"), dz)

    def transform(pos, block):
        return (((pos[0] + k * step[0], pos[1] + k * step[1], pos[2] + k * step[2]), block)
                for k in range(1, count))
    return _copy(transform)

