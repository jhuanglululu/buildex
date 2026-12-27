"""Sponge schematic files (`.schem`, gzip-compressed NBT) as lists of records.

`load` reads Sponge versions 2 and 3; `save` writes version 3. Records are
`{x, y, z, state, data?}` with the minimum corner at 0 0 0. Banners, heads, shelves, chiseled
bookshelves and signs keep their data through a file (a sign's text as plain text); other block
entities read as plain blocks."""
import gzip
import json
import os
import time
import unicodedata
import zlib
from pathlib import Path

from . import _core, _nbt
from .blocks import Block, _AIR, _HEAD_IDS
from .errors import FileError, LimitError

MAX_BLOCKS = 2_000_000
MAX_INFLATED = 256 * 1024 * 1024
# Minecraft's data version per release, written as the file's DataVersion.
DATA_VERSIONS = {"26.3": 5023, "26.4": 5136, "26.4.1": 5141}
DEFAULT_DATA_VERSION = DATA_VERSIONS["26.4.1"]
# Minecraft 1.21.5, the first release that saves text components as NBT; files from before it
# hold sign text as JSON strings.
_NBT_TEXT_DATA_VERSION = 4325
AIR = "minecraft:air"
_VISUAL_COMPONENTS = {"profile", "dyed_color", "enchantment_glint_override", "item_model",
                      "banner_patterns", "base_color", "pot_decorations"}


def load(path):
    """Records for every cell of the schematic, air included, in x, then z, then y order.
    Places nothing. States are checked against the catalog when one is loaded."""
    size, states, entities, data_version = read_file(path)
    width, _, length = size
    parsed = {}
    records = []
    for index, state in enumerate(states):
        x, z, y = index % width, index // width % length, index // (width * length)
        nbt = entities.get(index)
        written = written_from_nbt(state, nbt, data_version) if nbt is not None else None
        if written is None:
            block = parsed.get(state)
            if block is None:
                block = parsed[state] = Block.parse(state)
        else:
            block = Block.parse(state, written)
        records.append(block.record(x, y, z))
    return records


def save(path, records, overwrite=False):
    """Write records as a Sponge version 3 schematic, moved so the minimum corner is 0 0 0.
    Cells no record names are air. Refuses an existing file unless overwrite is True."""
    path = check_path(path)
    if type(overwrite) is not bool:
        raise TypeError("overwrite must be True or False")
    if not overwrite and path.exists():
        raise FileError(f"{path} already exists. Pass overwrite=True to replace it.")
    cells = {}
    for record in records:
        position = tuple(_core.check_int(record[key], key) for key in ("x", "y", "z"))
        cells[position] = Block.parse(record["state"], record.get("data"))
        if len(cells) > MAX_BLOCKS:
            raise LimitError(f"A schematic holds at most {MAX_BLOCKS} blocks")
    if not cells:
        raise FileError("A schematic needs at least one record")
    low = [min(position[i] for position in cells) for i in range(3)]
    high = [max(position[i] for position in cells) for i in range(3)]
    size = tuple(hi - lo + 1 for lo, hi in zip(low, high))
    check_size(size)
    width, _, length = size
    states = [AIR] * (size[0] * size[1] * size[2])
    entities = {}
    for (x, y, z), block in cells.items():
        index = (x - low[0]) + (z - low[2]) * width + (y - low[1]) * width * length
        states[index] = str(block)
        if block.data is not None:
            entities[index] = nbt_from_data(block.id, block.data, {})
    version = DATA_VERSIONS.get(getattr(_core, "minecraft_version", None), DEFAULT_DATA_VERSION)
    write_file(path, size, states, entities, version, overwrite)


# Files -------------------------------------------------------------------------------------

def check_path(path):
    if not isinstance(path, (str, os.PathLike)) or not str(path):
        raise FileError(f"A schematic path is a non-empty string, got {path!r}")
    path = Path(path)
    if path.suffix != ".schem":
        raise FileError(f"Schematic path {str(path)!r} must end in .schem")
    return path


