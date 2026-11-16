"""The `buildex` command."""
import argparse
import sys

from . import _config
from ._client import Client
from .errors import BuildexError, PluginError


def _parser():
    parser = argparse.ArgumentParser(prog="buildex", description="Build in a Minecraft world "
                                     "through the Buildex plugin.")
    commands = parser.add_subparsers(dest="command", required=True, metavar="COMMAND")

    connect = commands.add_parser(
        "connect", help="check the connection and write .buildex/config.toml",
        description="Check the connection with hello and save url, world and token to "
                    ".buildex/config.toml. Options not given keep their saved values.")
    connect.add_argument("--url", help=f"plugin WebSocket URL (default {_config.DEFAULT_URL})")
    connect.add_argument("--world", help="world name; required the first time")
    connect.add_argument("--token", help="bearer token, needed for a non-loopback plugin")

    run = commands.add_parser(
        "run", help="run a script and commit its placements as one checkpoint",
        usage="buildex run SCRIPT --origin X Y Z [--worktree NAME] [-- SCRIPT_ARGS...]",
        description="Run SCRIPT with coordinates relative to --origin. Arguments after -- are "
                    "the script's sys.argv[1:]. The placements are committed only when the "
                    "script finishes without an exception.")
    run.add_argument("script", metavar="SCRIPT")
    run.add_argument("--origin", type=int, nargs=3, required=True, metavar=("X", "Y", "Z"),
                     help="absolute world position of the script's (0, 0, 0)")
    run.add_argument("--worktree", metavar="NAME", default="main",
                     help="branch to build on (default main)")
    return parser


def _connect(options):
    if options.token is not None and options.url is None:
        # The saved URL comes from a file in the current directory, which the caller may not
        # have written; a token is only ever sent to a URL given with it.
        raise BuildexError("--token needs --url on the same command, so the token is sent "
                           "only to a server you name.")
    config = _config.read()
    for key in ("url", "world", "token"):
        if getattr(options, key) is not None:
            config[key] = getattr(options, key)
    _config.require_world(config)
    with Client(config["url"], config["token"]) as client:
        hello = client.hello(config["world"])
    _config.write(config)
    world = hello.get("world", {})
    print(f"connected {world.get('name', config['world'])}  y {world.get('min_y')}..{world.get('max_y')}  "
          f"plugin {hello.get('plugin_version')}  minecraft {hello.get('minecraft_version')}  "
          f"{config['url']}")
    return 0


def main(argv=None):
    argv = sys.argv[1:] if argv is None else list(argv)
    script_args = []
    if "--" in argv:
        split = argv.index("--")
        argv, script_args = argv[:split], argv[split + 1:]
    parser = _parser()
    options = parser.parse_args(argv)
    if script_args and options.command != "run":
        parser.error(f"only `buildex run` takes arguments after --, got {' '.join(script_args)}")
    try:
        if options.command == "connect":
            return _connect(options)
        from ._run import run
        return run(options.script, tuple(options.origin), options.worktree, script_args)
    except PluginError as error:
        print(f"error {error.code}: {error.message}", file=sys.stderr)
        return 1
    except BuildexError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
