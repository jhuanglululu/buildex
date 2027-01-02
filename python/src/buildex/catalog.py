"""Block metadata and building material variants."""
import copy
import math

from . import _core, _variants
from .blocks import Block, _namespaced, _value_text
from .errors import BlockError, BuildexError


def get(name):
    """Return independent metadata for a block id, or raise BlockError."""
    id = _namespaced(name)
    entry = _core.catalog["blocks"].get(id)
    if entry is None:
        raise BlockError(f"Unknown block id: {id}")
    return copy.deepcopy(entry)


def _families():
    registry = _core.catalog
    if not registry["present"]:
        return _variants.offline()
    if "variants" not in registry:
        names = {id.removeprefix("minecraft:") for id in registry["blocks"]
                 if id.startswith("minecraft:")}
        registry["variants"] = _variants.index(names)
    return registry["variants"]


def _member(value):
    """Return the parsed block, its shape and its family, or an empty family."""
    if isinstance(value, Block):
        name = value.name
    elif isinstance(value, str):
        name = value.partition("[")[0].strip().removeprefix("minecraft:")
    else:
        raise TypeError("Expected a block name, block state or Block")
    entry = _families().get(name)
    if entry is None:
        return None, None, {}
    shape, family = entry
    return Block.parse(value), shape, family


def variants(material):
    """Return {shape: default Block} for a family. 'block' is the full block, including planks."""
    _, _, family = _member(material)
    return {shape: Block(name) for shape, name in sorted(family.items())}


def variant(material, shape):
    """Return the material's default Block of this shape, or None if unavailable."""
    _, _, family = _member(material)
    name = family.get(shape)
    return Block(name) if name else None


def variant_like(material, template):
    """Take the first block's material and the second's shape and compatible properties."""
    _, _, family = _member(material)
    block, shape, _ = _member(template)
    name = family.get(shape)
    if name is None:
        return None
    props = block.props
    if _core.catalog["present"]:
        allowed = _core.catalog["blocks"]["minecraft:" + name]["properties"]
        props = {k: v for k, v in props.items() if v in allowed.get(k, ())}
    elif shape == "carpet" and name != "pale_moss_carpet":
        # Only pale moss carpets have directional connections.
        props = {}
    return Block(name, **props)


def query(name=None, *, tags=(), properties=None, color=None, face="all", limit=20):
    """Retrieve ranked candidates by name substring, all tags, allowed properties and face RGB.

    color is RGB 0..255 or #RRGGBB. score is the distance in the Oklab color space, which
    follows how different two colors look: 0 is the same color, 1 is black against white.
    Lower is closer; ties sort by id.
    Faces describe default-state vanilla textures before biome tint or lighting.
    variation is normalized RMS texture channel deviation, not a construction recommendation.
    """
    if name is not None and not isinstance(name, str):
        raise TypeError("name must be a string")
    if face not in {"all", "up", "down", "north", "south", "east", "west"}:
        raise ValueError("face must be all, up, down, north, south, east or west")
    if type(limit) is not int or not 1 <= limit <= 4096:
        raise ValueError("limit must be 1..4096")
    tags = [tags] if isinstance(tags, str) else tags
    required = {_namespaced(tag.removeprefix("#"), "tag") for tag in tags}
    properties = {} if properties is None else properties
    if not isinstance(properties, dict):
        raise TypeError("properties must be a dict")
    if color is not None and not any("faces" in entry for entry in _core.catalog["blocks"].values()):
        version = _core.minecraft_version or "the server's version"
        raise BuildexError(f"Color search is not available: there are no face colors for "
                           f"Minecraft {version} (color={color!r}). Run `buildex assets extract` "
                           f"with the renderer built (`swift build -c release` in renderer/), "
                           f"then run the script again; or search by name, tags or properties.")
    if isinstance(color, str):
        if len(color) != 7 or not color.startswith("#"):
            raise ValueError("color must be #RRGGBB or an RGB triple")
        try:
            color = tuple(int(color[i:i + 2], 16) for i in (1, 3, 5))
        except ValueError:
            raise ValueError("color must be #RRGGBB or an RGB triple") from None
    if color is not None:
        if not isinstance(color, (list, tuple)) or len(color) != 3 or any(
            type(v) not in (int, float) or not math.isfinite(v) or not 0 <= v <= 255 for v in color
        ):
            raise ValueError("color channels must be finite numbers in 0..255")
    wanted = _oklab(color) if color is not None else None
    results = []
    for entry in _core.catalog["blocks"].values():
        if name is not None and name.lower() not in entry["id"].lower():
            continue
        if not required.issubset(entry.get("tags", [])):
            continue
        if any(_value_text(value) not in entry.get("properties", {}).get(key, []) for key, value in properties.items()):
            continue
        score = 0.0
        if color is not None:
            rgb = entry.get("faces", {}).get(face, {}).get("color")
            if rgb is None:
                continue
            score = math.dist(wanted, _oklab(rgb))
        result = copy.deepcopy(entry)
        result["score"] = score
        results.append(result)
    return sorted(results, key=lambda entry: (entry["score"], entry["id"]))[:limit]


def _oklab(rgb):
    """sRGB 0..255 to Oklab (L, a, b), by Björn Ottosson's published matrices."""
    r, g, b = (_linear(channel / 255) for channel in rgb)
    l = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b) ** (1 / 3)
    m = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b) ** (1 / 3)
    s = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b) ** (1 / 3)
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)


def _linear(channel):
    return channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4
