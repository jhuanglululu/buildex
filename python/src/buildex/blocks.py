"""Block states as validated canonical strings, plus the Banner, Head, Shelf, Bookshelf and Sign
factories."""
import unicodedata

from . import _core, directions
from .errors import BlockError

_FACINGS = ["north", "east", "south", "west"]
_MIRROR_FACING = {"x": {"east": "west", "west": "east"}, "z": {"north": "south", "south": "north"}}
_SIDE_PROPS = ("north", "east", "south", "west")
_RAIL_ROTATE = {
    "north_south": "east_west", "east_west": "north_south",
    "ascending_north": "ascending_east", "ascending_east": "ascending_south",
    "ascending_south": "ascending_west", "ascending_west": "ascending_north",
    "south_east": "south_west", "south_west": "north_west",
    "north_west": "north_east", "north_east": "south_east",
}
_RAIL_MIRROR = {
    "x": {"ascending_east": "ascending_west", "ascending_west": "ascending_east",
          "south_east": "south_west", "south_west": "south_east",
          "north_east": "north_west", "north_west": "north_east"},
    "z": {"ascending_north": "ascending_south", "ascending_south": "ascending_north",
          "south_east": "north_east", "north_east": "south_east",
          "south_west": "north_west", "north_west": "south_west"},
}
_STAIR_MIRROR = {"inner_left": "inner_right", "inner_right": "inner_left",
                 "outer_left": "outer_right", "outer_right": "outer_left"}
_HEAD_KINDS = {
    "player": "player_head", "zombie": "zombie_head", "skeleton": "skeleton_skull",
    "wither_skeleton": "wither_skeleton_skull", "creeper": "creeper_head",
    "dragon": "dragon_head", "piglin": "piglin_head",
}
_HEAD_IDS = {}
for _kind, _id in _HEAD_KINDS.items():
    _HEAD_IDS["minecraft:" + _id] = (_kind, False)
    _HEAD_IDS["minecraft:" + _id.replace("_head", "_wall_head").replace("_skull", "_wall_skull")] = (_kind, True)
_AIR = {"minecraft:air", "minecraft:cave_air", "minecraft:void_air"}


def _namespaced(name, what="block id"):
    """The name with its namespace. Only blocks can have another than minecraft: a server's custom
    blocks."""
    if not isinstance(name, str) or not name:
        raise BlockError(f"{what} must be a non-empty string")
    if ":" in name:
        namespace, _, rest = name.partition(":")
        if not namespace or not rest:
            raise BlockError(f"{what} must be namespace:name: {name}")
        if namespace != "minecraft" and what != "block id":
            raise BlockError(f"Only minecraft: {what}s are supported: {name}")
        return name
    return "minecraft:" + name


def _is_custom(id):
    """Whether a block id is one of a server's custom blocks, which look like a vanilla one."""
    return not id.startswith("minecraft:")


def _canonical_props(entry, props):
    """Fill defaults from the catalog entry and validate names and values."""
    values = {}
    default = entry["default_state"]
    if "[" in default:
        for pair in default[default.index("[") + 1:-1].split(","):
            key, _, value = pair.partition("=")
            values[key] = value
    for key, value in props.items():
        if key not in entry["properties"]:
            names = ", ".join(sorted(entry["properties"])) or "none"
            raise BlockError(f"{entry['id'].removeprefix('minecraft:')} has no property {key}; "
                             f"properties: {names}")
        text = _value_text(value)
        if text not in entry["properties"][key]:
            raise BlockError(
                f"{entry['id'].removeprefix('minecraft:')} has no {key}={text}; "
                f"valid: {', '.join(entry['properties'][key])}")
        values[key] = text
    return values


def _value_text(value):
    if isinstance(value, bool) or type(value).__name__ == "bool_":     # numpy's is no bool
        return "true" if value else "false"
    return str(value)


def _parse_state(state):
    if not isinstance(state, str) or len(state) > 512:
        raise BlockError("Block state must be a string of at most 512 characters")
    body, _, rest = state.partition("[")
    props = {}
    if rest:
        if not rest.endswith("]"):
            raise BlockError(f"Malformed block state: {state}")
        for pair in rest[:-1].split(","):
            if not pair:
                continue
            key, sep, value = pair.partition("=")
            if not sep or not key or not value:
                raise BlockError(f"Malformed block state: {state}")
            props[key.strip()] = value.strip()
    return _namespaced(body.strip()), props


