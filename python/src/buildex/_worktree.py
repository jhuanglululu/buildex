"""`buildex worktree`: create, list and remove worktrees, list conflicts, yield, sync, merge."""
import sys

from ._history import _page_line, _session, _state
from .errors import PluginError


def create(name):
    worktree = _session(lambda client: client.worktree_create(name))
    print(f"{worktree.get('name', name)} created")
    return 0


def list_():
    items = _session(lambda client: client.worktree_list())
    if not items:
        print("no worktrees")
        return 0
    rows = []
    for worktree in items:
        merged = worktree.get("merged_at")
        rows.append([worktree["name"], _count(worktree.get("checkpoints", 0), "checkpoint"),
                     _count(worktree.get("cells", 0), "cell"), _box(worktree.get("box")),
                     f"merged at main {merged}" if merged else ""])
    for line in _columns(rows):
        print(line)
    return 0


def remove(name, force):
    _session(lambda client: client.worktree_remove(name, force))
    print(f"{name} removed")
    return 0


def conflicts(a, b, page, limit):
    result = _session(lambda client: client.worktree_conflicts(a, b, page, limit))
    items, total = result.get("items", []), result.get("total", 0)
    if total == 0:
        print(f"{a} {b}  no conflicts")
        return 0
    print(f"{_count(total, 'cell')} in {_box(result.get('box'))}")
    for line in _conflict_table(a, b, items):
        print(line)
    _page_line(page, limit, len(items), total)
    return 0


def yield_(name, to, box=None):
    """NAME gives way to `to` at every conflict, or only inside box."""
    if box is not None:
        box = [min(box[i], box[i + 3]) for i in range(3)] + [max(box[i], box[i + 3]) for i in range(3)]
    result = _session(lambda client: client.worktree_yield(name, to, box))
    checkpoint = result.get("checkpoint")
    dropped = _count(result.get("dropped", 0), "cell")
    if checkpoint:
        id = checkpoint["id"] if isinstance(checkpoint, dict) else checkpoint
        print(f"{name} {id}  dropped {dropped}")
    else:
        print(f"{name}  dropped {dropped}")
    return 0


def sync(name):
    result = _session(lambda client: client.worktree_sync(name))
    print(f"{name} synced {_count(result.get('updated', 0), 'cell')}")
    return 0


def merge(name):
    try:
        checkpoint = _session(lambda client: client.worktree_merge(name))
    except PluginError as error:
        if error.code != "conflicts":
            raise
        items, total = error.error.get("items") or [], error.error.get("total", 0)
        print(f"conflict with main: {_count(total, 'cell')}", file=sys.stderr)
        # The merge error lists the worktree as `a` and main as `b`, as worktree_conflicts
        # would with a=NAME, b=main.
        for line in _conflict_table(name, "main", items):
            print(line, file=sys.stderr)
        if total > len(items):
            print(f"+{total - len(items)} more", file=sys.stderr)
        print("nothing applied", file=sys.stderr)
        return 1
    print(f"{checkpoint['branch']} {checkpoint['id']}  merged {name}  "
          f"placed {checkpoint.get('placed', 0)}")
    return 0


def _conflict_table(a, b, items):
    """Header and rows: `x y z A B` between two worktrees, `x y z base main WORKTREE` when one
    side is main, whichever order the two were given in."""
    if "main" in (a, b):
        worktree = b if a == "main" else a
        main_key, worktree_key = ("a", "b") if a == "main" else ("b", "a")
        header = ["x", "y", "z", "base", "main", worktree]
        rows = [[*map(str, item["at"]), _state(item.get("base") or "-"),
                 _state(item[main_key]), _state(item[worktree_key])] for item in items]
    else:
        header = ["x", "y", "z", a, b]
        rows = [[*map(str, item["at"]), _state(item["a"]), _state(item["b"])] for item in items]
    return _columns([header, *rows])


def _columns(rows):
    """Lines of cells joined by two spaces, each column padded to its widest cell."""
    widths = [max(len(row[column]) for row in rows) for column in range(len(rows[0]))]
    return ["  ".join(cell.ljust(width) for cell, width in zip(row, widths)).rstrip()
            for row in rows]


def _count(n, noun):
    return f"{n} {noun}{'' if n == 1 else 's'}"


def _box(box):
    if not box:
        return ""
    return f"box {' '.join(map(str, box[:3]))} .. {' '.join(map(str, box[3:]))}"
