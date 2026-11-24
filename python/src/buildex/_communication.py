"""`buildex players`, `region`, `annotate` and `tell`: who is in the world, named regions,
markers drawn in the world, and chat lines to players. Also resolves `--region NAME` to a box."""
import json
from datetime import datetime

from ._core import DYE_COLORS
from ._history import _session
from ._worktree import _box, _columns, _count
from .errors import BuildexError
from .regions import _find

TELL_LENGTH = 45


def normalized(box):
    """A box with its min corner first, as the protocol takes it."""
    return [min(box[i], box[i + 3]) for i in range(3)] + [max(box[i], box[i + 3]) for i in range(3)]


def resolve_box(client, box, region):
    """The box given with --box, or the box of the region named with --region, looked up on
    this connection. None when neither was given."""
    if region is None:
        return None if box is None else normalized(box)
    return normalized(_find(client.region_list(), region)["box"])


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

def region_put(name, box, description):
    region = _session(lambda client: client.region_put(name, normalized(box), description))
    print(f"{region['name']}  {_box(region['box'])}")
    return 0


def region_list():
    items = _session(lambda client: client.region_list())
    if not items:
        print("no regions")
        return 0
    rows = [[item["name"], _box(item["box"]), item.get("description") or ""]
            for item in sorted(items, key=lambda item: item["name"])]
    for line in _columns(rows):
        print(line)
    return 0


def region_remove(name):
    _session(lambda client: client.region_remove(name))
    print(f"{name} removed")
    return 0


# Annotations -------------------------------------------------------------------------------

def annotation_put(id, box, region, line, at, text, color, ttl):
    """Exactly one of box, region, line and at is given; the CLI checks that."""
    if at is not None and text is None:
        raise BuildexError("An annotation placed with --at is a label and needs --text.")
    if color is not None and color not in DYE_COLORS:
        raise BuildexError(f"Unknown color {color!r}. Colors: {', '.join(DYE_COLORS)}.")

    def put(client):
        if line is not None:
            kind, shape = "line", {"from": list(line[:3]), "to": list(line[3:])}
        elif at is not None:
            kind, shape = "label", {"at": list(at)}
        else:
            kind, shape = "box", {"box": resolve_box(client, box, region)}
        return client.annotation_put(id, kind, shape, text, color, ttl)

    annotation = _session(put)
    print("  ".join(cell for cell in _annotation_row(annotation) if cell))
    return 0


def annotation_list():
    items = _session(lambda client: client.annotation_list())
    if not items:
        print("no annotations")
        return 0
    rows = [_annotation_row(item) for item in sorted(items, key=lambda item: item["id"])]
    # A text column that no annotation fills is left out rather than padded.
    if not any(row[3] for row in rows):
        rows = [row[:3] + row[4:] for row in rows]
    for line in _columns(rows):
        print(line)
    return 0


def annotation_remove(id):
    _session(lambda client: client.annotation_remove(id))
    print(f"{id} removed")
    return 0


def _annotation_row(annotation):
    kind = annotation.get("kind")
    if kind == "line":
        shape = f"line {_point(annotation['from'])} .. {_point(annotation['to'])}"
    elif kind == "label":
        shape = f"at {_point(annotation['at'])}"
    else:
        shape = _box(annotation["box"])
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
        line += "  (teleport target blocked; sent without the button)"
    print(line)
    return 0


def _point(position):
    """A position as text; the plugin sends line and label points as decimals, shown without a
    trailing .0 when whole."""
    return " ".join(str(int(value)) if isinstance(value, float) and value.is_integer() else str(value)
                    for value in position)
