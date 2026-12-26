"""Whole boxes of blocks as numpy arrays, for terrain and other large shapes."""
import json

from . import _core
from ._region import Box, _point
from .blocks import Block


def place_array(cells, palette, at=(0, 0, 0)):
    """Place a three-dimensional array of palette indexes, cells[x, y, z], with cells[0, 0, 0] at
    `at`. palette lists Blocks or state strings; a None in it leaves the world as it is. Returns
    the number of positions placed.

    A cell whose block is there already is not placed and does not count toward the limit of a
    run, so placing a changed array again writes only the difference. (Inside a copy context every
    cell is placed, since the copies may differ.) The comparison is not a read: the commit does not
    check those cells again."""
    import numpy as np
    cells = np.asarray(cells)
    if cells.ndim != 3 or cells.dtype.kind not in "iu":
        raise TypeError(f"place_array takes a three-dimensional array of integers, got "
                        f"{cells.ndim} dimensions of {cells.dtype}")
    blocks = [None if block is None else Block.parse(block) for block in palette]
    if not cells.size:
        return 0
    low, high = int(cells.min()), int(cells.max())
    if low < 0 or high >= len(blocks):
        raise ValueError(f"The array has the index {low if low < 0 else high}, but the palette "
                         f"has {len(blocks)} entries (0 to {len(blocks) - 1})")
    at = _point(at, "at")
    wanted = np.array([block is not None for block in blocks])[cells]
    turns = _core.frame()[3]
    blocks = [None if block is None else _core.turned_block(block, turns) for block in blocks]
    if not _core._copies:
        wanted &= ~_present(cells, blocks, at)
    where = np.nonzero(wanted)
    placements = zip(*((axis + start).tolist() for axis, start in zip(where, at)),
                     cells[where].tolist())
    return _core.stage(candidate for x, y, z, index in placements
                       for candidate in _core.expand(_core.to_world(x, y, z), blocks[index]))


def get_array(box):
    """(cells, palette) of a Box: cells[x, y, z] indexes palette, a list of Blocks, and
    cells[0, 0, 0] is box.min. Sees this run's placements, except inside a batch.

    Made for looking at a large box: it has no limit of positions, and the commit does not check
    that these blocks are still there."""
    import numpy as np
    if not isinstance(box, Box):
        raise TypeError(f"get_array takes a Box, got {type(box).__name__}")
    (lo, hi), = box._world()
    _core.require_connection()
    _core.check_world(lo), _core.check_world(hi)
    numbers, palette = {}, []

    def number(state, data=None):
        block = Block.parse(state, data, validate=False)
        key = (str(block), json.dumps(block.data, sort_keys=True))
        if key not in numbers:
            numbers[key] = len(palette)
            palette.append(_core.turned_block(block, -box._frame[3]))
        return numbers[key]

    world = np.empty([b - a + 1 for a, b in zip(lo, hi)], np.uint32)
    for states, indexes, data, inside, cut in _sections(lo, hi):
        cells = np.array([number(state) for state in states], np.uint32)[indexes]
        for index, value in data.items():
            x, y, z = index & 15, index >> 8, index >> 4 & 15
            cells[x, y, z] = number(states[indexes[x, y, z]], value)
        world[inside] = cells[cut]
    for pos, (state, data) in _core._levels[0].items():
        if all(a <= n <= b for a, n, b in zip(lo, pos, hi)):
            world[tuple(n - a for n, a in zip(pos, lo))] = number(state, data)
    # Only what is in the box, numbered from 0: a section also holds blocks beside it.
    used, cells = np.unique(world, return_inverse=True)
    cells = cells.reshape(world.shape).astype(np.uint16 if len(used) <= 1 << 16 else np.uint32)
    return _turned(cells, -box._frame[3]), [palette[i] for i in used]


def _present(cells, blocks, at):
    """Where the world already holds the block of a cell, as an array shaped like cells. blocks
    are as the world would hold them. False where this run placed something."""
    import numpy as np
    turns = _core.frame()[3]
    ends = [_core.to_world(*at),
            _core.to_world(*(start + size - 1 for start, size in zip(at, cells.shape)))]
    lo, hi = tuple(map(min, *ends)), tuple(map(max, *ends))
    wanted = _turned(cells, turns)
    present = np.zeros(wanted.shape, bool)
    # Data is not compared: a block that carries some is placed again.
    names = [None if block is None or block.data is not None else str(block) for block in blocks]
    # Cells above or below the world stay False, so that placing them says so.
    bottom, top = max(lo[1], _core.MIN_Y), min(hi[1], _core.MAX_Y - 1)
    if bottom > top:
        return _turned(present, -turns)
    for states, indexes, _, inside, cut in _sections((lo[0], bottom, lo[2]), (hi[0], top, hi[2])):
        inside = (inside[0], slice(inside[1].start + bottom - lo[1], inside[1].stop + bottom - lo[1]),
                  inside[2])
        same = np.array([[state == name for name in names]
                         for state in (str(Block.parse(s, validate=False)) for s in states)])
        present[inside] = same[indexes[cut], wanted[inside]]
    for level in _core._levels:
        for pos in level:
            if all(a <= n <= b for a, n, b in zip(lo, pos, hi)):
                present[tuple(n - a for n, a in zip(pos, lo))] = False
    return _turned(present, -turns)


def _sections(lo, hi):
    """The world's sections in the box lo..hi (world corners) as (states, indexes, data, inside,
    cut): indexes[x, y, z] into states, the block-entity data by cell index, the slices of the box
    this section fills, and the slices of the section inside the box."""
    import numpy as np
    at = [(x, y, z) for x in range(lo[0] >> 4, (hi[0] >> 4) + 1)
          for y in range(lo[1] >> 4, (hi[1] >> 4) + 1) for z in range(lo[2] >> 4, (hi[2] >> 4) + 1)]
    step = _core.MAX_SECTIONS // 2      # what one fetch leaves in the cache
    for start in range(0, len(at), step):
        batch = at[start:start + step]
        _core.fetch_sections([tuple(n * 16 for n in section) for section in batch])
        for section in batch:
            states, indices, data = _core._sections[section]
            if indices is None:
                indexes = np.zeros((16, 16, 16), np.uint16)
            else:
                # Stored y, z, x; seen here as x, y, z.
                indexes = np.frombuffer(indices, np.uint16).reshape(16, 16, 16).transpose(2, 0, 1)
            first = [max(a, n * 16) for a, n in zip(lo, section)]
            last = [min(b, n * 16 + 15) for b, n in zip(hi, section)]
            inside = tuple(slice(f - a, l - a + 1) for f, l, a in zip(first, last, lo))
            cut = tuple(slice(f - n * 16, l - n * 16 + 1) for f, l, n in zip(first, last, section))
            yield states, indexes, data, inside, cut


def _turned(cells, turns):
    """An array of x, y, z after quarter turns, clockwise seen from above."""
    for _ in range(turns % 4):
        cells = cells.transpose(2, 1, 0)[::-1]
    return cells
