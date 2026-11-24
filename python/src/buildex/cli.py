"""The `buildex` command."""
import argparse
import sys

from . import _config
from ._client import Client
from ._picture import VIEWS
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

    log = commands.add_parser("log", help="list a branch's checkpoints, newest first")
    _paging(log)
    _worktree(log)

    diff = commands.add_parser("diff", help="list the changes of one checkpoint",
                               description="List the changes of one checkpoint, the newest "
                                           "when --checkpoint is not given.")
    diff.add_argument("--checkpoint", metavar="ID", help="checkpoint id, for example cp-12")
    _paging(diff)
    _worktree(diff)

    undo = commands.add_parser(
        "undo", help="undo a branch's newest checkpoints",
        description="Undo the branch's newest checkpoints, restoring every cell, including "
                    "cells changed since (listed as overridden). With --keep, changed cells "
                    "are left alone and listed as skipped.")
    redo = commands.add_parser(
        "redo", help="redo a branch's most recently undone checkpoints",
        description="Redo the branch's most recently undone checkpoints, overriding cells "
                    "changed since the undo (listed). With --keep, those cells are left alone "
                    "and listed as skipped. A new checkpoint on the branch discards the undone "
                    "ones.")
    for command in (undo, redo):
        command.add_argument("--count", type=_positive, default=1, metavar="N",
                             help="number of checkpoints (default 1)")
        command.add_argument("--keep", action="store_true",
                             help="leave cells changed since alone instead of overriding them")
        _worktree(command)

    worktree = commands.add_parser("worktree", help="create, list, compare and merge worktrees")
    actions = worktree.add_subparsers(dest="action", required=True, metavar="ACTION")
    actions.add_parser("create", help="create an empty worktree").add_argument("name", metavar="NAME")
    actions.add_parser("list", help="list the world's worktrees")
    remove = actions.add_parser("remove", help="delete a worktree and its history",
                                description="Delete a worktree and its history. A worktree with "
                                            "cells that was never merged needs --force.")
    remove.add_argument("name", metavar="NAME")
    remove.add_argument("--force", action="store_true", help="remove even if unmerged")
    conflicts = actions.add_parser(
        "conflicts", help="list conflicts between two branches",
        description="List cells in conflict between two branches; either may be main.")
    conflicts.add_argument("a", metavar="A")
    conflicts.add_argument("b", metavar="B")
    _paging(conflicts)
    give_way = actions.add_parser(
        "yield", help="make a worktree give way to another branch where they conflict",
        description="Drop NAME's changes at every cell that conflicts with OTHER (a worktree "
                    "or main), or only those inside --box, so OTHER wins there. One "
                    "checkpoint on NAME, which can be undone.")
    give_way.add_argument("name", metavar="NAME")
    give_way.add_argument("to", metavar="OTHER", help="the branch that wins (a worktree or main)")
    give_way.add_argument("--box", type=int, nargs=6, metavar=("X1", "Y1", "Z1", "X2", "Y2", "Z2"),
                          help="only conflicts inside these two inclusive corners, in absolute "
                               "world coordinates (default: every conflict)")
    actions.add_parser(
        "sync", help="accept current main as the base of every conflicting cell",
        description="Set the recorded base to the current main block for every cell in "
                    "conflict with main. Not a checkpoint; cannot be undone.",
    ).add_argument("name", metavar="NAME")
    actions.add_parser(
        "merge", help="write a worktree to main as one checkpoint",
        description="Write NAME's blocks to main as one checkpoint. With any conflict against "
                    "main, nothing is applied and the conflicts are listed.",
    ).add_argument("name", metavar="NAME")

    capture = commands.add_parser(
        "capture", help="capture a box, or list or remove captures",
        usage="buildex capture NAME --box X1 Y1 Z1 X2 Y2 Z2 [--worktree NAME]\n"
              "       buildex capture list\n"
              "       buildex capture remove NAME",
        description="Capture a box of a branch under NAME into .buildex/, replacing any "
                    "capture of that name. Only sections not stored yet are downloaded.")
    capture.add_argument("name", metavar="NAME")
    capture.add_argument("target", nargs="?", help=argparse.SUPPRESS)
    capture.add_argument("--box", type=int, nargs=6, metavar=("X1", "Y1", "Z1", "X2", "Y2", "Z2"),
                         help="two inclusive corners in absolute world coordinates")
    _worktree(capture)

    picture = commands.add_parser(
        "picture", help="render captures",
        usage="buildex picture CAPTURE... (--views LIST | --eye X Y Z --look-at X Y Z [--fov N]) "
              "[--width N] [--height N]",
        description="Render captures into .buildex/pictures/ and print the picture paths. "
                    f"Views: {' '.join(VIEWS)}.")
    picture.add_argument("captures", nargs="+", metavar="CAPTURE")
    pose = picture.add_mutually_exclusive_group(required=True)
    pose.add_argument("--views", metavar="LIST", help="comma-separated view names")
    pose.add_argument("--eye", type=_number, nargs=3, metavar=("X", "Y", "Z"),
                      help="camera position, absolute world coordinates")
    picture.add_argument("--look-at", type=_number, nargs=3, metavar=("X", "Y", "Z"),
                         help="point the camera looks at (with --eye)")
    picture.add_argument("--fov", type=_number, metavar="N",
                         help="vertical field of view in degrees (with --eye; default 70)")
    picture.add_argument("--width", type=_positive, metavar="N", help="pixels (default 1024)")
    picture.add_argument("--height", type=_positive, metavar="N", help="pixels (default 768)")

    assets = commands.add_parser("assets", help="extract the vanilla assets the renderer reads")
    assets_actions = assets.add_subparsers(dest="action", required=True, metavar="ACTION")
    extract = assets_actions.add_parser(
        "extract", help="extract the assets from a Minecraft client jar",
        description="Extract the renderer's vanilla assets from a client jar into "
                    "~/Library/Application Support/buildex/assets/VERSION/. Without --jar, the "
                    "jar of the connected server's version (or --version) is looked for in the "
                    "Minecraft launcher's versions folder and in Gradle caches.")
    extract.add_argument("--jar", metavar="PATH", help="the client jar")
    extract.add_argument("--version", metavar="VERSION",
                         help="Minecraft version (default: the connected server's)")
    extract.add_argument("--force", action="store_true", help="extract again even if complete")

    schematic = commands.add_parser("schematic", help="save, inspect and place Sponge .schem files")
    schematic_actions = schematic.add_subparsers(dest="action", required=True, metavar="ACTION")
    save = schematic_actions.add_parser(
        "save", help="write a box of a branch to a .schem file",
        description="Write a box of a branch to a Sponge version 3 .schem file.")
    save.add_argument("file", metavar="FILE")
    save.add_argument("--box", type=int, nargs=6, required=True,
                      metavar=("X1", "Y1", "Z1", "X2", "Y2", "Z2"),
                      help="two inclusive corners in absolute world coordinates")
    save.add_argument("--overwrite", action="store_true", help="replace an existing file")
    _worktree(save)
    schematic_actions.add_parser(
        "info", help="show a .schem file's size, block count and palette",
    ).add_argument("file", metavar="FILE")
    place = schematic_actions.add_parser(
        "place", help="place a .schem file as one checkpoint",
        description="Place a Sponge version 2 or 3 .schem file with its minimum corner at "
                    "--origin, as one checkpoint of kind schematic. Air cells are placed too "
                    "unless --skip-air is given.")
    place.add_argument("file", metavar="FILE")
    place.add_argument("--origin", type=int, nargs=3, required=True, metavar=("X", "Y", "Z"),
                       help="absolute world position of the schematic's minimum corner")
    place.add_argument("--skip-air", action="store_true", help="leave the file's air cells out")
    _worktree(place)
    return parser


