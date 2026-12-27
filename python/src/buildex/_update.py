"""with update(): connection states recomputed at placement time, following vanilla rules."""
from collections import deque
from contextlib import contextmanager

from . import _core
from .blocks import Block, _is_custom, _parse_state
from .errors import BuildexError

_STEP = {"north": (0, 0, -1), "east": (1, 0, 0), "south": (0, 0, 1), "west": (-1, 0, 0),
         "up": (0, 1, 0), "down": (0, -1, 0)}
_OPPOSITE = {"north": "south", "south": "north", "east": "west", "west": "east",
             "up": "down", "down": "up"}
_CLOCKWISE = {"north": "east", "east": "south", "south": "west", "west": "north"}
_COUNTER = {"north": "west", "west": "south", "south": "east", "east": "north"}
_AXIS = {"north": "z", "south": "z", "east": "x", "west": "x", "up": "y", "down": "y"}
_HORIZONTAL = ("north", "east", "south", "west")
_FACE_INDEX = {"north": 0, "east": 1, "south": 2, "west": 3, "up": 4, "down": 5}

DEFAULT_FAMILIES = ("stairs", "fences", "walls", "panes", "bars", "gates")
OPTIONAL_FAMILIES = ("chests", "mushrooms", "snowy", "vines")
_ALIASES = {"minecraft:stairs": "stairs", "minecraft:fences": "fences", "minecraft:walls": "walls",
            "minecraft:fence_gates": "gates", "fence_gates": "gates", "minecraft:bars": "bars"}
# Vanilla Block.isExceptionForConnection: full cubes that fences, walls, panes and bars ignore.
_EXCEPTION_IDS = {"minecraft:barrier", "minecraft:carved_pumpkin", "minecraft:jack_o_lantern",
                  "minecraft:melon", "minecraft:pumpkin"}
_MUSHROOMS = {"minecraft:brown_mushroom_block", "minecraft:red_mushroom_block", "minecraft:mushroom_stem"}
_SNOW = {"minecraft:snow", "minecraft:snow_block", "minecraft:powder_snow"}
# Growing plants: head id -> (body id, growth direction), and back.
_PLANT_HEADS = {"minecraft:weeping_vines": ("minecraft:weeping_vines_plant", "down"),
                "minecraft:twisting_vines": ("minecraft:twisting_vines_plant", "up"),
                "minecraft:cave_vines": ("minecraft:cave_vines_plant", "down"),
                "minecraft:kelp": ("minecraft:kelp_plant", "up")}
_PLANT_BODIES = {body: (head, growth) for head, (body, growth) in _PLANT_HEADS.items()}
_AIR_ENTRY = ("minecraft:air", None)
_SETTLE_LIMIT = 4096

_sturdy_present = None
_families = {}
_masks = {}
_covers = {}
_parsed = {}


class _Settings:
    __slots__ = ("families", "existing")

    def __init__(self, families, existing):
        self.families = families
        self.existing = existing


def _family_name(name):
    if not isinstance(name, str):
        raise TypeError(f"update() families are names or tags, got {type(name).__name__}")
    key = name.removeprefix("#")
    key = _ALIASES.get(key, key)
    if key in DEFAULT_FAMILIES or key in OPTIONAL_FAMILIES:
        return key
    valid = ", ".join(DEFAULT_FAMILIES + OPTIONAL_FAMILIES)
    tags = ", ".join(tag for tag in _ALIASES if tag.startswith("minecraft:"))
    raise ValueError(f"Unknown update() family {name!r}; valid: {valid}, or the tags {tags}")


def update(*families, existing=True):
    """Recompute connection states of placed blocks and their neighbours as they are placed.

    With no families, the defaults in update.DEFAULT (stairs, fences, walls, panes, bars,
    gates). Naming families replaces the defaults; extend them with
    update(*update.DEFAULT, "chests"). Optional families: chests, mushrooms, snowy, vines.
    existing=False never rewrites blocks this run did not place."""
    if type(existing) is not bool:
        raise TypeError("existing must be True or False")
    chosen = set()
    for name in families:
        if not isinstance(name, str) and hasattr(name, "__iter__"):
            raise TypeError("update() takes family names as separate arguments; "
                            "unpack a list with update(*names), e.g. update(*update.DEFAULT, \"chests\")")
        chosen.add(_family_name(name))
    return _active(frozenset(chosen) if families else frozenset(DEFAULT_FAMILIES), existing)


