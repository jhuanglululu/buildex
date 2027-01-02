"""Run state: the connection and world, frames, staging levels, copy contexts, section reads."""
import operator
from array import array
from collections import OrderedDict
from functools import lru_cache

from .errors import BuildexError, LimitError, RegionError, MaskError

# The sixteen dye colors; banner and pattern colors are validated against them.
DYE_COLORS = ("white", "orange", "magenta", "light_blue", "yellow", "lime", "pink", "gray",
              "light_gray", "cyan", "purple", "blue", "brown", "green", "red", "black")

catalog = {"blocks": {}, "banner_patterns": None, "dye_colors": DYE_COLORS, "present": False}

MAX_BLOCKS = 2_000_000
MAX_SECTIONS = 2048
MIN_Y = -64
MAX_Y = 320        # exclusive
ORIGIN = (0, 0, 0)

# The plugin connection of the current run; None outside `buildex run`.
_client = None
# The server's Minecraft version during a run, from hello.
minecraft_version = None
# The world's named regions during a run, fetched once at its start, as region_list returns them.
named_regions = None
# The file name of the running script, which owns the regions it saves.
script_name = None
# save_region(): the regions this run saved so far, name -> record for region_save_script.
saved_regions = {}
# True under `run --no-regions`: saved regions are checked and then dropped.
regions_off = False
_branch = "main"

# Frames: a stack of the frames inside the run's own, the active one last. A frame is
# (x, y, z, turns): the world position of its (0, 0, 0), and by how many quarter turns, clockwise
# seen from above, its directions are turned against the world's.
_offsets = []
# Staging: levels[0] is committed staging visible to reads; further levels are open batches.
_levels = [OrderedDict()]
# Read dependencies keyed by world position: (state, data).
_reads = {}
# Section position -> (states, indices or None, data by cell index), least recently used first.
_sections = OrderedDict()
# Section state strings, one object per distinct state.
_interned = {}
# Active contexts.
_copies = []       # list of transform callables (world pos, block) -> [(pos, block)]
_regions = []      # list of (world boxes as ((min, max), ...), violation, copy_depth)
_masks = []        # list of (predicate, violation)
# update(): stack of active settings, and per open batch the placements to settle on exit.
_updates = []
_deferred = []
skipped_mask = 0
skipped_region = 0
# update(): world position -> (state, data) before the run's first rewrite there, for blocks the
# script did not place. A staged position absent here was placed by the script.
_rewritten = {}


def start(client, branch, origin, world, blocks, banner_patterns=None):
    """Begin a run: the connection, branch, origin, world height from hello and the catalog."""
    global _client, _branch, ORIGIN, MIN_Y, MAX_Y, skipped_mask, skipped_region
    _client = client
    _branch = branch
    ORIGIN = tuple(origin)
    MIN_Y = int(world["min_y"])
    MAX_Y = int(world["max_y"]) + 1
    catalog.pop("variants", None)
    catalog["blocks"] = {entry["id"]: entry for entry in blocks}
    from .blocks import _namespaced
    # Patterns are compared as namespaced ids, whichever form the catalog lists them in.
    catalog["banner_patterns"] = (None if banner_patterns is None
                                  else [_namespaced(name, "banner pattern") for name in banner_patterns])
    catalog["present"] = True
    _offsets.clear()
    _levels[:] = [OrderedDict()]
    _reads.clear()
    _sections.clear()
    _copies.clear()
    _regions.clear()
    _masks.clear()
    _updates.clear()
    _deferred.clear()
    _rewritten.clear()
    _turned_plain.cache_clear()
    saved_regions.clear()
    skipped_mask = skipped_region = 0
    from . import _update
    _update.reset()


def finish():
    """End a run: drop the connection and the catalog, so later use in this process is again
    unconnected and unvalidated, as outside a run."""
    global _client, minecraft_version, named_regions, script_name, regions_off
    _client = None
    minecraft_version = None
    named_regions = None
    script_name = None
    regions_off = False
    catalog.pop("variants", None)
    catalog.update(blocks={}, banner_patterns=None, present=False)


def require_connection():
    """Raise the error for world access outside `buildex run`."""
    if _client is None:
        raise BuildexError("No world is connected. Run this script with "
                           "`buildex run SCRIPT --origin X Y Z`.")


def worktree_changes(name):
    require_connection()
    return _client.worktree_changes(name)


def check_int(n, what):
    """n as an int, from any integer type (numpy's too); TypeError for anything else."""
    if type(n) is int:
        return n
    if not isinstance(n, bool) and type(n).__name__ != "bool_":
        try:
            return operator.index(n)
        except TypeError:
            pass
    raise TypeError(f"{what} must be an integer, got {type(n).__name__}")


