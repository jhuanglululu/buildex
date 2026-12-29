"""`buildex players`, `region`, `annotate` and `tell`: who is in the world, named regions,
markers drawn in the world, and chat lines to players. Also resolves `--region NAME` to a box."""
import json
from datetime import datetime

from ._core import DYE_COLORS
from ._history import _session
from ._worktree import (_box, _columns, _count, _is_pattern, _nothing_named, _refuse,
                        _select)
from .errors import BuildexError, PluginError
from .regions import _find

TELL_LENGTH = 45


def normalized(box):
    """A box with its min corner first, as the protocol takes it."""
    return [min(box[i], box[i + 3]) for i in range(3)] + [max(box[i], box[i + 3]) for i in range(3)]


def resolve_box(client, box, region, branch):
    """The box given with --box, or the box of the region that --region names on the branch,
    looked up on this connection. None when neither was given."""
    if region is None:
        return None if box is None else normalized(box)
    return normalized(_find(client.region_list(), region, branch)["box"])


# Players -----------------------------------------------------------------------------------

def players():
    items = _session(lambda client: client.players())
    if not items:
        print("no players")
        return 0
    for line in _columns([_player_row(player) for player in items]):
        print(line)
    return 0


def _player_row(player):
    target = player.get("target")
    looking = ""
    if target:
        looking = (f"looking at {' '.join(map(str, target['at']))} "
                   f"{_block_name(target['state'])} {target['face']}")
    return [player["name"], "eye " + " ".join(_decimal(n) for n in player["eye"]),
            "yaw " + _decimal(player["yaw"]), "pitch " + _decimal(player["pitch"]), looking]


def _decimal(n):
    # Adding 0.0 turns a rounded -0.0 into 0.0.
    return f"{round(float(n), 1) + 0.0:.1f}"


def _block_name(state):
    """A block state as its id without the minecraft: namespace and without properties."""
    return state.split("[", 1)[0].removeprefix("minecraft:")


# Regions -----------------------------------------------------------------------------------

def region_put(name, box, tags, color, description, ttl):
    _check_color(color)
    _print_rows([_region_row(_session(lambda client: client.region_put(
        name, normalized(box), tags, color, description, ttl)))])
    return 0


def region_tag(names, add, remove):
    def run(client):
        rows = []
        try:
            for name in dict.fromkeys(_region_names(client, names, own=True)):
                rows.append(_region_row(client.region_tag(name, add, remove)))
        finally:
            # When one is refused, those before it are tagged.
            if rows:
                _print_rows(rows)
    _session(run)
    return 0


def region_list(tags, as_json=False):
    items = _session(lambda client: client.region_list(tags))
    if as_json:
        print(json.dumps(items, indent=2, ensure_ascii=False))
        return 0
    if not items:
        print(f"no regions with the tag {' or '.join(tags)}" if tags else "no regions")
        return 0
    _print_rows([_region_row(item) for item in items])
    return 0


def region_remove(names, tags, every):
    removed = _session(lambda client: client.region_remove(
        _region_names(client, names, own=True), tags, every))
    for name in removed:
        print(f"{name} removed")
    if not removed:
        print("no regions removed")
    return 0


def region_show(names, tags, every):
    players = _session(lambda client: client.region_show(
        _region_names(client, names), tags, every))
    print(f"shown to {', '.join(players)}" if players else "no players online; nothing shown")
    return 0


def region_hide(names, tags, every):
    players = _session(lambda client: client.region_hide(
        _region_names(client, names), tags, every))
    print(f"hidden from {', '.join(players)}" if players else "no players online; nothing hidden")
    return 0


def _region_names(client, names, own=False):
    """The names, with the regions there are now in place of the glob patterns. With `own`, a
    pattern passes over the last changes, which can only be shown and hidden. Without a pattern the
    plugin checks the names."""
    if not any(map(_is_pattern, names)):
        return names
    items = client.region_list()
    if own:
        items = [item for item in items if item["name"] in names
                 or not f"{item['name']}.".startswith("last_change.")]
    targets, missing = _select(items, names, lambda item: item["name"])
    if missing:
        known = ", ".join(item["name"] for item in items) or "none"
        raise PluginError("region_not_found", f"{_nothing_named(missing, 'region')}; regions: "
                                              f"{known}. Nothing was changed.")
    return [item["name"] for item in targets]