class Block(str):
    """A canonical block state string with structured access.

    Block("oak_log", axis="y") == "minecraft:oak_log[axis=y]". Missing properties take their
    defaults; unknown ids, properties and values raise BlockError naming the valid choices.
    """
    def __new__(cls, id, **props):
        return cls._build(_namespaced(id), props, None, True)

    @classmethod
    def _build(cls, id, props, data, validate):
        entry = _core.catalog["blocks"].get(id) if _core.catalog["present"] else None
        if validate and _core.catalog["present"] and entry is None:
            raise BlockError(f"Unknown block id: {id}")
        if entry is not None:
            values = _canonical_props(entry, props)
        else:
            values = {k: _value_text(v) for k, v in props.items()}
        target = cls
        # A custom block has no data, whatever its name ends with.
        if cls is Block and not _is_custom(id):
            if id.endswith("_banner"):
                target = Banner
            elif id in _HEAD_IDS:
                target = Head
            elif id == "minecraft:chiseled_bookshelf":
                target = Bookshelf
            elif id.endswith("_shelf"):
                target = Shelf
            elif id.endswith("_sign"):
                target = Sign
        data = _written(data)
        if target is Bookshelf and data is None:
            data = {"items": ["book" if values.get(f"slot_{i}_occupied") == "true" else None for i in range(6)]}
        data = target._normalize_data(id, data, validate)
        if target is Bookshelf and validate:
            values.update({f"slot_{i}_occupied": _value_text(item is not None) for i, item in enumerate(data["items"])})
        text = id
        if values:
            text += "[" + ",".join(f"{k}={values[k]}" for k in sorted(values)) + "]"
        self = str.__new__(target, text)
        object.__setattr__(self, "_id", id)
        object.__setattr__(self, "_props", values)
        object.__setattr__(self, "_data", data)
        return self

    @staticmethod
    def _normalize_data(id, data, validate):
        return None

    @classmethod
    def parse(cls, state, data=None, validate=True):
        """Parse "oak_stairs[facing=north]" (namespace optional) into a Block, filling defaults."""
        if isinstance(state, Block) and data is None:
            return state
        id, props = _parse_state(state)
        return Block._build(id, props, data, validate)

    @property
    def id(self):
        return self._id

    @property
    def name(self):
        return self._id.removeprefix("minecraft:")

    @property
    def props(self):
        return dict(self._props)

    @property
    def data(self):
        return None if self._data is None else _copy_json(self._data)

    @property
    def tags(self):
        entry = _core.catalog["blocks"].get(self._id)
        return frozenset(entry["tags"]) if entry else frozenset()

    @property
    def is_air(self):
        return self._id in _AIR

    @property
    def _look(self):
        """The vanilla block that a custom block looks like to players and in pictures. Any other
        block is its own look."""
        if not _is_custom(self._id):
            return self
        looks = (_core.catalog["blocks"].get(self._id) or {}).get("looks_like")
        if looks is None:
            raise BlockError(f"What {self._id} looks like is known only in a script that "
                             f"`buildex run` runs")
        return Block.parse(looks[str(self)], validate=False)

    def _looking(self, turned):
        """The state of this custom block that looks as turned(look). Of several it is the one with
        the most properties as here, and without one the block stays as it is."""
        if not self._props:
            return self
        look = self._look
        wanted = turned(look)
        if wanted == look:
            return self
        looks = _core.catalog["blocks"][self._id]["looks_like"]
        fitting = [Block.parse(state, validate=False) for state, other in sorted(looks.items())
                   if Block.parse(other, validate=False) == wanted]
        return max(fitting, default=self, key=lambda block: sum(
            block._props[name] == value for name, value in self._props.items()))

    def is_(self, id):
        return self._id == _namespaced(id)

    def set(self, **props):
        merged = dict(self._props)
        merged.update(props)
        return Block._build(self._id, merged, self._data, True)

    def record(self, x, y, z):
        cell = dict(x=x, y=y, z=z, state=str(self))
        if self._data is not None:
            cell["data"] = self.data
        return cell

    def whole(self, x, y, z):
        """Records of every part of a block that takes two positions, as a list: both halves of a
        door or a tall plant from the lower one at (x, y, z), or a bed from its foot there to its
        head toward facing. For any other block, its one record.

        The parts are known from the block's properties, so outside `buildex run` name them:
        Block("oak_door", half="lower", facing="south")."""
        if self._props.get("half") in ("lower", "upper"):
            return [self.set(half="lower").record(x, y, z),
                    self.set(half="upper").record(x, y + 1, z)]
        if self._props.get("part") in ("head", "foot"):
            dx, _, dz = directions.step(self._props["facing"])
            return [self.set(part="foot").record(x, y, z),
                    self.set(part="head").record(x + dx, y, z + dz)]
        return [self.record(x, y, z)]

    def rotated(self, turns):
        """Rotate directional properties by 90-degree clockwise steps around the vertical axis."""
        turns = _core.check_int(turns, "turns") % 4
        if _is_custom(self._id):
            return self._looking(lambda look: look.rotated(turns)) if turns else self
        props = dict(self._props)
        for _ in range(turns):
            props = _rotate_once(props)
        return Block._build(self._id, props, self._data, False)

    def mirrored(self, axis):
        """Mirror directional properties across the plane perpendicular to axis ("x" or "z")."""
        if axis not in ("x", "z"):
            raise ValueError("axis must be 'x' or 'z'")
        if _is_custom(self._id):
            return self._looking(lambda look: look.mirrored(axis))
        props = dict(self._props)
        if "facing" in props:
            props["facing"] = _MIRROR_FACING[axis].get(props["facing"], props["facing"])
        if "orientation" in props:
            props["orientation"] = "_".join(_MIRROR_FACING[axis].get(side, side)
                                            for side in props["orientation"].split("_"))
        if "rotation" in props:
            r = int(props["rotation"])
            props["rotation"] = str((16 - r) % 16 if axis == "x" else (8 - r) % 16)
        if "shape" in props:
            if props["shape"] in _RAIL_MIRROR[axis]:
                props["shape"] = _RAIL_MIRROR[axis][props["shape"]]
            elif props["shape"] in _STAIR_MIRROR:
                props["shape"] = _STAIR_MIRROR[props["shape"]]
        if "hinge" in props:
            props["hinge"] = {"left": "right", "right": "left"}[props["hinge"]]
        if "type" in props and props["type"] in ("left", "right"):
            props["type"] = {"left": "right", "right": "left"}[props["type"]]
        a, b = ("east", "west") if axis == "x" else ("north", "south")
        if a in props and b in props:
            props[a], props[b] = props[b], props[a]
        data = self.data
        if isinstance(self, Shelf):
            order = [2, 1, 0, 5, 4, 3] if isinstance(self, Bookshelf) else [2, 1, 0]
            data["items"] = [data["items"][i] for i in order]
            if isinstance(self, Bookshelf):
                for i, item in enumerate(data["items"]):
                    props[f"slot_{i}_occupied"] = _value_text(item is not None)
                last = data["last_interacted_slot"]
                data["last_interacted_slot"] = order.index(last) if last >= 0 else -1
        return Block._build(self._id, props, data, False)

    def __repr__(self):
        return f"Block({str(self)!r})"

    def __reduce__(self):
        return (Block.parse, (str(self), self.data, False))