def check_size(size):
    if any(not 1 <= n <= 65535 for n in size):
        raise FileError(f"Schematic size {'x'.join(map(str, size))} is outside 1..65535 per side")
    if size[0] * size[1] * size[2] > MAX_BLOCKS:
        raise LimitError(f"Schematic size {'x'.join(map(str, size))} holds more than "
                         f"{MAX_BLOCKS} blocks")


def read_file(path):
    """((width, height, length), states in x, z, y order, {cell index: block-entity NBT}, the
    file's DataVersion or None)."""
    path = check_path(path)
    try:
        raw = path.read_bytes()
    except OSError as error:
        raise FileError(f"Cannot read schematic {path}: {error.strerror or error}") from None
    try:
        return _parse(raw)
    except (_nbt.NBTError, zlib.error, EOFError, KeyError, TypeError, ValueError) as error:
        if isinstance(error, (FileError, LimitError)):
            raise
        raise FileError(f"{path} is not a readable Sponge schematic: {error}") from None


def _parse(raw):
    if raw[:2] == b"\x1f\x8b":
        inflater = zlib.decompressobj(16 + zlib.MAX_WBITS)
        raw = inflater.decompress(raw, MAX_INFLATED)
        if inflater.unconsumed_tail:
            raise FileError(f"The schematic inflates to more than {MAX_INFLATED} bytes")
    _, root = _nbt.read(raw)
    schematic = root["Schematic"] if isinstance(root.get("Schematic"), dict) else root
    version = int(schematic.get("Version", 1))
    data_version = int(schematic["DataVersion"]) if "DataVersion" in schematic else None
    if version not in (2, 3):
        raise FileError(f"Sponge schematic version {version}; Buildex reads versions 2 and 3")
    size = tuple(int(schematic[key]) & 0xFFFF for key in ("Width", "Height", "Length"))
    check_size(size)
    blocks = schematic["Blocks"] if version == 3 else schematic
    palette = {}
    for state, index in blocks["Palette"].items():
        palette[int(index)] = state if ":" in state.split("[", 1)[0] else "minecraft:" + state
    data = blocks["Data"] if version == 3 else schematic["BlockData"]
    total = size[0] * size[1] * size[2]
    states = []
    value = shift = 0
    for byte in data:
        value |= (byte & 0x7F) << shift
        if byte & 0x80:
            shift += 7
            if shift > 28:
                raise FileError("The block data has a palette index longer than 5 bytes")
            continue
        if value not in palette:
            raise FileError(f"The block data uses palette index {value}, which the palette lacks")
        states.append(palette[value])
        value = shift = 0
        if len(states) == total:
            break
    if len(states) != total:
        raise FileError(f"The block data holds {len(states)} cells; the size needs {total}")
    listed = (blocks.get("BlockEntities") if version == 3
              else schematic.get("BlockEntities", schematic.get("TileEntities"))) or []
    entities = {}
    for entry in listed:
        position = entry.get("Pos") if isinstance(entry, dict) else None
        if position is None or len(position) != 3:
            continue
        x, y, z = (int(n) for n in position)
        if not (0 <= x < size[0] and 0 <= y < size[1] and 0 <= z < size[2]):
            continue
        payload = entry.get("Data") if version == 3 else entry
        if isinstance(payload, dict):
            entities[x + z * size[0] + y * size[0] * size[2]] = payload
    return size, states, entities, data_version


