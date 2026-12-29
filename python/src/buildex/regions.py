"""The world's named regions, in the script's frame. `save_region` and `save_layout` make them.

`buildex run` fetches the region list once when the run starts. The regions are those the run's
branch shows: on a worktree, what scripts saved there stands in place of the same names. Each call
converts the stored world boxes to the frame active at the time of the call (run origin plus active
offsets)."""
from collections import namedtuple

from . import _core
from ._region import Box
from .errors import RegionError

NamedRegion = namedtuple("NamedRegion", "name description box tags color")
NamedRegion.__doc__ = ("A named region: its name, its description, its Box, its tags (manual ones "
                       "first, then automatic ones such as from_player) and its color.")


def get(name):
    """The Box of the region that has this name on the run's branch; RegionError when there is
    none. `gate+other` is the `gate` that a script saved on the worktree `other`."""
    return _local(_find(_items(), name, _core._branch)["box"])


def list(tag=None):
    """Every region the run's branch shows as NamedRegion(name, description, box, tags, color),
    sorted by name; with tag, only those that have it, automatic tags included."""
    return [NamedRegion(item["name"], item.get("description") or "", _local(item["box"]),
                        tuple(item.get("tags") or ()), item.get("color"))
            for item in _shown_on(_items(), _core._branch)
            if tag is None or tag in (item.get("tags") or ())]


def _items():
    _core.require_connection()
    return _core.named_regions or []


def _local(box):
    low = _core.to_local(box[:3])
    high = _core.to_local(box[3:])
    return Box(*low, *high)


def _shown_on(items, branch):
    """The region_list items as `branch` shows them. What a script saved on the worktree `other` is
    listed as `gate+other`: on `other` that is `gate`, in place of any other `gate`, and no other
    branch shows it."""
    shown = {}
    for item in sorted(items, key=lambda item: "+" in item["name"]):
        name, _, worktree = item["name"].partition("+")
        if not worktree or worktree == branch:
            shown[name] = {**item, "name": name}
    return [shown[name] for name in sorted(shown)]


def _find(items, name, branch="main"):
    """The item that `name` means on `branch` among region_list items, or the one listed under just
    that name; RegionError naming the known ones."""
    for item in [*_shown_on(items, branch), *items]:
        if item["name"] == name:
            return item
    known = sorted(item["name"] for item in items)
    raise RegionError(f"No region named {name!r}. "
                      + (f"Known regions: {', '.join(known)}." if known
                         else "The world has no regions."))


__all__ = ["get", "list", "NamedRegion"]
