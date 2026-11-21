"""`buildex log`, `diff`, `undo` and `redo`: a branch's checkpoints, their changes, and undoing
and redoing them."""
from datetime import datetime

from . import _config
from ._client import Client


def _session(action):
    """Connect with the saved settings, select the world, and run action(client)."""
    config = _config.require_world(_config.read())
    with Client(config["url"], config["token"]) as client:
        client.hello(config["world"])
        return action(client)


def log(branch, page, limit):
    result = _session(lambda client: client.log(branch, page, limit))
    items, total = result.get("items", []), result.get("total", 0)
    if total == 0:
        print(f"{branch}  no checkpoints")
    else:
        for line in _checkpoint_lines(items):
            print(line)
        _page_line(page, limit, len(items), total)
    redoable = result.get("redoable", 0)
    if redoable > 0:
        print(f"{redoable} undone checkpoint{'s' if redoable != 1 else ''} can be redone")
    return 0


def diff(branch, checkpoint, page, limit):
    result = _session(lambda client: client.diff(branch, checkpoint, page, limit))
    items, total = result.get("items", []), result.get("total", 0)
    print(_checkpoint_lines([result["checkpoint"]])[0])
    positions = [" ".join(map(str, item["at"])) for item in items]
    width = max(map(len, positions), default=0)
    for position, item in zip(positions, items):
        print(f"{position.ljust(width)}  {_state(item['before'])} -> {_state(item['after'])}")
    _page_line(page, limit, len(items), total)
    return 0


def undo(branch, count, keep=False):
    return _rewind("undo", "undone", branch, count, keep)


def redo(branch, count, keep=False):
    return _rewind("redo", "redone", branch, count, keep)


def _rewind(op, done, branch, count, keep):
    """Undo or redo, then print one line per checkpoint, the totals and the changed cells:
    `overridden` ones by default, `skipped` ones with keep."""
    result = _session(lambda client: getattr(client, op)(branch, count, keep))
    ids = result.get(done, [])
    if not ids:
        print(f"{branch}  {'no checkpoints' if op == 'undo' else 'nothing to redo'}")
        return 0
    listed = result.get("skipped" if keep else "overridden") or {}
    items, total = listed.get("items", []), listed.get("total", 0)
    totals = f"restored {result.get('restored', 0)}  {'skipped' if keep else 'overridden'} {total}"
    if len(ids) == 1:
        print(f"{branch} {ids[0]} {done}  {totals}")
    else:
        for id in ids:
            print(f"{branch} {id} {done}")
        print(totals)
    positions = [" ".join(map(str, item["at"])) for item in items]
    width = max(map(len, positions), default=0)
    for position, item in zip(positions, items):
        if keep:
            print(f"{position.ljust(width)}  expected {_state(item['expected'])}  "
                  f"found {_state(item['found'])}")
        else:
            print(f"{position.ljust(width)}  was {_state(item['found'])}")
    if total > len(items):
        print(f"+{total - len(items)} more {'skipped' if keep else 'overridden'}")
    return 0


def _state(state):
    return state.removeprefix("minecraft:")


def _time(text):
    """An ISO 8601 time from the plugin as local `YYYY-MM-DD HH:MM`; unparsable text as is."""
    try:
        return datetime.fromisoformat(text).astimezone().strftime("%Y-%m-%d %H:%M")
    except (TypeError, ValueError):
        return str(text)


def _checkpoint_lines(checkpoints):
    """One line per checkpoint with each column padded to its widest value."""
    rows = []
    for checkpoint in checkpoints:
        origin = checkpoint.get("origin")
        rows.append([checkpoint["id"], checkpoint.get("kind", ""), checkpoint.get("label", ""),
                     "origin " + (" ".join(map(str, origin)) if origin else "-"),
                     f"placed {checkpoint.get('placed', 0)}",
                     f"replaced {checkpoint.get('replaced', 0)}",
                     _time(checkpoint.get("time"))])
    widths = [max(len(row[column]) for row in rows) for column in range(len(rows[0]))] if rows else []
    return ["  ".join(cell.ljust(width) for cell, width in zip(row[:-1], widths)) + "  " + row[-1]
            for row in rows]


def _page_line(page, limit, shown, total):
    """`page P/N  (shown of total)` when the total spans more than one page."""
    pages = -(-total // limit)
    if pages > 1:
        print(f"page {page}/{pages}  ({shown} of {total})")
