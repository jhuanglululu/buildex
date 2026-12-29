"""`buildex world`: list and create the worlds of a server that has several."""
from ._client import Client
from ._worktree import _columns
from .errors import BuildexError, PluginError


def list_(config):
    items = _asked(config, lambda client: client.world_list())
    for line in _columns([[world["name"], world["kind"]] for world in items]):
        print(line)
    return 0


def create(config, name, void):
    world = _asked(config, lambda client: client.world_create(name, "void" if void else "flat"))
    print(f"{world['name']} created")
    return 0


def _asked(config, action):
    """Run action(client) without selecting a world: none may be configured yet, and the
    configured one may not exist."""
    with Client(config["url"], config["token"]) as client:
        try:
            client.hello()
        except PluginError as error:
            # The Paper plugin misses params.world.
            if error.code != "invalid_params":
                raise
            raise BuildexError("This server doesn't have `buildex world`; only Buildex's own "
                               "server on simc does.") from None
        return action(client)
