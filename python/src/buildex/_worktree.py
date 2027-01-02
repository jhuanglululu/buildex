"""`buildex worktree`: create, list and remove worktrees, list conflicts, yield, sync, merge."""
import fnmatch
import sys

from ._history import _page_line, _session, _state
from .errors import PluginError


def create(names):
    """Create the named worktrees. With several, a name that is taken creates none of them."""
    names = list(dict.fromkeys(names))

    def run(client):
        if len(names) > 1:
            taken = [w["name"] for w in client.worktree_list() if w["name"] in names]
            if taken:
                one = len(taken) == 1
                return _refuse("worktree_exists",
                               f"{', '.join(taken)} {'exists' if one else 'exist'} already.",
                               "created")
        for name in names:
            print(f"{client.worktree_create(name).get('name', name)} created")
        return 0
    return _session(run)


def list_():
    items = _session(lambda client: client.worktree_list())
    if not items:
        print("no worktrees")
        return 0
    rows = []
    for worktree in items:
        merged = worktree.get("merged_at")
        status = f"merged at main {merged}" if merged else ""
        if parent := worktree.get("scratch_of"):
            status = f"scratch of {parent}"
        rows.append([worktree["name"], _count(worktree.get("checkpoints", 0), "checkpoint"),
                     _count(worktree.get("cells", 0), "cell"), _box(worktree.get("box")),
                     status])
    for line in _columns(rows):
        print(line)
    return 0


def remove(names, force, merged=False, every=False):
    """Remove the named worktrees (names may be glob patterns), every merged one, or every one.
    All targets are checked first: an unknown name, a pattern that matches nothing, or an
    unmerged worktree without force removes nothing."""
    def run(client):
        items = client.worktree_list()
        parents = {w["scratch_of"]: w["name"] for w in items if w.get("scratch_of")}
        if merged or every:
            targets = [w for w in items if every or (
                not w.get("scratch_of") and w["name"] not in parents and not _unmerged(w))]
            if not targets:
                print("no merged worktrees" if merged and items else "no worktrees")
                return 0
        else:
            targets, missing = _select(items, names, lambda w: w["name"])
            if missing:
                known = ", ".join(w["name"] for w in items) or "none"
                return _refuse("worktree_not_found",
                               f"{_nothing_named(missing, 'worktree')}; worktrees: {known}.")
        names_to_remove = {w["name"] for w in targets}
        for parent, scratch in parents.items():
            if parent in names_to_remove and scratch not in names_to_remove:
                return _refuse("scratch_open", f"Close {scratch} before removing {parent}.")
        targets.sort(key=lambda w: w["name"] in parents)
        unmerged = [] if force else [w for w in targets if _unmerged(w)]
        if unmerged:
            listed = ", ".join(f"{w['name']} ({_count(w['cells'], 'cell')})" for w in unmerged)
            one = len(unmerged) == 1
            return _refuse("worktree_unmerged",
                           f"{listed} {'is' if one else 'are'} not merged into main; merge "
                           f"{'it' if one else 'them'}, or remove with --force to discard "
                           f"{'its' if one else 'their'} changes.")
        for worktree in targets:
            client.worktree_remove(worktree["name"], force)
            print(f"{worktree['name']} removed")
        return 0
    return _session(run)


def _unmerged(worktree):
    """Whether removing the worktree needs force: it has cells and no merge into main."""
    return worktree.get("cells", 0) > 0 and not worktree.get("merged_at")


def _select(items, names, name_of):
    """Items each name or glob pattern picks, in argument order without repeats, and the names
    and patterns that picked nothing."""
    targets, missing = {}, []
    for name in names:
        if _is_pattern(name):
            picked = [item for item in items if fnmatch.fnmatchcase(name_of(item), name)]
        else:
            picked = [item for item in items if name_of(item) == name]
        if not picked:
            missing.append(name)
        for item in picked:
            targets.setdefault(name_of(item), item)
    return list(targets.values()), missing


def _nothing_named(missing, noun):
    """`No worktree is named 'a' or matches 'b-*'`."""
    named = [repr(name) for name in missing if not _is_pattern(name)]
    patterns = [repr(name) for name in missing if _is_pattern(name)]
    parts = ([f"is named {' or '.join(named)}"] if named else []) + \
            ([f"matches {' or '.join(patterns)}"] if patterns else [])
    return f"No {noun} {' or '.join(parts)}"


def _is_pattern(name):
    return any(c in name for c in "*?[")


def _refuse(code, message, done="removed"):
    print(f"error {code}: {message}", file=sys.stderr)
    print(f"nothing {done}", file=sys.stderr)
    return 1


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


def yield_(name, to, box=None, region=None):
    """NAME gives way to `to` at every conflict, or only inside the box or the region that has
    this name on NAME."""
    from ._communication import resolve_box
    result = _session(lambda client: client.worktree_yield(
        name, to, resolve_box(client, box, region, name)))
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


def diff(name, blocks, page, limit):
    result = _session(lambda client: client.worktree_diff(name, page, limit, summary=not blocks))
    total = result["total"]
    print(f"{result['source']} -> {name}  {_count(total, 'cell')}  {_box(result['box'])}".rstrip())
    if blocks:
        for item in result["items"]:
            pos = " ".join(map(str, item["at"]))
            print(f"{pos}  {_state(item['before'])} -> {_state(item['after'])}")
        _page_line(page, limit, len(result["items"]), total)
    else:
        for item in sorted(result["summary"], key=lambda row: -row["count"]):
            print(f"{item['count']}  {_state(item['before'])} -> {_state(item['after'])}")
    return 0


def feedback_list():
    items = _session(lambda client: client.feedback_list())
    if not items:
        print("no open feedback")
    for item in items:
        status = " (closed worktree)" if item.get("detached") else ""
        print(f"#{item['id']}  {item['branch']}{status}  {_box(item['box'])}  "
              f"{item['author']}  {item['message']}")
    return 0


def feedback_resolve(id):
    item = _session(lambda client: client.feedback_resolve(id))
    print(f"resolved #{item['id']} on {item['branch']}")
    return 0
