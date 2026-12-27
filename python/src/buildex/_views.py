"""`buildex view`: camera positions kept under names in .buildex/views.json, for `buildex picture`
and `buildex tell --tp`."""
import json
import math
import re

from . import _capture, _config
from ._communication import _decimal
from ._history import _session
from ._picture import VIEWS
from ._worktree import _columns, _count, _nothing_named, _select
from .errors import BuildexError

_NAME = re.compile(r"[a-z0-9][a-z0-9_-]{0,63}")
FOV = 70.0


def put(name, eye, look_at, yaw, pitch, fov, player):
    """Keep a view under a name, replacing the one there. From a player, it is where they stand
    and look now."""
    if not _NAME.fullmatch(name) or name in VIEWS or name == "pose":
        why = "it is a built-in view" if name in VIEWS or name == "pose" else \
              "use 1 to 64 of a-z, 0-9, _ and -, starting with a letter or digit"
        raise BuildexError(f"{name!r} cannot name a view: {why}.")
    fov = FOV if fov is None else float(fov)
    if not 0 < fov < 180:
        raise BuildexError(f"--fov must be between 0 and 180, got {fov:g}")
    if player is not None:
        seen = _session(lambda client: client.players())
        found = [each for each in seen if each["name"].lower() == player.lower()]
        if not found:
            online = ", ".join(each["name"] for each in seen) or "none"
            raise BuildexError(f"No player named {player} is in the world; players: {online}.")
        eye, yaw, pitch = found[0]["eye"], found[0]["yaw"], found[0]["pitch"]
    elif look_at is not None:
        yaw, pitch = _angles(eye, look_at)
    if not -90 <= float(pitch) <= 90:
        raise BuildexError(f"--pitch must be between -90 and 90, got {float(pitch):g}")
    view = {"eye": [round(float(n), 3) for n in eye], "yaw": round(float(yaw), 2) + 0.0,
            "pitch": round(float(pitch), 2) + 0.0, "fov": fov}
    with _capture._locked():
        views = read()
        views[name] = view
        _write(views)
    print("  ".join(_row(name, view)))
    return 0


def list_():
    views = read()
    if not views:
        print("no views")
    for line in _columns([_row(name, view) for name, view in sorted(views.items())]):
        print(line)
    return 0


def remove(names, every=False):
    """Remove the named views (names may be glob patterns), or every view. An unknown name or a
    pattern that matches nothing removes nothing."""
    with _capture._locked():
        views = read()
        targets, missing = (list(views), []) if every else _select(views, names, str)
        if missing:
            raise BuildexError(f"{_nothing_named(missing, 'view')}; views: "
                               f"{', '.join(sorted(views)) or 'none'}. Nothing was removed.")
        for name in targets:
            del views[name]
        _write(views)
    print(f"removed {_count(len(targets), 'view')}" if targets else "no views")
    return 0


def get(name):
    """The view of a name: {eye, yaw, pitch, fov}."""
    return _find(read(), name)


def read():
    path = _path()
    if not path.is_file():
        return {}
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise BuildexError(f"{path} cannot be read ({error}); correct or remove it") from None


def _find(views, name):
    if name not in views:
        raise BuildexError(f"No view is named {name!r}; views: "
                           f"{', '.join(sorted(views)) or 'none'} (see `buildex view put`).")
    return views[name]


def _angles(eye, target):
    """Minecraft yaw and pitch from an eye toward a point."""
    dx, dy, dz = (float(b) - float(a) for a, b in zip(eye, target))
    if math.hypot(dx, dy, dz) < 1e-6:
        raise BuildexError("--eye and --look-at are the same point.")
    yaw = math.degrees(math.atan2(-dx, dz)) if math.hypot(dx, dz) > 1e-9 else 180.0
    return yaw, math.degrees(math.atan2(-dy, math.hypot(dx, dz)))


def _row(name, view):
    return [name, "eye " + " ".join(_decimal(n) for n in view["eye"]),
            "yaw " + _decimal(view["yaw"]), "pitch " + _decimal(view["pitch"]),
            f"fov {view['fov']:g}"]


def _path():
    return _config.store() / "views.json"


def _write(views):
    _capture._write(_path(), (json.dumps(views, indent=2, sort_keys=True) + "\n").encode())
