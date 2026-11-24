"""The world's named regions, in the script's frame.

`buildex run` fetches the region list once when the run starts. Each call converts the stored
world boxes to the frame active at the time of the call (run origin plus active offsets)."""
from collections import namedtuple

from . import _core
from ._region import Region
from .errors import RegionError

NamedRegion = namedtuple("NamedRegion", "name description region")
NamedRegion.__doc__ = "A named region: its name, its description, and its box as a Region."


def get(name):
    """The Region of the region named `name`; RegionError when there is none."""
    return _local(_find(_items(), name)["box"])


def list():
    """Every named region as NamedRegion(name, description, region), sorted by name."""
    return [NamedRegion(item["name"], item.get("description") or "", _local(item["box"]))
            for item in sorted(_items(), key=lambda item: item["name"])]


def _items():
    _core.require_connection()
    return _core.named_regions or []


def _local(box):
    low = _core.to_local(box[:3])
    high = _core.to_local(box[3:])
    return Region(*low, *high)


def _find(items, name):
    """The item named `name` among region_list items; RegionError naming the known ones."""
    for item in items:
        if item["name"] == name:
            return item
    known = sorted(item["name"] for item in items)
    raise RegionError(f"No region named {name!r}. "
                      + (f"Known regions: {', '.join(known)}." if known
                         else "The world has no regions."))


__all__ = ["get", "list", "NamedRegion"]
