"""`save_region` and `save_layout`: boxes of a script kept as named regions that players see.

Each call checks its arguments and the name, then keeps the region in the run state; the runner
sends them all in one request after the commit, in place of the ones the script's last run on
the branch saved. Everything the plugin would refuse for its own sake is refused here at the
call, before anything is committed."""
import re
import unicodedata

from . import _core
from ._region import Box, Volume
from .errors import RegionError
from .layout import Part, Solved

_NAME = re.compile(r"[a-z0-9][a-z0-9_.-]{0,63}")
_TAG = re.compile(r"[a-z0-9][a-z0-9_-]{0,31}")
NAME_LENGTH = 64
MAX_TAGS = 16
DESCRIPTION_LENGTH = 256


def save_region(box, name, *, tags=(), color=None, description=None):
    """Keep a Box as a region of the world, which players see as glowing edges with its name.

    Nothing is sent before the script ends: the regions of a run that succeeds replace the ones
    the same script saved on the branch before. `buildex run --preview` saves them without
    committing blocks, and `--no-regions` commits without saving them.

    name is 1 to 64 of a-z 0-9 _ - . : and starts with a letter or digit. On the worktree
    `other` the region is stored as `name+other`, beside the one of `main`. tags are the region's
    manual tags, color one of the 16 dye names (default: picked by the first tag). RegionError
    when the name was already saved in this run or belongs to a player, the CLI or another
    script."""
    _core.require_connection()
    if not isinstance(box, Box):
        if isinstance(box, Volume):
            raise TypeError("save_region takes a Box, and this Volume is not one box: pass "
                            "volume.bounds or one of volume.boxes" if box else
                            "save_region takes a Box, and this Volume is empty (its .bounds is "
                            "None)")
        raise TypeError(f"save_region takes a Box, got {type(box).__name__}")
    if not isinstance(name, str):
        raise TypeError(f"a region name must be a string, got {type(name).__name__}")
    _check_name(name)
    if name in _core.saved_regions:
        raise RegionError(f"This run already saved a region named {name!r}. Give each region "
                          f"its own name.")
    _core.saved_regions[name] = _record(box, name, _options(tags, color, description))


def save_layout(plan, *, depth=None, tags=(), color=None):
    """Keep every named part of a solved plan as a region, named by its path with dots
    (house, house.upper, house.upper.stair). tags and color go to all of them.

    depth limits the levels below plan: 1 is plan and its children, 0 only plan itself. Parts
    without a name are left out, as are parts that solved to no positions. A part's name is
    lowercased and every character a region name cannot hold, the dot included, becomes _;
    RegionError when two parts would then have the same region name."""
    _core.require_connection()
    if not isinstance(plan, Solved):
        hint = ": pass part.solve()" if isinstance(plan, Part) else ""
        raise TypeError(f"save_layout takes a solved plan, got {type(plan).__name__}{hint}")
    if depth is not None and _core.check_int(depth, "depth") < 0:
        raise ValueError(f"depth must be at least 0, got {depth}")
    options = _options(tags, color, None)
    records, paths = {}, {}
    for name, node in _named(plan, depth):
        if name in paths:
            raise RegionError(f"The parts {paths[name]!r} and {node.path!r} would both be the "
                              f"region {name!r}. Rename one of them.")
        if len(name) > NAME_LENGTH:
            raise RegionError(f"The part {node.path!r} would be the region {name!r}, which is "
                              f"{len(name)} characters; a region name has at most {NAME_LENGTH}. "
                              f"Shorten the part names, or leave deep parts out with depth=.")
        _check_name(name)
        if name in _core.saved_regions:
            raise RegionError(f"This run already saved a region named {name!r}, as the part "
                              f"{node.path!r} would be. Rename the part (part.name = ...) before "
                              f"solve().")
        paths[name] = node.path
        records[name] = _record(node.box, name, options)
    if not records:
        raise RegionError(f"The plan {plan.path!r} has no named part to save. Give its parts "
                          f"names.")
    _core.saved_regions.update(records)