def frame():
    """The active frame, (x, y, z, turns)."""
    return _offsets[-1] if _offsets else (*ORIGIN, 0)


def turned(x, z, turns):
    """(x, z) after quarter turns about (0, 0), clockwise seen from above: (1, 0) becomes (0, 1)."""
    for _ in range(turns % 4):
        x, z = -z, x
    return x, z


def from_frame(pos, frame):
    """The world position of a position in a frame."""
    ox, oy, oz, turns = frame
    x, z = turned(pos[0], pos[2], turns) if turns else (pos[0], pos[2])
    return x + ox, pos[1] + oy, z + oz


def into_frame(pos, frame):
    """A world position as a position in a frame."""
    ox, oy, oz, turns = frame
    x, y, z = pos[0] - ox, pos[1] - oy, pos[2] - oz
    if turns:
        x, z = turned(x, z, -turns)
    return x, y, z


def to_world(x, y, z):
    return from_frame((check_int(x, "x"), check_int(y, "y"), check_int(z, "z")), frame())


def to_local(pos):
    return into_frame(pos, frame())


@lru_cache(maxsize=4096)
def _turned_plain(block, turns):
    return block.rotated(turns)


def turned_block(block, turns):
    """block.rotated(turns), remembered for blocks without data."""
    if not turns % 4:
        return block
    return block.rotated(turns) if block.data is not None else _turned_plain(block, turns % 4)


def check_world(pos):
    x, y, z = pos
    if abs(x) > 29_999_984 or abs(z) > 29_999_984:
        raise ValueError(f"Block coordinate outside world bounds: {to_local(pos)}")
    if not MIN_Y <= y < MAX_Y:
        raise ValueError(f"Block y outside world height {MIN_Y}..{MAX_Y - 1}: {to_local(pos)}")
    return pos


def _section_of(pos):
    return (pos[0] >> 4, pos[1] >> 4, pos[2] >> 4)


