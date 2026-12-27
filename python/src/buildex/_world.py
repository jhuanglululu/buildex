"""`buildex world`: list and create the worlds of a server that has several."""
from ._history import _session
from ._worktree import _columns
from .errors import BuildexError, PluginError


def list_():
    items = _asked(lambda client: client.world_list())
    for line in _columns([[world["name"], world["kind"]] for world in items]):
        print(line)
    return 0


def create(name, void):
    world = _asked(lambda client: client.world_create(name, "void" if void else "flat"))
    print(f"{world['name']} created")
    return 0


def _asked(action):
    try:
        return _session(action)
    except PluginError as error:
        if error.code != "unknown_op":
            raise
        raise BuildexError("This server doesn't have `buildex world`; only Buildex's own server "
                           "on simc does.") from None