# Block-entity fields the plugin adds to section data for the renderer. A commit never takes
# them, so reading drops them: the written fields that remain (banner patterns, head profile,
# shelf and chiseled bookshelf items, sign text) place an exact copy, and other block entities
# (chests, pots) read as plain blocks.
_SHOWN = frozenset({"clientSnbt", "powered", "animation", "shelfItems"})


def _written(data):
    """Block-entity data without the shown fields; None when nothing else is left."""
    if not isinstance(data, dict) or not _SHOWN.intersection(data):
        return data
    data = {key: value for key, value in data.items() if key not in _SHOWN}
    return data or None


def _rotate_once(props):
    props = dict(props)
    if "facing" in props and props["facing"] in _FACINGS:
        props["facing"] = _FACINGS[(_FACINGS.index(props["facing"]) + 1) % 4]
    if "axis" in props and props["axis"] in ("x", "z"):
        props["axis"] = "z" if props["axis"] == "x" else "x"
    if "rotation" in props:
        props["rotation"] = str((int(props["rotation"]) + 4) % 16)
    if "shape" in props and props["shape"] in _RAIL_ROTATE:
        props["shape"] = _RAIL_ROTATE[props["shape"]]
    if "orientation" in props:
        props["orientation"] = "_".join(directions.right(side) if side in _FACINGS else side
                                        for side in props["orientation"].split("_"))
    if all(side in props for side in _SIDE_PROPS):
        n, e, s, w = (props[side] for side in _SIDE_PROPS)
        props["east"], props["south"], props["west"], props["north"] = n, e, s, w
    return props