def write_file(path, size, states, entities, data_version, overwrite):
    """Write a Sponge version 3 file: states in x, z, y order, entities {index: (id, nbt)}."""
    palette = {}
    encoded = bytearray()
    for state in states:
        index = palette.setdefault(state, len(palette))
        while index > 0x7F:
            encoded.append(index & 0x7F | 0x80)
            index >>= 7
        encoded.append(index)
    width, _, length = size
    listed = []
    for index in sorted(entities):
        block_id, nbt = entities[index]
        x, z, y = index % width, index // width % length, index // (width * length)
        listed.append({"Pos": _nbt.IntArray([x, y, z]), "Id": block_id, "Data": nbt})
    schematic = {
        "Version": _nbt.Int(3),
        "DataVersion": _nbt.Int(data_version),
        "Metadata": {"Name": path.stem, "Date": _nbt.Long(int(time.time() * 1000))},
        "Width": _nbt.Short(_signed16(size[0])),
        "Height": _nbt.Short(_signed16(size[1])),
        "Length": _nbt.Short(_signed16(size[2])),
        "Offset": _nbt.IntArray([0, 0, 0]),
        "Blocks": {
            "Palette": {state: _nbt.Int(index) for state, index in palette.items()},
            "Data": _nbt.ByteArray(encoded),
            "BlockEntities": _nbt.List(listed),
        },
    }
    data = gzip.compress(_nbt.write("", {"Schematic": schematic}))
    if not path.parent.is_dir():
        raise FileError(f"The folder of {path} does not exist")
    partial = path.with_name(f".{path.name}.partial-{os.getpid()}")
    partial.write_bytes(data)
    try:
        if overwrite:
            os.replace(partial, path)
        else:
            try:
                os.link(partial, path)
            except FileExistsError:
                raise FileError(f"{path} already exists. Pass overwrite=True "
                                f"(--overwrite) to replace it.") from None
    finally:
        partial.unlink(missing_ok=True)


def _signed16(n):
    return n - 65536 if n > 32767 else n


# Block entities ----------------------------------------------------------------------------

def _kind(block_id):
    if not block_id.startswith("minecraft:"):
        return None
    if block_id.endswith("_banner"):
        return "banner"
    if block_id in _HEAD_IDS:
        return "head"
    if block_id == "minecraft:chiseled_bookshelf":
        return "bookshelf"
    if block_id.endswith("_shelf"):
        return "shelf"
    if block_id.endswith("_sign"):
        return "sign"
    return None


_ENTITY_IDS = {
    "minecraft:spawner": "minecraft:mob_spawner", "minecraft:soul_campfire": "minecraft:campfire",
    "minecraft:bee_nest": "minecraft:beehive", "minecraft:suspicious_sand": "minecraft:brushable_block",
    "minecraft:suspicious_gravel": "minecraft:brushable_block",
    "minecraft:repeating_command_block": "minecraft:command_block",
    "minecraft:chain_command_block": "minecraft:command_block",
    "minecraft:moving_piston": "minecraft:piston",
}


def entity_id(block_id):
    """The block-entity type of a block, for a file's BlockEntities `Id`."""
    if block_id in _ENTITY_IDS:
        return _ENTITY_IDS[block_id]
    kind = _kind(block_id)
    if kind == "head":
        return "minecraft:skull"
    if kind == "banner":
        return "minecraft:banner"
    if kind in ("shelf", "bookshelf"):
        return "minecraft:shelf" if kind == "shelf" else "minecraft:chiseled_bookshelf"
    name = block_id.removeprefix("minecraft:")
    for suffix, entity in (("hanging_sign", "hanging_sign"), ("_sign", "sign"),
                           ("shulker_box", "shulker_box"), ("_bed", "bed")):
        if name.endswith(suffix):
            return "minecraft:" + entity
    if name.endswith("copper_chest") or name.endswith("copper_golem_statue"):
        return "minecraft:" + ("copper_chest" if name.endswith("chest") else "copper_golem_statue")
    return block_id


