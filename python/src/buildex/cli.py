"""The `buildex` command."""
import argparse
import re
import sys

from . import _config
from ._client import Client
from ._core import DYE_COLORS
from ._picture import TIMES, VIEWS
from .errors import BuildexError, PluginError

# The options that take coordinates, which may be written with commas.
_COORDINATES = {"--eye", "--look-at", "--box", "--line", "--at", "--origin", "--tp", "--from", "--to"}
_NUMBER = r"\s*[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?\s*"
_NUMBERS = re.compile(rf"{_NUMBER}(,{_NUMBER})*,?")


def _parser():
    parser = argparse.ArgumentParser(prog="buildex", description="Build in a Minecraft world "
                                     "through the Buildex plugin.",
                                     epilog="Coordinates can also be written with commas: "
                                            "--eye -3,72,0 is --eye -3 72 0.")
    commands = parser.add_subparsers(dest="command", required=True, metavar="COMMAND")

    connect = commands.add_parser(
        "connect", help="check the connection and write .buildex/config.toml",
        description="Check the connection with hello and save url, world and token to "
                    ".buildex/config.toml. Options not given keep their saved values.")
    _server(connect)
    connect.add_argument("--world", help="world name; required the first time")

    run = commands.add_parser(
        "run", help="run a script and commit its placements as one checkpoint",
        usage="buildex run SCRIPT --origin X Y Z [--worktree NAME] [--preview | --no-regions] "
              "[-- SCRIPT_ARGS...]",
        description="Run SCRIPT with coordinates relative to --origin. Arguments after -- are "
                    "the script's sys.argv[1:]. The placements are committed, and the regions "
                    "the script saved replace those of its last run on the branch, only when "
                    "the script finishes without an exception.")
    run.add_argument("script", metavar="SCRIPT")
    run.add_argument("--origin", type=int, nargs=3, required=True, metavar=("X", "Y", "Z"),
                     help="absolute world position of the script's (0, 0, 0)")
    run.add_argument("--worktree", metavar="NAME", default="main",
                     help="branch to build on (default main)")
    regions = run.add_mutually_exclusive_group()
    regions.add_argument("--preview", action="store_true",
                         help="save the script's regions without committing any block")
    regions.add_argument("--no-regions", action="store_true",
                         help="commit the blocks without saving regions; those of the script's "
                              "last run are removed")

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

    world = commands.add_parser(
        "world", help="list and create the server's worlds",
        description="The worlds of Buildex's own server on simc; the Paper plugin has no such "
                    "command. It needs no configured world. Every other command is about the "
                    "world that `buildex connect --world NAME` picked for this directory.")
    actions = world.add_subparsers(dest="action", required=True, metavar="ACTION")
    _server(actions.add_parser("list", help="list the worlds, flat or void"))
    create = actions.add_parser("create", help="create a world")
    create.add_argument("name", metavar="NAME", help="a-z, 0-9, _ and -, at most 32")
    create.add_argument("--void", action="store_true",
                        help="nothing but a small stone platform around 0 0 0, not flat ground")
    _server(create)

    feedback = commands.add_parser("feedback", help="read and resolve simc player feedback")
    actions = feedback.add_subparsers(dest="action", required=True)
    actions.add_parser("list", help="list open feedback in this world")
    resolve = actions.add_parser("resolve", help="close one feedback item")
    resolve.add_argument("id", type=_positive, metavar="ID")

    worktree = commands.add_parser("worktree", help="create, list, compare and merge worktrees")
    actions = worktree.add_subparsers(dest="action", required=True, metavar="ACTION")
    actions.add_parser(
        "create", help="create empty worktrees",
        description="Create empty worktrees. If one of several names is taken, none is created.",
    ).add_argument("names", nargs="+", metavar="NAME")
    actions.add_parser("list", help="list the world's worktrees")
    changes = actions.add_parser("diff", help="compare with the source, including hand edits (simc)")
    changes.add_argument("name", metavar="NAME")
    changes.add_argument("--blocks", action="store_true", help="show individual changes by page")
    _paging(changes)
    remove = actions.add_parser(
        "remove", help="delete worktrees and their history",
        usage="buildex worktree remove (NAME... | --merged | --all) [--force]",
        description="Delete worktrees and their history. A NAME may be a quoted glob pattern "
                    "such as 'roof-*'. A worktree with cells that was never merged needs "
                    "--force. Every target is checked first; if any is unknown or needs "
                    "--force, nothing is removed.")
    remove.add_argument("names", nargs="*", metavar="NAME")
    remove.add_argument("--merged", action="store_true",
                        help="every worktree that is merged or has no cells")
    remove.add_argument("--all", action="store_true", help="every worktree")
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
    where = give_way.add_mutually_exclusive_group()
    _box(where, "only conflicts inside these two inclusive corners, in absolute world "
                "coordinates (default: every conflict)")
    _region(where)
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
        usage="buildex capture NAME (--box X1 Y1 Z1 X2 Y2 Z2 | --region NAME) [--worktree NAME]\n"
              "       buildex capture list\n"
              "       buildex capture remove (NAME... | --all)",
        description="Capture a box of a branch under NAME into .buildex/, replacing any "
                    "capture of that name. Only sections not stored yet are downloaded. "
                    "A capture is a frozen copy: capture again to see later changes. The "
                    "box is at most 400 x 384 x 400. remove takes names, quoted glob "
                    "patterns such as 'tower-*', or --all.")
    capture.add_argument("name", metavar="NAME")
    capture.add_argument("targets", nargs="*", help=argparse.SUPPRESS)
    capture.add_argument("--all", action="store_true", help=argparse.SUPPRESS)
    where = capture.add_mutually_exclusive_group()
    _box(where)
    _region(where)
    _worktree(capture)

    picture = commands.add_parser(
        "picture", help="render captures",
        usage="buildex picture CAPTURE... (--views LIST | --eye X Y Z (--look-at X Y Z | "
              "--yaw DEG --pitch DEG) [--fov N]) [--time TIME] [--show LIST] [--cut LIST] "
              "[--width N] [--height N] [--out DIR] [--no-skins]\n       buildex picture --list",
        description="Render captures into .buildex/pictures/ (or --out DIR) and print the "
                    "picture paths. "
                    f"Views: {' '.join(VIEWS)}. A side view is level and named for the "
                    "side the camera stands on (north looks south at the north face); an "
                    "iso view looks 35 degrees down from the named corner; top looks "
                    "straight down with north at the top. Each of them is fitted to the "
                    "capture's box, including its air. --views also takes the names of your "
                    "own views (see `buildex view`). Files are named "
                    "<capture>-<view>.png, or <capture>-pose.png with --eye, and replace "
                    "earlier ones of the same name; a cut is added to the name. Pictures are lit for --time, whatever the "
                    "server's time is, under a clear sky with a full moon. --show chooses what "
                    "is drawn: ids and sets separated by commas, applied left to right starting "
                    "from nothing; a name adds its id or every id of its set, and a leading - "
                    "removes them. Ids are blocks, sky, labels (name labels), one per entity "
                    "type and one per particle type the renderer draws; sets include mobs, "
                    "hostile, passive, players, entities and particles; --list prints every id and every set with what it "
                    "holds. Without blocks, entities keep the light the blocks give them; "
                    "without sky the background is one flat colour, the horizon's. Player skins "
                    "the captures need are first downloaded from textures.minecraft.net into "
                    ".buildex/skins/, unless --no-skins is given.")
    picture.add_argument("captures", nargs="*", metavar="CAPTURE")
    pose = picture.add_mutually_exclusive_group()
    pose.add_argument("--views", metavar="LIST", help="comma-separated view names")
    pose.add_argument("--eye", type=_number, nargs=3, metavar=("X", "Y", "Z"),
                      help="camera position, absolute world coordinates")
    picture.add_argument("--look-at", type=_number, nargs=3, metavar=("X", "Y", "Z"),
                         help="point the camera looks at (with --eye)")
    picture.add_argument("--yaw", type=_number, metavar="DEG",
                         help="with --eye and --pitch, in place of --look-at: Minecraft yaw, as "
                              "`buildex players` prints it (0 looks south, toward +z; 90 west)")
    picture.add_argument("--pitch", type=_number, metavar="DEG",
                         help="with --eye and --yaw: Minecraft pitch (positive looks down)")
    picture.add_argument("--fov", type=_number, metavar="N",
                         help="vertical field of view in degrees (with --eye; default 70)")
    picture.add_argument("--time", metavar="TIME",
                         help=f"time of day: {', '.join(TIMES)} (as `/time set` has them), or "
                              "ticks 0 to 23999 (default noon)")
    picture.add_argument("--show", metavar="LIST",
                         help="what is drawn, e.g. default,-labels or blocks,sky (default "
                              "default, everything but players; default,player adds them)")
    picture.add_argument("--cut", metavar="LIST",
                         help="leave out every block past a coordinate, e.g. up=68 to look into "
                              "the rooms below, or north=-20 for a section seen from the north; "
                              "sides: north south east west up down, separated by commas")
    picture.add_argument("--list", action="store_true",
                         help="print every id and set --show takes, then exit; takes no "
                              "capture")
    picture.add_argument("--width", type=_positive, metavar="N", help="pixels (default 1024)")
    picture.add_argument("--height", type=_positive, metavar="N", help="pixels (default 768)")
    picture.add_argument("--out", metavar="DIR",
                         help="folder to write the pictures to, created if missing "
                              "(default .buildex/pictures/)")
    picture.add_argument("--no-skins", action="store_true",
                         help="do not download player skins; players get the default skin")

    view = commands.add_parser(
        "view", help="keep camera positions under names",
        description="Camera positions of this project, kept in .buildex/views.json. `buildex "
                    "picture --views` draws from them and `buildex tell --tp` sends players to "
                    "them.")
    view_actions = view.add_subparsers(dest="action", required=True, metavar="ACTION")
    keep = view_actions.add_parser(
        "put", help="keep a view, replacing any view of that name",
        usage="buildex view put NAME (--eye X Y Z (--look-at X Y Z | --yaw DEG --pitch DEG) | "
              "--from-player PLAYER) [--fov N]")
    keep.add_argument("name", metavar="NAME")
    source = keep.add_mutually_exclusive_group(required=True)
    source.add_argument("--eye", type=_number, nargs=3, metavar=("X", "Y", "Z"),
                        help="camera position, absolute world coordinates")
    source.add_argument("--from-player", metavar="PLAYER",
                        help="where this player stands and looks now")
    keep.add_argument("--look-at", type=_number, nargs=3, metavar=("X", "Y", "Z"),
                      help="point the camera looks at (with --eye)")
    keep.add_argument("--yaw", type=_number, metavar="DEG", help="Minecraft yaw (with --eye)")
    keep.add_argument("--pitch", type=_number, metavar="DEG", help="Minecraft pitch (with --eye)")
    keep.add_argument("--fov", type=_number, metavar="N",
                      help="vertical field of view of pictures in degrees (default 70)")
    view_actions.add_parser("list", help="list the views")
    _targets(view_actions.add_parser(
        "remove", help="remove views", usage="buildex view remove (NAME... | --all)",
        description="Remove views. A NAME may be a quoted glob pattern such as 'hall-*'. If a "
                    "name is unknown, nothing is removed."), "view")

    layer = commands.add_parser(
        "slice", help="print one layer of a capture as text",
        description="Print one layer of a capture, a character for each block, with the world "
                    "coordinates along its edges and what each character stands for. A dot is "
                    "air. --y is a floor plan with north at the top; --z is seen from the south "
                    "and --x from the west, with the top at the top.")
    layer.add_argument("capture", metavar="CAPTURE")
    plane = layer.add_mutually_exclusive_group(required=True)
    for axis in "xyz":
        plane.add_argument(f"--{axis}", type=int, metavar="N", help=f"the layer at {axis} N")

    check = commands.add_parser(
        "check", help="find misplaced blocks and unreadable signs in captures",
        description="Look through captures for blocks that are not where or how the game would "
                    "have them and signs that cannot be read, print how many of each kind there "
                    "are and where, and exit with status 1 when there are any. "
                    "Nothing is changed. Rules: floating (blocks joined to neither the ground "
                    "nor the capture's edge), leak (water and lava that would flow out), falling "
                    "(sand and the like over air), unsupported (plants, torches, carpets, signs "
                    "and others without the block they need), half (doors, beds and tall plants "
                    "without their other part), unconnected (fences, panes, walls and stairs "
                    "that do not fit their neighbors), sign (signs without text on a side that "
                    "shows, and lines wider than the sign).")
    check.add_argument("captures", nargs="+", metavar="CAPTURE")
    check.add_argument("--only", metavar="LIST", help="rules to use, separated by commas "
                                                      "(default all)")
    check.add_argument("--limit", type=_positive, default=4, metavar="N",
                       help="positions to print for each kind of finding (default 4)")

    walk = commands.add_parser(
        "walk", help="find out whether a player can walk somewhere in a capture",
        usage="buildex walk CAPTURE --from (VIEW | X Y Z) [--to (VIEW... | X Y Z) | "
              "--to-tag TAG... | --limit N]",
        description="Walk through a capture on foot: up stairs, slabs and ladders, through doors, "
                    "gates and trapdoors that open by hand, down drops of at most 3 blocks. "
                    "Swimming is not looked at. For "
                    "each place to go to it prints the number of steps and every jump the way "
                    "needs, or the nearest places it ends at and what is in the way there; then "
                    "the exit status is 1. Places are views (see `buildex view`) or eye "
                    "positions; in the air, the ground below counts, and otherwise the nearest "
                    "height to stand at, up to 2 blocks away. Without --to and --to-tag it goes "
                    "everywhere and prints how many places can be reached, on which sides the way "
                    "gets to the edge of the capture, and the places without a way back to the "
                    "start; with any of these the exit status is 1. For this alone, a fall of "
                    "more than 3 and less than 23 blocks is a way down too.")
    walk.add_argument("capture", metavar="CAPTURE")
    walk.add_argument("--from", dest="start", nargs="+", required=True, metavar="VIEW",
                      help="where to start: a view, or X Y Z")
    goal = walk.add_mutually_exclusive_group()
    goal.add_argument("--to", nargs="+", metavar="VIEW",
                      help="where to go: one or more views, or X Y Z")
    goal.add_argument("--to-tag", action="extend", nargs="+", metavar="TAG",
                      help="go to every region with any of these tags, as the capture's branch "
                           "shows them; asks the server for the regions")
    goal.add_argument("--limit", type=_positive, default=4, metavar="N",
                      help="without --to and --to-tag: groups of places without a way back to "
                           "print (default 4)")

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
    where = save.add_mutually_exclusive_group(required=True)
    _box(where)
    _region(where)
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

    publish = commands.add_parser(
        "publish", help="write a branch as a map for a game server on simc",
        usage="buildex publish OUTPUT [--worktree NAME]",
        description="Write a branch as a map that a game server on simc loads: OUTPUT/world.simc "
                    "with the blocks of every chunk that something was built in, and "
                    "OUTPUT/regions.json with the regions the branch shows. OUTPUT is made if "
                    "needed, and the files of an earlier publish are replaced. Only the simc "
                    "server has it.")
    publish.add_argument("output", metavar="OUTPUT", help="the folder to write")
    _worktree(publish)

    commands.add_parser(
        "players", help="list the players in the world",
        description="List the players in the world with their eye position, yaw and pitch, "
                    "and the block each looks at within reach.")

    region = commands.add_parser(
        "region", help="name, tag, show, hide and remove boxes that players see",
        description="Named boxes of the world, stored by the plugin. Players see each one as "
                    "glowing edges with its name; captures never hold them. capture, schematic "
                    "save and worktree yield take --region NAME in place of --box.")
    region_actions = region.add_subparsers(dest="action", required=True, metavar="ACTION")
    put = region_actions.add_parser(
        "put", help="name a box, replacing the box of any region of that name",
        usage="buildex region put NAME --box X1 Y1 Z1 X2 Y2 Z2 [--tag TAG]... [--color NAME] "
              "[--description TEXT] [--ttl SECONDS]",
        description="Name a box. If the region exists its box is replaced, and the tags, color "
                    "and description that are not given are kept. A name is 1 to 64 of a-z, 0-9, "
                    "_, -, . and :, starting with a letter or digit.")
    put.add_argument("name", metavar="NAME")
    _box(put, required=True)
    put.add_argument("--tag", action="append", metavar="TAG",
                     help="a tag, 1 to 32 of a-z, 0-9, _, - and :; repeat for more. Replaces the "
                          "region's earlier tags")
    put.add_argument("--color", metavar="NAME",
                     help="one of the 16 dye colors (default: picked by the first tag): "
                          + " ".join(DYE_COLORS))
    put.add_argument("--description", metavar="TEXT", help="what the region is for")
    put.add_argument("--ttl", type=_positive, metavar="SECONDS",
                     help="seconds until it disappears, 1 to 86400 (default: it stays)")
    tag = region_actions.add_parser(
        "tag", help="add tags to regions or remove them",
        usage="buildex region tag NAME... [--add TAG]... [--remove TAG]...",
        description="Add tags to regions or remove them. A NAME may be a quoted glob pattern "
                    "such as 'house.*'.")
    tag.add_argument("names", nargs="+", metavar="NAME")
    tag.add_argument("--add", action="append", metavar="TAG", help="a tag to add; repeat for more")
    tag.add_argument("--remove", action="append", metavar="TAG",
                     help="a tag to remove; repeat for more")
    listing = region_actions.add_parser(
        "list", help="list the world's regions",
        description="List the regions of every branch. What a script saved on the worktree NAME "
                    "is listed as REGION+NAME, which works wherever a region is named.")
    listing.add_argument("--tag", action="extend", nargs="+", metavar="TAG",
                         help="only regions with any of these tags")
    listing.add_argument("--json", action="store_true",
                         help="print a JSON array of the regions, for programs")
    for action, help, description in (
            ("show", "show regions to the players online",
             "Show regions to every player online in the world. A tag also covers regions that "
             "get it later."),
            ("hide", "hide regions from the players online",
             "Hide regions from every player online in the world. A tag also covers regions that "
             "get it later."),
            ("remove", "remove regions",
             "Remove regions. The last change of a branch cannot be removed, only hidden.")):
        command = region_actions.add_parser(
            action, help=help,
            description=f"{description} A NAME may be a quoted glob pattern such as 'house.*', "
                        "which picks the regions there are now.",
            usage=f"buildex region {action} (NAME... | --tag TAG... | --all)")
        command.add_argument("names", nargs="*", metavar="NAME")
        command.add_argument("--tag", action="extend", nargs="+", metavar="TAG",
                             help="every region with any of these tags")
        command.add_argument("--all", action="store_true", help="every region")

    annotate = commands.add_parser(
        "annotate", help="draw lines and labels in the world for players to see",
        description="Markers drawn in the world for players, never part of the world or of "
                    "captures. Each expires after --ttl seconds.")
    annotate_actions = annotate.add_subparsers(dest="action", required=True, metavar="ACTION")
    mark = annotate_actions.add_parser(
        "put", help="draw a line or label, replacing any annotation with that id",
        usage="buildex annotate put ID (--line X1 Y1 Z1 X2 Y2 Z2 | --at X Y Z --text TEXT) "
              "[--color NAME] [--ttl SECONDS]",
        description="Draw an annotation. --line points are "
                    "sent exactly as written, so a line can run along any block face. An --at "
                    "coordinate written as a whole number (3, -12) is the centre of that block "
                    "on that axis and is sent as 3.5, -11.5; one written with a decimal point "
                    "(3.0, 3.25) is sent exactly. Only a label (--at) has --text; to name a "
                    "line, add a separate label with --at. For a box use buildex region put.")
    mark.add_argument("id", metavar="ID")
    shape = mark.add_mutually_exclusive_group(required=True)
    # Boxes were annotations once; using the old options says where they went.
    shape.add_argument("--box", "--region", nargs="*", action=_BoxMoved, help=argparse.SUPPRESS)
    shape.add_argument("--line", type=_exact, nargs=6, metavar=("X1", "Y1", "Z1", "X2", "Y2", "Z2"),
                       help="a line between two points, sent exactly as written")
    shape.add_argument("--at", type=_point, nargs=3, metavar=("X", "Y", "Z"),
                       help="a label at a point (see above); needs --text")
    mark.add_argument("--text", metavar="TEXT",
                      help="the label's text (with --at only), at most 256 characters")
    mark.add_argument("--color", metavar="NAME",
                      help=f"one of the 16 dye colors (default orange): {' '.join(DYE_COLORS)}")
    mark.add_argument("--ttl", type=_positive, metavar="SECONDS",
                      help="seconds until it disappears, 1 to 86400 (default 1800)")
    annotate_actions.add_parser("list", help="list the world's annotations")
    _targets(annotate_actions.add_parser(
        "remove", help="remove annotations", usage="buildex annotate remove (ID... | --all)",
        description="Remove annotations. An ID may be a quoted glob pattern such as 'path-*'. If "
                    "an id is unknown, nothing is removed."), "annotation", "ID")

    tell = commands.add_parser(
        "tell", help="send a chat line to players",
        usage="buildex tell TEXT [--player NAME] [--tp (VIEW | X Y Z [--yaw DEG] [--pitch DEG])]",
        description="Send one chat line of at most 45 characters to a player, or to every "
                    "player in the world. With --tp the line has a [tp] button that puts the "
                    "clicking player's eyes at X Y Z, or at a view kept with `buildex view "
                    "put`, looking the way it does.")
    tell.add_argument("text", metavar="TEXT")
    tell.add_argument("--player", metavar="NAME", help="the one player to tell (default: all)")
    tell.add_argument("--tp", nargs="+", metavar="VIEW",
                      help="the view, or the eye position X Y Z, the [tp] button takes the "
                           "player to")
    tell.add_argument("--yaw", type=float, metavar="DEG", help="yaw after the teleport (with --tp)")
    tell.add_argument("--pitch", type=float, metavar="DEG",
                      help="pitch after the teleport (with --tp)")
    return parser