def _copy_json(value):
    import json
    return json.loads(json.dumps(value))


class Banner(Block):
    """A standing or wall banner with dyed patterns. One of the five block kinds that carry
    data, with heads, shelves, chiseled bookshelves and signs."""

    def __new__(cls, color, patterns=(), wall=False, facing="north", rotation=0):
        color = _dye(color, "banner color")
        id = f"minecraft:{color}_wall_banner" if wall else f"minecraft:{color}_banner"
        props = {"facing": facing} if wall else {"rotation": rotation}
        return Block._build(id, props, {"patterns": _patterns(patterns)}, True)

    @staticmethod
    def _normalize_data(id, data, validate):
        if data is None:
            return {"patterns": []}
        if not isinstance(data, dict) or "patterns" not in data:
            raise BlockError("Banner data must be {'patterns': [[pattern, color], ...]}")
        return {"patterns": _patterns(data["patterns"], validate)}

    @property
    def color(self):
        return self.name.replace("_wall_banner", "").replace("_banner", "")

    @property
    def patterns(self):
        return [tuple(p) for p in self._data["patterns"]]

    @property
    def wall(self):
        return self._id.endswith("_wall_banner")


class Head(Block):
    """A player or mob head. Player heads carry a profile texture or player name."""

    def __new__(cls, kind="player", texture=None, player=None, wall=False, facing="north", rotation=0):
        if kind not in _HEAD_KINDS:
            raise BlockError(f"Unknown head kind {kind!r}; valid: {', '.join(_HEAD_KINDS)}")
        base = _HEAD_KINDS[kind]
        id = "minecraft:" + (base.replace("_head", "_wall_head").replace("_skull", "_wall_skull") if wall else base)
        props = {"facing": facing} if wall else {"rotation": rotation}
        data = {"texture": texture, "player": player} if kind == "player" else None
        if kind != "player" and (texture is not None or player is not None):
            raise BlockError("Only player heads take a texture or player")
        return Block._build(id, props, data, True)

    @staticmethod
    def _normalize_data(id, data, validate):
        kind = _HEAD_IDS[id][0]
        if kind != "player":
            return {"texture": None, "player": None} if data is None else _head_data(data)
        return _head_data(data or {})

    @property
    def kind(self):
        return _HEAD_IDS[self._id][0]

    @property
    def texture(self):
        return self._data.get("texture")

    @property
    def player(self):
        return self._data.get("player")

    @property
    def wall(self):
        return _HEAD_IDS[self._id][1]


class Shelf(Block):
    """Three display slots, each an id, {id, count, components?}, or None. Visual components only."""

    def __new__(cls, wood="oak", items=(), align_items_to_bottom=False, **props):
        return Block._build(_namespaced(wood if wood.endswith("_shelf") else wood + "_shelf"),
                            props, {"items": list(items), "align_items_to_bottom": align_items_to_bottom}, True)

    @staticmethod
    def _normalize_data(id, data, validate):
        return _storage_data(data, 3)

    @property
    def items(self):
        return self.data["items"]


class Bookshelf(Shelf):
    """Six chiseled bookshelf slots; occupancy properties follow supplied items."""

    def __new__(cls, items=(), last_interacted_slot=-1, **props):
        data = _storage_data({"items": list(items), "last_interacted_slot": last_interacted_slot}, 6)
        props.update({f"slot_{i}_occupied": item is not None for i, item in enumerate(data["items"])})
        return Block._build("minecraft:chiseled_bookshelf", props, data, True)

    @staticmethod
    def _normalize_data(id, data, validate):
        return _storage_data(data, 6)


