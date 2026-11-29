"""Reading and placing blocks in the current frame."""
from itertools import islice

from . import _core
from .blocks import Block

_PREFETCH = 65_536


def get_block(x, y, z):
    """Return the Block at a local position; reads see staged placements except inside a batch."""
    state, data = _core.read_world(_core.to_world(x, y, z))
    return Block.parse(state, data, validate=False)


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


def world_height():
    """(lowest y, highest y) of the world, inclusive, in the current frame."""
    _core.require_connection()
    oy = _core.frame_offset()[1]
    return _core.MIN_Y - oy, _core.MAX_Y - 1 - oy


def place_block(x, y, z, block):
    """Stage a block at a local position. Returns the number of positions placed, counting copies."""
    block = Block.parse(block)
    return _core.stage(_core.expand(_core.to_world(x, y, z), block))


def place_blocks(blocks):
    """Stage an iterable of {x, y, z, state, data?} records. Returns the number of positions placed."""
    def candidates():
        for record in blocks:
            block = Block.parse(record["state"], record.get("data"))
            yield from _core.expand(_core.to_world(record["x"], record["y"], record["z"]), block)
    return _core.stage(candidates())