class _BoxMoved(argparse.Action):
    def __call__(self, parser, namespace, values, option_string=None):
        parser.error(f"annotate put has no {option_string}: a box is a region, which players see "
                     f"with its name. Use: buildex region put NAME --box X1 Y1 Z1 X2 Y2 Z2 "
                     f"[--color NAME] [--ttl SECONDS]")


def _targets(command, noun, metavar="NAME"):
    command.add_argument("names", nargs="*", metavar=metavar)
    command.add_argument("--all", action="store_true", help=f"every {noun}")


def _check_targets(parser, options, metavar="NAME"):
    """Either names or --all."""
    if bool(options.names) == options.all:
        parser.error(f"usage: buildex {options.command} {options.action} ({metavar}... | --all)")


def _box(command, help="two inclusive corners in absolute world coordinates", required=False):
    command.add_argument("--box", type=int, nargs=6, metavar=("X1", "Y1", "Z1", "X2", "Y2", "Z2"),
                         required=required, help=help)


def _region(command):
    command.add_argument("--region", metavar="NAME", help="the box of a named region, as the "
                         "command's branch shows it, in place of --box")


def _number(text):
    """A number kept as typed, for passing on to the renderer."""
    try:
        value = float(text)
    except ValueError:
        value = float("nan")
    if value != value or value in (float("inf"), float("-inf")):
        raise argparse.ArgumentTypeError(f"expected a number, got {text!r}")
    return text