def fetch_sections(positions):
    """Load the sections holding these world positions into the cache, in as few requests as
    the plugin allows. Positions already visible to reads need no section."""
    require_connection()
    missing = []
    seen = set()
    for pos in positions:
        at = _section_of(pos)
        if at in seen:
            continue
        seen.add(at)
        if at in _sections:
            _sections.move_to_end(at)
        else:
            missing.append(at)
    # At most half the cache per request, so a batch never evicts the sections it just fetched.
    step = min(_client.MAX_SECTIONS_PER_REQUEST, MAX_SECTIONS // 2)
    for start in range(0, len(missing), step):
        for at, section in zip(missing[start:start + step],
                               _client.get_sections(_branch, missing[start:start + step])):
            # One string per distinct state keeps the cache small.
            states = [_interned.setdefault(state, state) for state in section.states]
            indices = None if section.indices is None else array("H", section.indices)
            _sections[at] = (states, indices, section.block_entities)
            if len(_sections) > MAX_SECTIONS:
                _sections.popitem(last=False)


def visible(pos):
    """Return (state, data) visible to reads at a world position, or None when unread."""
    if pos in _levels[0]:
        return _levels[0][pos]
    if pos in _reads:
        return _reads[pos]
    return None


def read_world(pos):
    """Read a world position (world coordinates), caching the section and recording the dependency."""
    check_world(pos)
    found = visible(pos)
    if found is not None:
        return found
    if len(_reads) >= MAX_BLOCKS:
        raise LimitError(f"Read limit of {MAX_BLOCKS} unique positions exceeded")
    at = _section_of(pos)
    if at not in _sections:
        fetch_sections((pos,))
    states, indices, data = _sections[at]
    index = ((pos[1] & 15) * 16 + (pos[2] & 15)) * 16 + (pos[0] & 15)
    state = states[0] if indices is None else states[indices[index]]
    from .blocks import Block
    block = Block.parse(state, data.get(index), validate=False)
    # The state string exactly as the plugin wrote it, so the commit reports what was seen.
    entry = (state, block.data)
    _reads[pos] = entry
    return entry


def _described(boxes):
    """A region's world boxes for an error message, in the current frame."""
    if not boxes:
        return "an empty region"

    def local(lo, hi):
        a, b = to_local(lo), to_local(hi)
        return f"{tuple(map(min, a, b))}-{tuple(map(max, a, b))}"
    if len(boxes) == 1:
        (lo, hi), = boxes
        return f"region {local(lo, hi)}"
    lo = tuple(min(b[0][a] for b in boxes) for a in range(3))
    hi = tuple(max(b[1][a] for b in boxes) for a in range(3))
    return f"region of {len(boxes)} boxes within {local(lo, hi)}"


def _rejection(pos, produced_by, regions, masks, raising):
    """Return None when regions and masks admit a position, else "region" or "mask".

    With raising, a rejection by an error-mode region or mask raises instead."""
    from .blocks import Block
    for boxes, violation, depth in regions:
        if any(i < depth for i in produced_by):
            continue
        if not any(lo[0] <= pos[0] <= hi[0] and lo[1] <= pos[1] <= hi[1]
                   and lo[2] <= pos[2] <= hi[2] for lo, hi in boxes):
            if raising and violation == "error":
                raise RegionError(f"place_block{to_local(pos)} is outside {_described(boxes)}")
            return "region"
    for predicate, violation in masks:
        state, data = read_world(pos)
        current = turned_block(Block.parse(state, data, validate=False), -frame()[3])
        lx, ly, lz = to_local(pos)
        if not predicate(lx, ly, lz, current):
            if raising and violation == "error":
                raise MaskError(f"place_block{(lx, ly, lz)} rejected by mask over {current}")
            return "mask"
    return None


def stage(candidates):
    """Validate every candidate (world pos, block, produced_by) against regions and masks, then stage."""
    global skipped_mask, skipped_region
    accepted = []
    for pos, block, produced_by in candidates:
        check_world(pos)
        rejection = _rejection(pos, produced_by, _regions, _masks, True)
        if rejection == "region":
            skipped_region += 1
        elif rejection == "mask":
            skipped_mask += 1
        else:
            accepted.append((pos, block, produced_by))
    level = _levels[-1]
    if len(_levels) == 1:
        for pos, _, _ in accepted:
            _rewritten.pop(pos, None)
    new = len({pos for pos, _, _ in accepted if pos not in level})
    if sum(len(l) for l in _levels) + new > MAX_BLOCKS:
        raise LimitError(f"Placement limit of {MAX_BLOCKS} unique positions exceeded")
    if _updates:
        from ._update import placed
        for pos, block, produced_by in accepted:
            placed(pos, block, produced_by)
    else:
        for pos, block, _ in accepted:
            level[pos] = (str(block), block.data)
    return len(accepted)


def stage_rewrite(pos, entry, produced_by, regions, masks):
    """Stage an update() neighbour rewrite with no batch open; returns whether it was staged.

    Rewrites are bounded per placement by update() and overall by the staged-position limit.
    A block the script placed is rewritten whatever the regions and masks say: its placement
    already passed them, and a mask would otherwise see the placed block, not the world.
    Elsewhere regions and masks skip a rewrite they reject (counted) and never raise, whatever
    their violation mode: the script did not ask for that position."""
    global skipped_mask, skipped_region
    level = _levels[0]
    if pos not in level or pos in _rewritten:
        rejection = _rejection(pos, produced_by, regions, masks, False)
        if rejection == "region":
            skipped_region += 1
            return False
        if rejection == "mask":
            skipped_mask += 1
            return False
    if pos not in level:
        if len(level) + 1 > MAX_BLOCKS:
            raise LimitError(f"Placement limit of {MAX_BLOCKS} unique positions exceeded")
        _rewritten[pos] = read_world(pos)
    level[pos] = entry
    return True


def expand(pos, block):
    """Yield copies innermost first, without allocating an unbounded copy list."""
    def apply(index):
        if index == len(_copies):
            yield pos, block, frozenset()
            return
        for p, b, produced in apply(index + 1):
            yield p, b, produced
            for q, c in _copies[index](p, b):
                yield q, c, produced | {index}
    return apply(0)


def changes():
    """The run's staged placements and recorded reads as commit fields: `states` (distinct
    states, placements first), `cells` and `reads` as [x, y, z, state index], and `data`
    (cell index -> block-entity data, as a JSON object with string keys)."""
    if len(_levels) != 1:
        raise BuildexError("A batch was left open")
    states = {}

    def index(state):
        found = states.get(state)
        if found is None:
            found = states[state] = len(states)
        return found
    cells = []
    data = {}
    for (x, y, z), (state, block_data) in _levels[0].items():
        if block_data is not None:
            data[str(len(cells))] = block_data
        cells.append([x, y, z, index(state)])
    reads = [[x, y, z, index(state)] for (x, y, z), (state, _) in _reads.items()]
    return dict(states=list(states), cells=cells, data=data, reads=reads)