update.DEFAULT = DEFAULT_FAMILIES


@contextmanager
def _active(families, existing):
    global _sturdy_present
    if _sturdy_present is None:
        _sturdy_present = any("sturdy" in entry for entry in _core.catalog["blocks"].values())
    if not _sturdy_present:
        raise BuildexError("update() needs the plugin's sturdy-face data, and the catalog has none; "
                           "run the script with `buildex run` against a Buildex plugin")
    settings = _Settings(families, existing)
    _core._updates.append(settings)
    try:
        yield
    finally:
        _core._updates.remove(settings)


def reset():
    """Forget facts derived from the previous run's catalog."""
    global _sturdy_present
    _sturdy_present = None
    _families.clear()
    _masks.clear()
    _covers.clear()
    _parsed.clear()


# Catalog facts ---------------------------------------------------------------------------------

def _entry(id):
    return _core.catalog["blocks"].get(id)


def _tags(id):
    entry = _entry(id)
    return entry.get("tags", ()) if entry else ()


def _has_tag(id, tag):
    return tag in _tags(id)


def _family(id):
    """The update family a block id belongs to, or None."""
    family = _families.get(id, 0)
    if family != 0:
        return family
    if _is_custom(id):
        # It doesn't react to the blocks beside it.
        _families[id] = None
        return None
    tags = set(_tags(id))
    entry = _entry(id) or {}
    properties = entry.get("properties", {})
    family = None
    if "minecraft:stairs" in tags:
        family = "stairs"
    elif "minecraft:fences" in tags:
        family = "fences"
    elif "minecraft:walls" in tags:
        family = "walls"
    elif "minecraft:fence_gates" in tags:
        family = "gates"
    elif id.endswith("glass_pane"):
        family = "panes"
    elif "minecraft:bars" in tags or id == "minecraft:iron_bars" or id.endswith("_bars"):
        family = "bars"
    elif id.endswith("chest") and "left" in properties.get("type", ()):
        family = "chests"
    elif id in _MUSHROOMS:
        family = "mushrooms"
    elif "snowy" in properties:
        family = "snowy"
    elif id in _PLANT_HEADS or id in _PLANT_BODIES:
        family = "vines"
    _families[id] = family
    return family


def _is_stairs(block):
    return _has_tag(block.id, "minecraft:stairs")


def _is_wall(block):
    return _has_tag(block.id, "minecraft:walls")


def _is_gate(block):
    return _has_tag(block.id, "minecraft:fence_gates")


def _is_bars(block):
    """Vanilla IronBarsBlock: glass panes, iron bars and the other bars."""
    return _family(block.id) in ("panes", "bars")


def _is_exception(block):
    id = block.id
    return (id in _EXCEPTION_IDS or id.endswith("shulker_box")
            or _has_tag(id, "minecraft:leaves") or _has_tag(id, "minecraft:shulker_boxes"))


def _canonical(state):
    id, props = _parse_state(state)
    if not props:
        return id
    return id + "[" + ",".join(f"{k}={props[k]}" for k in sorted(props)) + "]"


def _sturdy(block, face):
    """Whether the block's face on that side is a full square, from the catalog's sturdy data."""
    entry = _entry(block.id)
    sturdy = entry.get("sturdy") if entry else None
    if sturdy == "all":
        return True
    if not isinstance(sturdy, dict):
        return False
    masks = _masks.get(block.id)
    if masks is None:
        masks = _masks[block.id] = {_canonical(state): mask for state, mask in sturdy.items()}
    mask = masks.get(str(block))
    return mask is not None and mask[_FACE_INDEX[face]] == "x"


def _solid(block, face):
    """A sturdy face that fences, walls, panes and bars connect to; the exception list comes first."""
    return not _is_exception(block) and _sturdy(block, face)


# The staged view -------------------------------------------------------------------------------

def _step(pos, direction):
    dx, dy, dz = _STEP[direction]
    return (pos[0] + dx, pos[1] + dy, pos[2] + dz)


def _state(pos):
    """(state, data) at a world position from the staged view; air outside the world."""
    if not _core.MIN_Y <= pos[1] < _core.MAX_Y or abs(pos[0]) > 29_999_984 or abs(pos[2]) > 29_999_984:
        return _AIR_ENTRY
    return _core.read_world(pos)