def nbt_from_data(block_id, data, base):
    """(entity id, NBT) for a block's data: `base` (the parsed client tag, or empty) with the
    written fields of the five writable kinds laid over it. A sign's lines are string tags,
    plain text components without style, click or hover events."""
    nbt = dict(base)
    kind = _kind(block_id)
    if kind == "banner" and "patterns" in data:
        nbt["patterns"] = _nbt.List({"pattern": pattern, "color": color}
                                    for pattern, color in data["patterns"])
    elif kind == "head" and ("texture" in data or "player" in data):
        nbt.pop("profile", None)
        profile = {}
        if data.get("player"):
            profile["name"] = data["player"]
        if data.get("texture"):
            profile["properties"] = _nbt.List([{"name": "textures", "value": data["texture"]}])
        if profile:
            nbt["profile"] = profile
    elif kind in ("shelf", "bookshelf") and "items" in data:
        items = []
        for slot, item in enumerate(data["items"]):
            if item is None:
                continue
            entry = {"Slot": _nbt.Byte(slot), "id": item["id"], "count": _nbt.Int(item.get("count", 1))}
            if item.get("components"):
                entry["components"] = _json_to_nbt(item["components"])
            items.append(entry)
        nbt["Items"] = _nbt.List(items)
        if kind == "shelf":
            nbt["align_items_to_bottom"] = _nbt.Byte(bool(data.get("align_items_to_bottom")))
        else:
            nbt["last_interacted_slot"] = _nbt.Int(data.get("last_interacted_slot", -1))
    elif kind == "sign" and "front" in data:
        for side, key in (("front", "front_text"), ("back", "back_text")):
            value = data[side]
            nbt[key] = {"messages": _nbt.List(str(line) for line in value["lines"]),
                        "color": value["color"],
                        "has_glowing_text": _nbt.Byte(bool(value["glowing"]))}
        nbt["is_waxed"] = _nbt.Byte(bool(data.get("waxed")))
    return entity_id(block_id), nbt


def nbt_from_section(block_id, data):
    """(entity id, NBT) for section block-entity data: its `clientSnbt` parsed where possible,
    with the written fields laid over it."""
    base = {}
    if isinstance(data.get("clientSnbt"), str):
        try:
            parsed = _nbt.parse_snbt(data["clientSnbt"])
            base = parsed if isinstance(parsed, dict) else {}
        except _nbt.NBTError:
            base = {}
    return nbt_from_data(block_id, data, base)


def written_from_nbt(state, nbt, data_version=None):
    """The written fields of a writable block from its block-entity NBT, or None for other
    blocks (they place as plain blocks). Sign text is flattened to plain text; data_version
    (the file's) below 1.21.5's means its text components are JSON strings."""
    kind = _kind(state.split("[", 1)[0] if ":" in state else "minecraft:" + state.split("[", 1)[0])
    if kind == "banner":
        patterns = []
        for layer in nbt.get("patterns", nbt.get("Patterns")) or []:
            if isinstance(layer, dict) and isinstance(layer.get("pattern"), str) \
                    and isinstance(layer.get("color"), str):
                pattern = layer["pattern"]
                patterns.append([pattern if ":" in pattern else "minecraft:" + pattern, layer["color"]])
        return {"patterns": patterns}
    if kind == "head":
        texture = player = None
        profile = nbt.get("profile")
        if isinstance(profile, str):
            player = profile
        elif isinstance(profile, dict):
            player = profile.get("name") if isinstance(profile.get("name"), str) else None
            for prop in profile.get("properties") or []:
                if isinstance(prop, dict) and prop.get("name") == "textures":
                    texture = prop.get("value")
        return {"texture": texture, "player": player}
    if kind in ("shelf", "bookshelf"):
        size = 3 if kind == "shelf" else 6
        items = [None] * size
        for item in nbt.get("Items") or []:
            if not isinstance(item, dict) or not isinstance(item.get("id"), str):
                continue
            slot = int(item.get("Slot", -1))
            if not 0 <= slot < size:
                continue
            entry = {"id": item["id"], "count": int(item.get("count", 1))}
            components = {}
            for key, value in (item.get("components") or {}).items():
                name = key.removeprefix("minecraft:")
                if name not in _VISUAL_COMPONENTS:
                    continue
                if name == "enchantment_glint_override":
                    value = bool(value)
                elif name == "profile" and isinstance(value, dict):
                    value = {k: v for k, v in value.items() if k != "id"}
                components["minecraft:" + name] = _nbt_to_json(value)
            if components:
                entry["components"] = components
            items[slot] = entry
        if kind == "shelf":
            return {"items": items, "align_items_to_bottom": bool(nbt.get("align_items_to_bottom", 0))}
        return {"items": items, "last_interacted_slot": int(nbt.get("last_interacted_slot", -1))}
    if kind == "sign":
        json_text = data_version is not None and data_version < _NBT_TEXT_DATA_VERSION
        if "front_text" not in nbt and any(f"Text{n}" in nbt for n in range(1, 5)):
            # Before 1.20 a sign had one side, Text1 to Text4, as JSON strings.
            front = {"messages": [nbt.get(f"Text{n}", "") for n in range(1, 5)],
                     "color": nbt.get("Color", "black"), "has_glowing_text": nbt.get("GlowingText", 0)}
            return {"front": _sign_side(front, True), "back": _sign_side(None, False),
                    "waxed": False}
        return {"front": _sign_side(nbt.get("front_text"), json_text),
                "back": _sign_side(nbt.get("back_text"), json_text),
                "waxed": bool(nbt.get("is_waxed", 0))}
    return None