def _exact(text):
    """A --line coordinate, as written: a whole number or a number with a decimal point."""
    if re.fullmatch(r"[+-]?[0-9]+", text):
        return int(text)
    if re.fullmatch(r"[+-]?([0-9]+\.[0-9]*|\.[0-9]+)", text):
        return float(text)
    raise argparse.ArgumentTypeError(f"expected a whole number or a number with a decimal point, "
                                     f"got {text!r}")


def _point(text):
    """An --at coordinate: a whole number means the centre of that block on the axis
    (n + 0.5); a number with a decimal point is taken exactly."""
    value = _exact(text)
    return value + 0.5 if isinstance(value, int) else value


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


def _server(command):
    command.add_argument("--url", help="plugin WebSocket URL (default: the saved one, or "
                                       f"{_config.DEFAULT_URL})")
    command.add_argument("--token", help="bearer token, needed for a non-loopback plugin")


def _server_config(options):
    """The saved connection settings, with --url and --token in their place where given."""
    if options.token is not None and options.url is None:
        # The saved URL comes from a file in the current directory, which the caller may not
        # have written; a token is only ever sent to a URL given with it.
        raise BuildexError("--token needs --url on the same command, so the token is sent "
                           "only to a server you name.")
    config = _config.read()
    for key in ("url", "token"):
        if getattr(options, key) is not None:
            config[key] = getattr(options, key)
    return config