def _block(entry):
    state, data = entry
    if data is not None:
        return Block.parse(state, data, validate=False)
    block = _parsed.get(state)
    if block is None:
        block = _parsed[state] = Block.parse(state, None, validate=False)
    return block


def _at(pos, direction):
    """The block beside a position, as what it looks like: that is what others connect to."""
    return _block(_state(_step(pos, direction)))._look


def _with(block, **props):
    props = {key: value for key, value in props.items() if key in block.props}
    if all(block.props[key] == value for key, value in props.items()):
        return block
    merged = block.props
    merged.update(props)
    return Block._build(block.id, merged, block.data, False)


# Rules -----------------------------------------------------------------------------------------

def _stairs_shape(block, pos):
    """StairBlock.getStairsShape: the front stair makes outer corners, the back stair inner ones."""
    facing, half = block.props.get("facing"), block.props.get("half")
    if facing not in _CLOCKWISE:
        return None
    front = _at(pos, facing)
    if _is_stairs(front) and front.props.get("half") == half:
        other = front.props.get("facing")
        if other in _AXIS and _AXIS[other] != _AXIS[facing] and _takes_shape(block, pos, _OPPOSITE[other]):
            return "outer_left" if other == _COUNTER[facing] else "outer_right"
    back = _at(pos, _OPPOSITE[facing])
    if _is_stairs(back) and back.props.get("half") == half:
        other = back.props.get("facing")
        if other in _AXIS and _AXIS[other] != _AXIS[facing] and _takes_shape(block, pos, other):
            return "inner_left" if other == _COUNTER[facing] else "inner_right"
    return "straight"


def _takes_shape(block, pos, side):
    other = _at(pos, side)
    return (not _is_stairs(other) or other.props.get("facing") != block.props.get("facing")
            or other.props.get("half") != block.props.get("half"))


def _gate_spans(gate, direction):
    """FenceGateBlock.connectsToDirection: the gate's panel runs along the connection."""
    facing = gate.props.get("facing")
    return facing in _AXIS and _AXIS[facing] == _AXIS[_CLOCKWISE[direction]]


def _fence_connects(fence, other, side):
    """FenceBlock.connectsTo for the neighbour on that side of the fence."""
    face = _OPPOSITE[side]
    if _solid(other, face):
        return True
    if _has_tag(other.id, "minecraft:fences") and (
            _has_tag(other.id, "minecraft:wooden_fences") == _has_tag(fence.id, "minecraft:wooden_fences")):
        return True
    return _is_gate(other) and _gate_spans(other, face)


def _wall_connects(other, side):
    """WallBlock.connectsTo for the neighbour on that side of the wall."""
    face = _OPPOSITE[side]
    return (_is_wall(other) or _solid(other, face) or _is_bars(other)
            or (_is_gate(other) and _gate_spans(other, face)))


def _bars_connect(other, side):
    """IronBarsBlock.attachsTo for the neighbour on that side of the pane or bars."""
    return _solid(other, _OPPOSITE[side]) or _is_bars(other) or _is_wall(other)


def _cover(above):
    """Which strips of a wall's top ("post" and the four sides) the block above covers.

    Vanilla tests the above block's collision shape at its bottom face against thin strips
    (WallBlock.isCovered). The catalog's cover field carries that test per state. Without it
    (an older plugin) this approximates: a full sturdy bottom face covers every strip; walls,
    fences, panes, bars, closed gates, standing lanterns and vertical chains are known shapes;
    anything else covers nothing.

    Since 26.4 a block tagged wall_side_shape_override (the honey block) is tested by its outline
    shape, a full cube, and no longer by its narrower collision shape."""
    if _has_tag(above.id, "minecraft:wall_side_shape_override"):
        return {"post", *_HORIZONTAL}
    entry = _entry(above.id)
    cover = entry.get("cover") if entry else None
    if cover == "all":
        return {"post", *_HORIZONTAL}
    if cover == "none":
        return set()
    if isinstance(cover, dict):
        masks = _covers.get(above.id)
        if masks is None:
            masks = _covers[above.id] = {_canonical(state): mask for state, mask in cover.items()}
        mask = masks.get(str(above), "-----")
        return {strip for strip, flag in zip(("post", *_HORIZONTAL), mask) if flag == "x"}
    if _sturdy(above, "down"):
        return {"post", *_HORIZONTAL}
    props = above.props
    if _is_wall(above):
        covered = {side for side in _HORIZONTAL if props.get(side, "none") != "none"}
        if covered or props.get("up") == "true":
            covered.add("post")
        return covered
    if _family(above.id) in ("fences", "panes", "bars"):
        return {"post", *(side for side in _HORIZONTAL if props.get(side) == "true")}
    if _is_gate(above) and props.get("open") != "true" and props.get("facing") in _AXIS:
        # The closed panel spans the axis perpendicular to facing.
        return {"post", _CLOCKWISE[props["facing"]], _COUNTER[props["facing"]]}
    if above.id.endswith("lantern") and props.get("hanging") == "false":
        return {"post"}
    if (above.id == "minecraft:chain" or above.id.endswith("_chain")) and props.get("axis") == "y":
        return {"post"}
    return set()