def _storage_data(data, size):
    data = {} if data is None else data
    allowed = {"items", "align_items_to_bottom" if size == 3 else "last_interacted_slot"}
    if not isinstance(data, dict) or set(data) - allowed:
        raise BlockError("Shelf data contains unsupported fields")
    items = data.get("items", [])
    if not isinstance(items, (list, tuple)) or len(items) > size:
        raise BlockError(f"Shelf holds at most {size} slots")
    result = []
    for item in items:
        if item is None:
            result.append(None)
            continue
        item = {"id": item} if isinstance(item, str) else item
        if not isinstance(item, dict) or set(item) - {"id", "count", "components"}:
            raise BlockError("Shelf items take id, count and visual components only")
        id = _namespaced(item.get("id"), "item id")
        count = item.get("count", 1)
        if type(count) is not int or not 1 <= count <= (1 if size == 6 else 99):
            raise BlockError("Invalid shelf item count")
        if size == 6 and id not in {"minecraft:book", "minecraft:written_book", "minecraft:writable_book", "minecraft:enchanted_book", "minecraft:knowledge_book"}:
            raise BlockError("Chiseled bookshelf slots require books")
        normalized = {"id": id, "count": count}
        components = _visual_components(item.get("components", {}))
        if components:
            normalized["components"] = components
        result.append(normalized)
    result += [None] * (size - len(result))
    if size == 3:
        align = data.get("align_items_to_bottom", False)
        if type(align) is not bool:
            raise BlockError("align_items_to_bottom must be boolean")
        return {"items": result, "align_items_to_bottom": align}
    slot = data.get("last_interacted_slot", -1)
    if type(slot) is not int or not -1 <= slot <= 5:
        raise BlockError("last_interacted_slot must be -1..5")
    return {"items": result, "last_interacted_slot": slot}


def _visual_components(components):
    import json
    allowed = {"profile", "dyed_color", "enchantment_glint_override", "item_model",
               "banner_patterns", "base_color", "pot_decorations"}
    if not isinstance(components, dict):
        raise BlockError("Visual item components must be a dict")
    result = {}
    for key, value in components.items():
        key = _namespaced(key, "component")
        if key.removeprefix("minecraft:") not in allowed:
            raise BlockError(f"Unsupported visual item component: {key}")
        result[key] = _pot_decorations(value) if key == "minecraft:pot_decorations" else value
    try:
        encoded = json.dumps(result, allow_nan=False)
    except (TypeError, ValueError):
        raise BlockError("Visual item components must be finite JSON values") from None
    if len(encoded) > 16384:
        raise BlockError("Visual item components exceed 16384 characters")
    def bounded(value, depth=0):
        if depth > 8 or value is None or type(value) not in (dict, list, str, int, bool):
            raise BlockError("Invalid visual item component value")
        if isinstance(value, dict):
            for key, child in value.items():
                if not isinstance(key, str):
                    raise BlockError("Visual component keys must be strings")
                bounded(child, depth + 1)
        elif isinstance(value, list):
            for child in value:
                bounded(child, depth + 1)
    bounded(result)
    return json.loads(encoded)


def _pot_decorations(value):
    # Vanilla 26.3 shape: optional back/left/right/front, each an item id or {id, count}.
    if not isinstance(value, dict) or set(value) - {"back", "left", "right", "front"}:
        raise BlockError("pot_decorations is a dict of back, left, right and front items")
    result = {}
    for side, item in value.items():
        if isinstance(item, str):
            result[side] = _namespaced(item, "pot decoration item")
            continue
        if not isinstance(item, dict) or "id" not in item or set(item) - {"id", "count"}:
            raise BlockError("A pot side is an item id or {'id', 'count'}")
        count = item.get("count", 1)
        if type(count) is not int or not 1 <= count <= 99:
            raise BlockError("Invalid pot decoration item count")
        result[side] = dict(item, id=_namespaced(item["id"], "pot decoration item"))
    return result


