"""Neutral block registry retrieval; results are metadata, never placements."""
import copy
import math

from . import _core
from .blocks import _namespaced, _value_text
from .errors import BlockError, BuildexError


def get(name):
    """Return independent metadata for a block id, or raise BlockError."""
    id = _namespaced(name)
    entry = _core.catalog["blocks"].get(id)
    if entry is None:
        raise BlockError(f"Unknown block id: {id}")
    return copy.deepcopy(entry)


def query(name=None, *, tags=(), properties=None, color=None, face="all", limit=20):
    """Retrieve ranked candidates by name substring, all tags, allowed properties and face RGB.

    color is RGB 0..255 or #RRGGBB. Lower score means closer RGB; ties sort by id.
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
            score = math.sqrt(sum((a - b) ** 2 for a, b in zip(color, rgb))) / (255 * math.sqrt(3))
        result = copy.deepcopy(entry)
        result["score"] = score
        results.append(result)
    return sorted(results, key=lambda entry: (entry["score"], entry["id"]))[:limit]