def _connect(options):
    config = _server_config(options)
    if options.world is not None:
        config["world"] = options.world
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
        if options.targets or options.all or options.box is not None or options.region is not None:
            parser.error("`buildex capture list` takes no other arguments")
        return _capture.list_()
    if options.name == "remove":
        if (bool(options.targets) == options.all or options.box is not None
                or options.region is not None):
            parser.error("usage: buildex capture remove (NAME... | --all)")
        return _capture.remove(options.targets, options.all)
    if options.all:
        parser.error("--all is only for `buildex capture remove`")
    if options.targets:
        parser.error(f"unexpected argument {options.targets[0]!r}; "
                     f"usage: buildex capture NAME (--box X1 Y1 Z1 X2 Y2 Z2 | --region NAME)")
    if options.box is None and options.region is None:
        parser.error("buildex capture NAME needs --box X1 Y1 Z1 X2 Y2 Z2 or --region NAME")
    return _capture.capture(options.name, options.box, options.worktree, options.region)


def _communicate(parser, options):
    from . import _communication as c
    if options.command == "players":
        return c.players()
    if options.command == "region":
        if options.action == "put":
            return c.region_put(options.name, options.box, options.tag, options.color,
                                options.description, options.ttl)
        if options.action == "tag":
            if not options.add and not options.remove:
                parser.error("buildex region tag NAME... needs --add TAG or --remove TAG")
            return c.region_tag(options.names, options.add, options.remove)
        if options.action == "list":
            return c.region_list(options.tag, options.json)
        if bool(options.names) + bool(options.tag) + options.all != 1:
            parser.error(f"usage: buildex region {options.action} (NAME... | --tag TAG... | --all)")
        action = {"show": c.region_show, "hide": c.region_hide, "remove": c.region_remove}
        return action[options.action](options.names, options.tag, options.all)
    if options.command == "annotate":
        if options.action == "put":
            if options.text is not None and options.at is None:
                parser.error("only a label has text: --text goes with --at X Y Z; to name a "
                             "line, add a separate label with --at")
            return c.annotation_put(options.id, options.line, options.at, options.text,
                                    options.color, options.ttl)
        if options.action == "list":
            return c.annotation_list()
        _check_targets(parser, options, "ID")
        return c.annotation_remove(options.names, options.all)
    if options.tp is None and (options.yaw is not None or options.pitch is not None):
        parser.error("--yaw and --pitch go with --tp X Y Z")
    tp, yaw, pitch = options.tp, options.yaw, options.pitch
    if tp is not None and len(tp) == 1:
        if yaw is not None or pitch is not None:
            parser.error("--yaw and --pitch go with --tp X Y Z; a view has its own")
        from . import _views
        view = _views.get(tp[0])
        tp, yaw, pitch = view["eye"], view["yaw"], view["pitch"]
    elif tp is not None:
        try:
            tp = [float(n) for n in tp]
        except ValueError:
            tp = []
        if len(tp) != 3:
            parser.error("--tp takes the name of a view or X Y Z")
    return c.tell(options.text, options.player, tp, yaw, pitch)