def _number(text):
    """A number kept as typed, for passing on to the renderer."""
    try:
        value = float(text)
    except ValueError:
        value = float("nan")
    if value != value or value in (float("inf"), float("-inf")):
        raise argparse.ArgumentTypeError(f"expected a number, got {text!r}")
    return text


def _positive(text):
    try:
        value = int(text)
    except ValueError:
        value = 0
    if value < 1:
        raise argparse.ArgumentTypeError(f"expected a whole number of at least 1, got {text!r}")
    return value


def _paging(command):
    command.add_argument("--page", type=_positive, default=1, metavar="N",
                         help="page to show, from 1 (default 1)")
    command.add_argument("--limit", type=_positive, default=50, metavar="N",
                         help="items per page (default 50)")


def _worktree(command):
    command.add_argument("--worktree", metavar="NAME", default="main",
                         help="branch (default main)")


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


def _capture(parser, options):
    from . import _capture
    if options.name == "list":
        if options.target is not None or options.box is not None:
            parser.error("`buildex capture list` takes no other arguments")
        return _capture.list_()
    if options.name == "remove":
        if options.target is None or options.box is not None:
            parser.error("usage: buildex capture remove NAME")
        return _capture.remove(options.target)
    if options.target is not None:
        parser.error(f"unexpected argument {options.target!r}; "
                     f"usage: buildex capture NAME --box X1 Y1 Z1 X2 Y2 Z2")
    if options.box is None:
        parser.error("buildex capture NAME needs --box X1 Y1 Z1 X2 Y2 Z2")
    return _capture.capture(options.name, options.box, options.worktree)


