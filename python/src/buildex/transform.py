"""Pure helpers over record lists ({x, y, z, state, data?}); positions and states move together."""
from . import _core
from ._region import _doubled
from .blocks import Block


def _records(blocks):
    for record in blocks:
        yield (record["x"], record["y"], record["z"]), Block.parse(record["state"], record.get("data"))


def shifted(blocks, dx, dy, dz):
    return [b.record(x + dx, y + dy, z + dz) for (x, y, z), b in _records(blocks)]


def rotated(blocks, turns, around=(0, 0, 0)):
    """Rotate 90-degree clockwise steps around the vertical axis through around=(x, y, z) or
    (x, z). The two coordinates must both be integers or both halves (n.5); with one of each,
    odd turns land between blocks and raise ValueError. y is ignored."""
    turns = _core.check_int(turns, "turns") % 4
    if not isinstance(around, (tuple, list)) or len(around) not in (2, 3):
        raise TypeError("around must be (x, z) or (x, y, z)")
    cx2, cz2 = _doubled(around[0], "around x"), _doubled(around[-1], "around z")
    if turns % 2 and (cx2 - cz2) % 2:
        raise ValueError("around must be two integers or two halves (n.5) for a quarter turn")
    result = []
    for (x, y, z), b in _records(blocks):
        dx2, dz2 = 2 * x - cx2, 2 * z - cz2
        for _ in range(turns):
            dx2, dz2 = -dz2, dx2
        result.append(b.rotated(turns).record((cx2 + dx2) // 2, y, (cz2 + dz2) // 2))
    return result


def mirrored(blocks, axis, at=0):
    """Mirror across the plane axis=at ("x" or "z"); at is an integer or a half (n.5)."""
    if axis not in ("x", "z"):
        raise ValueError("axis must be 'x' or 'z'")
    at2 = _doubled(at, "at")
    result = []
    for (x, y, z), b in _records(blocks):
        if axis == "x":
            x = at2 - x
        else:
            z = at2 - z
        result.append(b.mirrored(axis).record(x, y, z))
    return result