def _view(parser, options):
    from . import _views
    if options.action == "list":
        return _views.list_()
    if options.action == "remove":
        _check_targets(parser, options)
        return _views.remove(options.names, options.all)
    _check_direction(parser, options)
    return _views.put(options.name, options.eye, options.look_at, options.yaw,
                      options.pitch, options.fov, options.from_player)


def _check_direction(parser, options):
    """--eye comes with one of --look-at and --yaw --pitch, and these only with --eye."""
    angles = (options.yaw, options.pitch)
    if options.eye is None:
        if options.look_at is not None or angles != (None, None):
            parser.error("--look-at, --yaw and --pitch go with --eye")
    elif None in angles and angles != (None, None):
        parser.error("--yaw and --pitch go together")
    elif (options.look_at is None) == (options.yaw is None):
        parser.error("--eye needs either --look-at X Y Z or --yaw DEG --pitch DEG")


def _picture(parser, options):
    from . import _picture
    if options.list:
        if options.captures or options.views is not None or options.eye is not None:
            parser.error("--list takes no capture and no view")
        return _picture.list_shown()
    if not options.captures:
        parser.error("name at least one capture")
    if options.views is None and options.eye is None:
        parser.error("give --views LIST or --eye X Y Z")
    if options.eye is None and options.fov is not None:
        parser.error("--fov goes with --eye; a view has its own")
    _check_direction(parser, options)
    look_at = options.look_at
    if options.yaw is not None:
        look_at = _picture.look_at_point(options.eye, options.yaw, options.pitch)
    return _picture.picture(options.captures, options.views, options.eye, look_at,
                            options.fov, options.width, options.height, not options.no_skins,
                            options.out, options.time, options.show, options.cut)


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