def _sign_side(side, json_text):
    """One side of sign NBT in the commit's shape, its lines as plain text."""
    side = side if isinstance(side, dict) else {}
    messages = side.get("messages")
    lines = []
    for message in messages if isinstance(messages, list) else []:
        if json_text and isinstance(message, str):
            try:
                message = json.loads(message)
            except ValueError:
                pass
        parts = []
        _plain_text(message, parts, 0)
        lines.append(_writable("".join(parts)))
    lines = (lines + [""] * 4)[:4]
    color = side.get("color")
    return {"lines": lines, "color": color if color in _core.DYE_COLORS else "black",
            "glowing": bool(side.get("has_glowing_text", 0))}


def _plain_text(component, out, depth):
    """Append a text component's plain text: its text and that of its extra parts, without
    styles or events. A translation reads as its fallback, else its key; a key bind as its key."""
    if depth > 32:
        return
    if isinstance(component, str):
        out.append(component)
    elif isinstance(component, list):
        for part in component:
            _plain_text(part, out, depth + 1)
    elif isinstance(component, dict):
        if set(component) == {""}:
            # A list of mixed tags wraps each tag that is not a compound under the empty key.
            _plain_text(component[""], out, depth + 1)
            return
        if isinstance(component.get("text"), str):
            out.append(component["text"])
        elif isinstance(component.get("translate"), str):
            fallback = component.get("fallback")
            out.append(fallback if isinstance(fallback, str) else component["translate"])
        elif isinstance(component.get("keybind"), str):
            out.append(component["keybind"])
        for part in component.get("extra") or []:
            _plain_text(part, out, depth + 1)


def _writable(text):
    """Text a sign line can be written with: formatting codes (\u00a7 and the character after
    it) and control characters removed, cut to 256 characters."""
    out = []
    skip = False
    for char in text:
        if skip:
            skip = False
        elif char == "\u00a7":
            skip = True
        elif unicodedata.category(char) != "Cc":
            out.append(char)
    return "".join(out)[:256]


def _json_to_nbt(value):
    if isinstance(value, bool):
        return _nbt.Byte(value)
    if isinstance(value, int):
        return _nbt.Int(value)
    if isinstance(value, float):
        return _nbt.Double(value)
    if isinstance(value, dict):
        return {key: _json_to_nbt(child) for key, child in value.items() if child is not None}
    if isinstance(value, list):
        return _nbt.List(_json_to_nbt(child) for child in value if child is not None)
    return value


def _nbt_to_json(value):
    if isinstance(value, bool):
        return value
    if isinstance(value, (bytes, bytearray)):
        return list(value)
    if isinstance(value, int):
        return int(value)
    if isinstance(value, float):
        return float(value)
    if isinstance(value, dict):
        return {key: _nbt_to_json(child) for key, child in value.items()}
    if isinstance(value, list):
        return [_nbt_to_json(child) for child in value]
    return value