def _wall(block, pos, sides):
    """WallBlock sides (none/low/tall) and post; sides lists the connections to recompute."""
    props = block.props
    connected = {}
    for side in _HORIZONTAL:
        if side in sides:
            connected[side] = _wall_connects(_at(pos, side), side)
        else:
            connected[side] = props.get(side, "none") != "none"
    above = _at(pos, "up")
    cover = _cover(above)
    heights = {side: ("tall" if side in cover else "low") if connected[side] else "none"
               for side in _HORIZONTAL}
    return _with(block, up=_post(heights, above, cover), **heights)


def _post(heights, above, cover):
    """WallBlock.shouldRaisePost."""
    if _is_wall(above) and above.props.get("up") == "true":
        return "true"
    none = {side: heights[side] == "none" for side in _HORIZONTAL}
    if all(none.values()) or none["north"] != none["south"] or none["west"] != none["east"]:
        return "true"
    if (heights["north"] == "tall" and heights["south"] == "tall"
            or heights["east"] == "tall" and heights["west"] == "tall"):
        return "false"
    if _has_tag(above.id, "minecraft:wall_post_override") or "post" in cover:
        return "true"
    return "false"


def _in_wall(gate, pos):
    facing = gate.props.get("facing")
    if facing not in _CLOCKWISE:
        return gate
    wall = _is_wall(_at(pos, _CLOCKWISE[facing])) or _is_wall(_at(pos, _COUNTER[facing]))
    return _with(gate, in_wall="true" if wall else "false")


def _chest_side(chest):
    """ChestBlock.getConnectedDirection."""
    facing = chest.props.get("facing")
    return _CLOCKWISE[facing] if chest.props.get("type") == "left" else _COUNTER[facing]


def _chest_partner(chest, pos, side):
    other = _at(pos, side)
    return (other.id == chest.id and other.props.get("type") == "single"
            and other.props.get("facing") == chest.props.get("facing"))


def _plant(block, pos):
    """A growing plant is a body when the same plant continues in its growth direction."""
    if block.id in _PLANT_HEADS:
        head, (body, growth) = block.id, _PLANT_HEADS[block.id]
    else:
        body, (head, growth) = block.id, _PLANT_BODIES[block.id]
    ahead = _at(pos, growth).id
    target = body if ahead in (head, body) else head
    if target == block.id:
        return block
    props = {}
    if "berries" in block.props and "berries" in (_entry(target) or {}).get("properties", {}):
        props["berries"] = block.props["berries"]
    return Block._build(target, props, None, False)


def _own(family, block, pos):
    """Neighbour-derived properties of a block placed at pos."""
    if family == "stairs":
        shape = _stairs_shape(block, pos)
        return block if shape is None else _with(block, shape=shape)
    if family == "fences":
        return _with(block, **{side: _text(_fence_connects(block, _at(pos, side), side)) for side in _HORIZONTAL})
    if family in ("panes", "bars"):
        return _with(block, **{side: _text(_bars_connect(_at(pos, side), side)) for side in _HORIZONTAL})
    if family == "walls":
        return _wall(block, pos, _HORIZONTAL)
    if family == "gates":
        return _in_wall(block, pos)
    if family == "chests":
        facing = block.props.get("facing")
        if facing not in _CLOCKWISE:
            return block
        if _chest_partner(block, pos, _CLOCKWISE[facing]):
            return _with(block, type="left")
        if _chest_partner(block, pos, _COUNTER[facing]):
            return _with(block, type="right")
        return _with(block, type="single")
    if family == "mushrooms":
        return _with(block, **{side: _text(_at(pos, side).id != block.id) for side in _STEP})
    if family == "snowy":
        return _with(block, snowy=_text(_snow(_at(pos, "up"))))
    if family == "vines":
        return _plant(block, pos)
    return block