def _without_commas(argv):
    """The arguments with the coordinates that are written with commas (-3,72,0) apart, each as
    it was written: argparse would take the first minus sign for an option."""
    out, wanted = [], False
    for word in argv:
        option, equals, value = word.partition("=")
        if option in _COORDINATES and equals and _NUMBERS.fullmatch(value):
            out.append(option)
            word, wanted = value, True
        elif word in _COORDINATES:
            wanted = True
        else:
            wanted = wanted and _NUMBERS.fullmatch(word) is not None
        if wanted and "," in word:
            out += [number.strip() for number in word.split(",") if number.strip()]
        else:
            out.append(word)
    return out


def main(argv=None):
    argv = sys.argv[1:] if argv is None else list(argv)
    script_args = []
    if "--" in argv:
        split = argv.index("--")
        argv, script_args = argv[:split], argv[split + 1:]
    parser = _parser()
    options = parser.parse_args(_without_commas(argv))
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
                return _schematic.save(options.file, options.box, options.worktree, options.overwrite,
                                       options.region)
            if options.action == "info":
                return _schematic.info(options.file)
            return _schematic.place(options.file, tuple(options.origin), options.worktree,
                                    options.skip_air)
        if options.command == "publish":
            from ._publish import publish
            return publish(options.output, options.worktree)
        if options.command == "picture":
            return _picture(parser, options)
        if options.command == "slice":
            from ._slice import print_slice
            axis = next(axis for axis in "xyz" if getattr(options, axis) is not None)
            return print_slice(options.capture, axis, getattr(options, axis))
        if options.command == "check":
            from ._check import check
            return check(options.captures, options.only, options.limit)
        if options.command == "walk":
            from ._walk import explore, place, walk, walk_to_tags
            if options.to_tag is not None:
                return walk_to_tags(options.capture, place(options.start), options.to_tag)
            if options.to is None:
                return explore(options.capture, place(options.start), options.limit)
            numbers = all(word.replace("-", "").replace(".", "").isdigit() for word in options.to)
            goals = [options.to] if numbers else [[name] for name in options.to]
            return walk(options.capture, place(options.start), [place(goal) for goal in goals])
        if options.command == "view":
            return _view(parser, options)
        if options.command == "assets":
            return _extract(options)
        if options.command == "capture":
            return _capture(parser, options)
        if options.command in ("players", "region", "annotate", "tell"):
            return _communicate(parser, options)
        if options.command == "world":
            from . import _world
            config = _server_config(options)
            if options.action == "list":
                return _world.list_(config)
            return _world.create(config, options.name, options.void)
        if options.command == "feedback":
            from . import _worktree
            if options.action == "list":
                return _worktree.feedback_list()
            return _worktree.feedback_resolve(options.id)
        if options.command == "worktree":
            from . import _worktree
            if options.action == "diff":
                return _worktree.diff(options.name, options.blocks, options.page, options.limit)
            if options.action == "create":
                return _worktree.create(options.names)
            if options.action == "list":
                return _worktree.list_()
            if options.action == "remove":
                if bool(options.names) + options.merged + options.all != 1:
                    parser.error("usage: buildex worktree remove (NAME... | --merged | --all) "
                                 "[--force]")
                return _worktree.remove(options.names, options.force, options.merged, options.all)
            if options.action == "conflicts":
                return _worktree.conflicts(options.a, options.b, options.page, options.limit)
            if options.action == "yield":
                return _worktree.yield_(options.name, options.to, options.box, options.region)
            if options.action == "sync":
                return _worktree.sync(options.name)
            return _worktree.merge(options.name)
        from ._run import run
        return run(options.script, tuple(options.origin), options.worktree, script_args,
                   options.preview, options.no_regions)
    except PluginError as error:
        print(f"error {error.code}: {error.message}", file=sys.stderr)
        return 1
    except BuildexError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