def _region_row(region):
    tags = region.get("tags")
    return [region["name"], _box(region["box"]), region.get("color") or "",
            f"tags {','.join(tags)}" if tags else "",
            f"expires {_clock(region['expires'])}" if region.get("expires") else "",
            region.get("description") or ""]


def _print_rows(rows):
    """Rows as aligned columns; a column that no row fills is left out rather than padded."""
    filled = [column for column in range(len(rows[0])) if any(row[column] for row in rows)]
    for line in _columns([[row[column] for column in filled] for row in rows]):
        print(line)


def _check_color(color):
    if color is not None and color not in DYE_COLORS:
        raise BuildexError(f"Unknown color {color!r}. Colors: {', '.join(DYE_COLORS)}.")


# Annotations -------------------------------------------------------------------------------

def annotation_put(id, line, at, text, color, ttl):
    """Exactly one of line and at is given; the CLI checks that."""
    if at is not None and text is None:
        raise BuildexError("An annotation placed with --at is a label and needs --text.")
    _check_color(color)
    if line is not None:
        kind, shape = "line", {"from": list(line[:3]), "to": list(line[3:])}
    else:
        kind, shape = "label", {"at": list(at)}
    _print_rows([_annotation_row(_session(
        lambda client: client.annotation_put(id, kind, shape, text, color, ttl)))])
    return 0


def annotation_list():
    items = _session(lambda client: client.annotation_list())
    if not items:
        print("no annotations")
        return 0
    _print_rows([_annotation_row(item) for item in sorted(items, key=lambda item: item["id"])])
    return 0


def annotation_remove(ids, every):
    """Remove the annotations with these ids, which may be glob patterns, or every one. An unknown
    id or a pattern that matches nothing removes nothing."""
    def run(client):
        targets = sorted(client.annotation_list(), key=lambda item: item["id"])
        if every and not targets:
            print("no annotations")
            return 0
        if not every:
            known = ", ".join(item["id"] for item in targets) or "none"
            targets, missing = _select(targets, ids, lambda item: item["id"])
            if missing:
                return _refuse("annotation_not_found",
                               f"{_nothing_named(missing, 'annotation')}; annotations: {known}.")
        for item in targets:
            try:
                client.annotation_remove(item["id"])
            except PluginError as error:
                # It expired since it was listed.
                if error.code != "annotation_not_found":
                    raise
            print(f"{item['id']} removed")
        return 0
    return _session(run)


def _annotation_row(annotation):
    if annotation.get("kind") == "line":
        shape = f"line {_point(annotation['from'])} .. {_point(annotation['to'])}"
    else:
        shape = f"at {_point(annotation['at'])}"
    text = annotation.get("text")
    return [annotation["id"], shape, annotation.get("color") or "",
            json.dumps(text, ensure_ascii=False) if text else "",
            f"expires {_clock(annotation.get('expires'))}"]


def _clock(text):
    """An ISO 8601 time from the plugin as local `HH:MM`; unparsable text as is."""
    try:
        return datetime.fromisoformat(text).astimezone().strftime("%H:%M")
    except (TypeError, ValueError):
        return str(text)


# Tell --------------------------------------------------------------------------------------

def tell(text, player, tp, yaw, pitch):
    if len(text) > TELL_LENGTH:
        raise BuildexError(f"The text is {len(text)} characters; tell sends at most {TELL_LENGTH}.")
    teleport = None
    if tp is not None:
        teleport = {"eye": list(tp)}
        if yaw is not None:
            teleport["yaw"] = yaw
        if pitch is not None:
            teleport["pitch"] = pitch
    result = _session(lambda client: client.tell(text, player, teleport))
    delivered = result.get("delivered", [])
    line = f"told {delivered[0]}" if len(delivered) == 1 else f"told {_count(len(delivered), 'player')}"
    if result.get("blocked"):
        line += "  (teleport target blocked; sent without the button"
        if result.get("standing") is not None:
            line += (f"; the nearest place to stand there has the eyes at "
                     f"{_point([*tp[:1], round(result['standing'], 2), *tp[2:]])}")
        line += ")"
    print(line)
    return 0


def _point(position):
    """A position as text; the plugin sends line and label points as decimals, shown without a
    trailing .0 when whole."""
    return " ".join(str(int(value)) if isinstance(value, float) and value.is_integer() else str(value)
                    for value in position)