def _named(plan, depth):
    """(region name, node) for the plan and its descendants down to depth that have a name and
    a box. Unnamed parts add nothing to the names of the parts inside them."""
    above = [_segment(part, plan.path) for part in plan.path.split("/")[:-1]
             if part not in ("(part)", "(space)")]

    def walk(node, segments, level):
        if node.name is not None:
            segments = [*segments, _segment(node.name, node.path)]
            if node.box is not None:
                yield ".".join(segments), node
        if depth is None or level < depth:
            for child in node.children:
                yield from walk(child, segments, level + 1)
    return walk(plan, above, 0)


def _segment(name, path):
    """A part's name as one piece of a region name."""
    segment = re.sub(r"[^a-z0-9_-]", "_", name.lower())
    if not re.search(r"[a-z0-9]", segment):
        raise RegionError(f"The part {path!r} cannot name a region: {name!r} has no letter a-z "
                          f"and no digit. Rename it.")
    return segment


def _check_name(name):
    """Raise unless this run may save a region under the name."""
    if not _NAME.fullmatch(name):
        raise RegionError(f"Invalid region name {name!r}: use 1 to {NAME_LENGTH} of a-z, 0-9, _, "
                          f"- and ., starting with a letter or digit.")
    if name == "last_change" or name.startswith("last_change."):
        raise RegionError(f"The region name {name!r} is reserved for the last change of a "
                          f"branch. Use another name.")
    if _core.regions_off:
        return      # nothing will be saved, so no name is taken from anyone
    # On a worktree the region gets a full name of its own, and still may not hide one of `main`
    # that is somebody else's.
    names = (name, f"{name}+{_core._branch}")
    for item in _core.named_regions or ():
        if item["name"] in names and item.get("script") != _core.script_name:
            raise RegionError(f"The region {name!r} belongs to {_owner(item)}, so this script "
                              f"cannot save it. Use another name.")


def _owner(item):
    tags = item.get("tags") or ()
    if item.get("script"):
        return f"the script {item['script']}"
    if "from_player" in tags:
        return "a player"
    if "from_agent" in tags:
        return "the CLI (buildex region put)"
    return "nobody known (it was stored before regions recorded who made them)"


def _options(tags, color, description):
    """The optional fields of a record, checked; the ones not given are left out."""
    fields = {}
    tags = [tags] if isinstance(tags, str) else [] if tags is None else [*tags]
    for i, tag in enumerate(tags):
        if not isinstance(tag, str):
            raise TypeError(f"a tag must be a string, got {type(tag).__name__}")
        if not _TAG.fullmatch(tag):
            raise RegionError(f"Invalid tag {tag!r}: use 1 to 32 of a-z, 0-9, _ and -, starting "
                              f"with a letter or digit.")
        if tag.startswith(("from_", "script_")):
            raise RegionError(f"The tag {tag!r} is not allowed: tags starting with from_ and "
                              f"script_ are set by Buildex. Use another tag.")
        if tag in tags[:i]:
            raise RegionError(f"The tag {tag!r} is given twice.")
    if len(tags) > MAX_TAGS:
        raise RegionError(f"{len(tags)} tags given; a region has at most {MAX_TAGS}.")
    if tags:
        fields["tags"] = tags
    if color is not None:
        if color not in _core.DYE_COLORS:
            raise RegionError(f"Unknown color {color!r}. Colors: {', '.join(_core.DYE_COLORS)}.")
        fields["color"] = color
    if description is not None:
        if not isinstance(description, str):
            raise TypeError(f"a description must be a string, got {type(description).__name__}")
        if len(description) > DESCRIPTION_LENGTH:
            raise RegionError(f"The description is {len(description)} characters; a region takes "
                              f"at most {DESCRIPTION_LENGTH}.")
        if any(unicodedata.category(c) == "Cc" for c in description):
            raise RegionError("The description has a control character (such as a line break). "
                              "Write it as one line.")
        fields["description"] = description
    return fields


def _record(box, name, options):
    """The region as region_save_script takes it, with the box in world coordinates."""
    (low, high), = box._world()
    return {"name": name, "box": [*low, *high], **options}