def _picture(parser, options):
    from . import _picture
    if options.eye is not None and options.look_at is None:
        parser.error("--eye needs --look-at X Y Z")
    if options.eye is None and (options.look_at is not None or options.fov is not None):
        parser.error("--look-at and --fov go with --eye")
    return _picture.picture(options.captures, options.views, options.eye, options.look_at,
                            options.fov, options.width, options.height)


def _extract(options):
    from . import _assets
    if options.jar is not None:
        return _assets.extract(options.jar, options.version, options.force)
    version = options.version
    if version is None:
        config = _config.require_world(_config.read())
        with Client(config["url"], config["token"]) as client:
            version = client.hello(config["world"]).get("minecraft_version")
    return _assets.extract(_assets.find_jar(version), version, options.force)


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
        if options.command in ("log", "diff", "undo", "redo"):
            from . import _history
            if options.command == "log":
                return _history.log(options.worktree, options.page, options.limit)
            if options.command == "diff":
                return _history.diff(options.worktree, options.checkpoint, options.page,
                                     options.limit)
            if options.command == "undo":
                return _history.undo(options.worktree, options.count, options.keep)
            return _history.redo(options.worktree, options.count, options.keep)
        if options.command == "schematic":
            from . import _schematic
            if options.action == "save":
                return _schematic.save(options.file, options.box, options.worktree, options.overwrite)
            if options.action == "info":
                return _schematic.info(options.file)
            return _schematic.place(options.file, tuple(options.origin), options.worktree,
                                    options.skip_air)
        if options.command == "picture":
            return _picture(parser, options)
        if options.command == "assets":
            return _extract(options)
        if options.command == "capture":
            return _capture(parser, options)
        if options.command == "worktree":
            from . import _worktree
            if options.action == "create":
                return _worktree.create(options.name)
            if options.action == "list":
                return _worktree.list_()
            if options.action == "remove":
                return _worktree.remove(options.name, options.force)
            if options.action == "conflicts":
                return _worktree.conflicts(options.a, options.b, options.page, options.limit)
            if options.action == "yield":
                return _worktree.yield_(options.name, options.to, options.box)
            if options.action == "sync":
                return _worktree.sync(options.name)
            return _worktree.merge(options.name)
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