def _head_data(data):
    if not isinstance(data, dict):
        raise BlockError("Head data must be {'texture': ..., 'player': ...}")
    texture, player = data.get("texture"), data.get("player")
    if texture is not None and (not isinstance(texture, str) or len(texture) > 4096):
        raise BlockError("Head texture must be a base64 string of at most 4096 characters")
    if player is not None and (not isinstance(player, str) or not 1 <= len(player) <= 16):
        raise BlockError("Head player must be a name of 1-16 characters")
    return {"texture": texture, "player": player}


def _dye(color, what):
    if not isinstance(color, str):
        raise BlockError(f"{what} must be a string")
    color = color.lower()
    colors = _core.catalog["dye_colors"]
    if colors is not None and color not in colors:
        raise BlockError(f"Unknown {what} {color!r}; valid: {', '.join(colors)}")
    return color


def _patterns(patterns, validate=True):
    result = []
    known = _core.catalog["banner_patterns"]
    for item in patterns:
        try:
            pattern, color = item
        except (TypeError, ValueError):
            raise BlockError("Each banner pattern is a (pattern, color) pair") from None
        pattern = _namespaced(pattern, "banner pattern")
        if validate and known is not None and pattern not in known:
            raise BlockError(f"Unknown banner pattern {pattern}; valid: {', '.join(known)}")
        result.append([pattern, _dye(color, "pattern color") if validate else color])
    if len(result) > 16:
        raise BlockError("A banner takes at most 16 patterns")
    return result


SIGN_LINES = 4
MAX_SIGN_LINE = 256
_SIGN_SUFFIXES = ("_wall_hanging_sign", "_hanging_sign", "_wall_sign", "_sign")


class Sign(Block):
    """A standing, wall or hanging sign with plain text on its front and back.

    Each side takes up to four lines of plain strings (a single string is one line), a dye color
    and a glowing flag; the back takes the front's color and glow unless given. Text is plain
    only: no formatting, no click events. wall=True makes a wall sign facing `facing`;
    hanging=True a hanging sign, hung from the ceiling with `rotation` or, with wall=True, from
    a wall facing `facing`. A standing sign takes `rotation` 0-15."""

    def __new__(cls, wood="oak", front=(), back=(), wall=False, hanging=False, facing="north",
                rotation=0, color="black", glowing=False, back_color=None, back_glowing=None,
                waxed=False):
        for name, value in (("wall", wall), ("hanging", hanging), ("glowing", glowing),
                            ("waxed", waxed)):
            if type(value) is not bool:
                raise BlockError(f"Sign {name} must be True or False, got {value!r}")
        if back_glowing is not None and type(back_glowing) is not bool:
            raise BlockError(f"Sign back_glowing must be True, False or None, got {back_glowing!r}")
        suffix = ("_wall_hanging_sign" if wall else "_hanging_sign") if hanging else (
            "_wall_sign" if wall else "_sign")
        id = "minecraft:" + _sign_wood(wood, suffix) + suffix
        color = _dye(color, "sign color")
        data = {"front": _sign_side(front, color, glowing, "front"),
                "back": _sign_side(back, color if back_color is None else _dye(back_color, "sign back_color"),
                                   glowing if back_glowing is None else back_glowing, "back"),
                "waxed": waxed}
        props = {"facing": facing} if wall else {"rotation": rotation}
        return Block._build(id, props, data, True)

    @staticmethod
    def _normalize_data(id, data, validate):
        if data is None:
            data = {"front": _sign_side((), "black", False, "front"),
                    "back": _sign_side((), "black", False, "back"), "waxed": False}
        return _sign_data(data, validate)

    @property
    def wood(self):
        name = self.name
        for suffix in _SIGN_SUFFIXES:
            if name.endswith(suffix):
                return name[:-len(suffix)]
        return name

    @property
    def front(self):
        """The four front lines."""
        return tuple(self._data["front"]["lines"])

    @property
    def back(self):
        """The four back lines."""
        return tuple(self._data["back"]["lines"])

    @property
    def wall(self):
        return "_wall_" in self._id

    @property
    def hanging(self):
        return self._id.endswith("_hanging_sign")

    @property
    def color(self):
        """The dye color of the front text."""
        return self._data["front"]["color"]

    @property
    def glowing(self):
        """Whether the front text glows."""
        return self._data["front"]["glowing"]

    @property
    def back_color(self):
        return self._data["back"]["color"]

    @property
    def back_glowing(self):
        return self._data["back"]["glowing"]

    @property
    def waxed(self):
        return self._data["waxed"]