def _react(family, block, pos, side):
    """A block's new state after its neighbour on side changed (vanilla updateShape), or itself."""
    horizontal = side in _CLOCKWISE
    if family == "stairs":
        return _own(family, block, pos) if horizontal else block
    if family == "fences":
        return _with(block, **{side: _text(_fence_connects(block, _at(pos, side), side))}) if horizontal else block
    if family in ("panes", "bars"):
        return _with(block, **{side: _text(_bars_connect(_at(pos, side), side))}) if horizontal else block
    if family == "walls":
        if side == "down":
            return block
        return _wall(block, pos, (side,) if horizontal else ())
    if family == "gates":
        facing = block.props.get("facing")
        if facing not in _CLOCKWISE or _AXIS[side] != _AXIS[_CLOCKWISE[facing]]:
            return block
        return _in_wall(block, pos)
    if family == "chests":
        if not horizontal or block.props.get("facing") not in _CLOCKWISE:
            return block
        other = _at(pos, side)
        if other.id == block.id:
            if (block.props.get("type") == "single" and other.props.get("type") in ("left", "right")
                    and other.props.get("facing") == block.props.get("facing")
                    and _chest_side(other) == _OPPOSITE[side]):
                return _with(block, type="right" if other.props["type"] == "left" else "left")
        elif block.props.get("type") != "single" and _chest_side(block) == side:
            return _with(block, type="single")
        return block
    if family == "mushrooms":
        return _with(block, **{side: "false"}) if _at(pos, side).id == block.id else block
    if family == "snowy":
        return _with(block, snowy=_text(_snow(_at(pos, "up")))) if side == "up" else block
    if family == "vines":
        growth = (_PLANT_HEADS.get(block.id) or _PLANT_BODIES[block.id])[1]
        return _plant(block, pos) if side == growth else block
    return block


def _snow(block):
    return _has_tag(block.id, "minecraft:snow") or block.id in _SNOW


def _text(value):
    return "true" if value else "false"


# Staging ---------------------------------------------------------------------------------------

def placed(pos, block, produced_by):
    """Stage one accepted placement made while update() is active (called by _core.stage)."""
    scope = (_core._updates[-1], list(_core._regions), list(_core._masks), list(_core._offsets), produced_by)
    if len(_core._levels) > 1:
        entry = (str(block), block.data)
        _core._levels[-1][pos] = entry
        _core._deferred[-1].append((pos, entry, scope))
        return
    _settle(pos, block, scope)


def settle(pending, level):
    """Settle update() placements of the outermost batch after it merged into the staging.

    Only the last update() placement at each position counts, and only while the batch's final
    state there is still that placement."""
    latest = {}
    for record in pending:
        latest.pop(record[0], None)
        latest[record[0]] = record
    offsets = list(_core._offsets)
    try:
        for pos, entry, scope in latest.values():
            if level.get(pos) != entry:
                continue
            _core._offsets[:] = scope[3]
            _settle(pos, _block(_core._levels[0][pos]), scope)
    finally:
        _core._offsets[:] = offsets


def _settle(pos, block, scope):
    settings, regions, masks, _, produced_by = scope
    family = _family(block.id)
    if family in settings.families:
        block = _own(family, block, pos)
    _core._levels[0][pos] = (str(block), block.data)
    queue = deque([pos])
    rewrites = 0
    while queue:
        changed = queue.popleft()
        for direction in _STEP:
            neighbour = _step(changed, direction)
            if not settings.existing and neighbour not in _core._levels[0]:
                continue
            entry = _state(neighbour)
            family = _family(entry[0].split("[", 1)[0])
            if family not in settings.families:
                continue
            current = _block(entry)
            new = _react(family, current, neighbour, _OPPOSITE[direction])
            if str(new) == str(current):
                continue
            rewrites += 1
            if rewrites > _SETTLE_LIMIT:
                raise BuildexError(f"update() rewrote more than {_SETTLE_LIMIT} neighbours for one placement")
            if _core.stage_rewrite(neighbour, (str(new), new.data), produced_by, regions, masks):
                queue.append(neighbour)
