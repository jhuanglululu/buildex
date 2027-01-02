"""Reading and placing blocks in the current frame."""
from itertools import islice

from . import _core
from ._region import Volume
from .blocks import Block

_PREFETCH = 65_536


def get_block(x, y, z):
    """Return the Block at a local position; reads see staged placements except inside a batch."""
    state, data = _core.read_world(_core.to_world(x, y, z))
    return _core.turned_block(Block.parse(state, data, validate=False), -_core.frame()[3])


def get_blocks(positions):
    """[{x, y, z, state, data?}] for an iterable of (x, y, z), in input order."""
    result = []
    positions = iter(positions)
    while chunk := list(islice(positions, _PREFETCH)):
        # Fetch the chunk's unread sections together instead of one request per section.
        world = []
        for x, y, z in chunk:
            pos = _core.check_world(_core.to_world(x, y, z))
            if _core.visible(pos) is None:
                world.append(pos)
        if world:
            _core.fetch_sections(world)
        for x, y, z in chunk:
            result.append(get_block(x, y, z).record(x, y, z))
    return result


def worktree_diff(name):
    """Live changes on a simc worktree, including hand edits, in the current frame.

    Returns a list of {x, y, z, before, after} records. Both values are Blocks. A scratch
    compares with its source worktree. Staged edits in this script are not included.
    """
    items = _core.worktree_changes(name)
    turns = -_core.frame()[3]

    def block(item, key):
        value = Block.parse(item[key], item.get(key + "_data"), validate=False)
        return _core.turned_block(value, turns)

    changes = []
    for item in items:
        x, y, z = _core.to_local(item["at"])
        changes.append(dict(x=x, y=y, z=z, before=block(item, "before"), after=block(item, "after")))
    return changes


def world_height():
    """(lowest y, highest y) of the world, inclusive, in the current frame."""
    _core.require_connection()
    oy = _core.frame()[1]
    return _core.MIN_Y - oy, _core.MAX_Y - 1 - oy


def place_block(x, y, z, block):
    """Stage a block at a local position. Returns the number of positions placed, counting copies."""
    block = _core.turned_block(Block.parse(block), _core.frame()[3])
    return _core.stage(_core.expand(_core.to_world(x, y, z), block))


def place_blocks(blocks):
    """Stage an iterable of {x, y, z, state, data?} records. Returns the number of positions placed."""
    def candidates():
        for record in blocks:
            block = Block.parse(record["state"], record.get("data"))
            block = _core.turned_block(block, _core.frame()[3])
            yield from _core.expand(_core.to_world(record["x"], record["y"], record["z"]), block)
    return _core.stage(candidates())


def fill(where, block):
    """Stage one block at every position of a Volume, or of an iterable of (x, y, z) or records.
    Returns the number of positions placed.

    A Volume names world positions, so it is filled where it was made, whatever offsets are
    active; the block is turned with the active frame, as in place_block."""
    block = _core.turned_block(Block.parse(block), _core.frame()[3])
    if isinstance(where, Volume):
        positions = where._world_positions()
    else:
        positions = (_core.to_world(p["x"], p["y"], p["z"]) if isinstance(p, dict)
                     else _core.to_world(*p) for p in where)
    return _core.stage(candidate for pos in positions for candidate in _core.expand(pos, block))