def _sign_wood(wood, suffix):
    if not isinstance(wood, str) or not wood:
        raise BlockError(f"Sign wood must be a wood name such as 'oak', got {wood!r}")
    wood = wood.removeprefix("minecraft:")
    if not _core.catalog["present"]:
        return wood
    blocks = _core.catalog["blocks"]
    if "minecraft:" + wood + suffix not in blocks:
        woods = sorted(id.removeprefix("minecraft:")[:-len(suffix)] for id in blocks
                       if id.endswith(suffix) and (suffix != "_sign" or not id.endswith(_SIGN_SUFFIXES[:3]))
                       and (suffix != "_hanging_sign" or not id.endswith("_wall_hanging_sign")))
        kind = suffix.strip("_").replace("_", " ")
        raise BlockError(f"Unknown {kind} wood {wood!r}; valid: {', '.join(woods) or 'none'}")
    return wood


def _sign_side(lines, color, glowing, side):
    if isinstance(lines, str):
        lines = (lines,)
    if not isinstance(lines, (list, tuple)):
        raise BlockError(f"Sign {side} is a string or a list of up to {SIGN_LINES} strings, "
                         f"got {type(lines).__name__}")
    if len(lines) > SIGN_LINES:
        raise BlockError(f"Sign {side} has {len(lines)} lines; a side holds at most {SIGN_LINES}")
    for number, line in enumerate(lines, 1):
        _sign_line(line, side, number)
    return {"lines": [str(line) for line in lines] + [""] * (SIGN_LINES - len(lines)),
            "color": color, "glowing": glowing}


def _sign_line(line, side, number):
    if not isinstance(line, str):
        raise BlockError(f"Sign {side} line {number} must be a plain string, got "
                         f"{type(line).__name__}; sign text takes no components or click events")
    if len(line) > MAX_SIGN_LINE:
        raise BlockError(f"Sign {side} line {number} has {len(line)} characters; "
                         f"at most {MAX_SIGN_LINE}")
    for char in line:
        if char == "\u00a7":
            raise BlockError(f"Sign {side} line {number} holds the formatting sign \u00a7; "
                             f"sign text is plain, without formatting codes")
        if unicodedata.category(char) == "Cc":
            raise BlockError(f"Sign {side} line {number} holds the control character "
                             f"U+{ord(char):04X}; each line is one line of plain text")


def _sign_data(data, validate):
    """Sign data in the commit's shape: {front: {lines, color, glowing}, back: {...}, waxed}."""
    if not isinstance(data, dict) or set(data) != {"front", "back", "waxed"}:
        raise BlockError("Sign data must be {'front': side, 'back': side, 'waxed': bool}")
    result = {}
    for side in ("front", "back"):
        value = data[side]
        if not isinstance(value, dict) or set(value) != {"lines", "color", "glowing"}:
            raise BlockError(f"Sign data {side} must be {{'lines': [4 strings], 'color': dye, "
                             f"'glowing': bool}}")
        lines = value["lines"]
        if not isinstance(lines, (list, tuple)) or len(lines) != SIGN_LINES:
            raise BlockError(f"Sign data {side} lines must be a list of {SIGN_LINES} strings")
        for number, line in enumerate(lines, 1):
            if validate:
                _sign_line(line, side, number)
            elif not isinstance(line, str):
                raise BlockError(f"Sign {side} line {number} must be a plain string")
        if type(value["glowing"]) is not bool:
            raise BlockError(f"Sign data {side} glowing must be True or False")
        color = _dye(value["color"], f"sign {side} color") if validate else value["color"]
        result[side] = {"lines": list(lines), "color": color, "glowing": value["glowing"]}
    if type(data["waxed"]) is not bool:
        raise BlockError("Sign data waxed must be True or False")
    result["waxed"] = data["waxed"]
    return result
