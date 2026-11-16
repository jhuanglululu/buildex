"""Pure helpers over record lists ({x, y, z, state, data?}); positions and states move together."""
from .blocks import Block


def _records(blocks):
    for record in blocks:
        yield (record["x"], record["y"], record["z"]), Block.parse(record["state"], record.get("data"))


def shifted(blocks, dx, dy, dz):
    return [b.record(x + dx, y + dy, z + dz) for (x, y, z), b in _records(blocks)]


def rotated(blocks, turns, around=(0, 0, 0)):
    """Rotate 90-degree clockwise steps around the vertical axis through around=(x, y, z) or (x, z)."""
    turns %= 4
    cx, cz = around[0], around[-1]
    result = []
    for (x, y, z), b in _records(blocks):
        dx, dz = x - cx, z - cz
        for _ in range(turns):
            dx, dz = -dz, dx
        result.append(b.rotated(turns).record(cx + dx, y, cz + dz))
    return result


def mirrored(blocks, axis, at=0):
    """Mirror across the plane axis=at ("x" or "z")."""
    if axis not in ("x", "z"):
        raise ValueError("axis must be 'x' or 'z'")
    result = []
    for (x, y, z), b in _records(blocks):
        if axis == "x":
            x = 2 * at - x
        else:
            z = 2 * at - z
        result.append(b.mirrored(axis).record(x, y, z))
    return result
