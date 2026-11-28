"""`buildex run`: execute a script against the plugin and commit its placements as one checkpoint."""
import os
import runpy
import sys
import traceback

from . import _config, _core
from ._client import Client

PALETTE_SIZE = 8


def run(script, origin, branch="main", script_args=()):
    """Run a script and commit it; returns the process exit status.

    Prints the checkpoint and palette on success. When the script raises, nothing is
    committed and the traceback goes to stderr."""
    script = os.path.abspath(script)
    if not os.path.isfile(script):
        print(f"error: script not found: {script}", file=sys.stderr)
        return 2
    config = _config.require_world(_config.read())
    try:
        with Client(config["url"], config["token"]) as client:
            committed, checkpoint, status = _session(client, config["world"], script, origin,
                                                     branch, script_args)
    finally:
        _core.finish()
    if not committed:
        return status
    sys.stdout.flush()
    print_checkpoint(checkpoint, branch)
    return 0


def print_checkpoint(checkpoint, branch):
    """The checkpoint and palette lines, or one line when the commit changed no cell and the
    plugin made no checkpoint (checkpoint is None)."""
    if checkpoint is None:
        # Every placement matched the branch already.
        print(f"{branch}  nothing changed")
        return
    print(_checkpoint_line(checkpoint))
    print(_palette_line(checkpoint.get("palette") or {}))


def _session(client, world, script, origin, branch, script_args):
    """(True, checkpoint or None, 0) after a commit, else (False, None, exit status)."""
    hello = client.hello(world)
    catalog = client.catalog(_config.store())
    _core.start(client, branch, origin, hello["world"], catalog.get("blocks", []),
                catalog.get("banner_patterns"))
    _core.minecraft_version = hello.get("minecraft_version")
    _merge_face_colors(_core.minecraft_version)
    _core.named_regions = client.region_list()
    status = _execute(script, script_args)
    if status != 0:
        return False, None, status
    changes = _core.changes()
    if not changes["cells"]:
        print(f"{branch}  nothing placed")
        return False, None, 0
    checkpoint = client.commit(branch, "run", os.path.basename(script), origin,
                               changes["states"], changes["cells"], changes["reads"],
                               changes["data"])
    return True, checkpoint, 0


def _merge_face_colors(version):
    """Adds `faces` from the assets' face-colors.json for the server's version to the catalog
    entries, for `catalog.query(color=...)`. Without the file the entries stay as they are."""
    from . import _assets
    from .errors import BuildexError
    try:
        faces = _assets.face_colors(version) if isinstance(version, str) else None
    except BuildexError:
        faces = None
    for id, entry in _core.catalog["blocks"].items() if faces else ():
        found = faces.get(id)
        if isinstance(found, dict) and found:
            entry["faces"] = found


def _execute(script, script_args):
    """Run the script as __main__ with its own argv and directory on sys.path; returns 0 when
    it finished, else the exit status to use."""
    saved_argv, saved_path = sys.argv, list(sys.path)
    sys.argv = [script, *script_args]
    sys.path.insert(0, os.path.dirname(script))
    try:
        runpy.run_path(script, run_name="__main__")
    except SystemExit as exit:
        # sys.exit() and sys.exit(0) finish the script normally; any other status is a failure.
        if exit.code is None or exit.code == 0:
            return 0
        if isinstance(exit.code, int):
            return exit.code
        print(exit.code, file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("interrupted; nothing was committed", file=sys.stderr)
        return 130
    except BaseException as error:
        sys.stdout.flush()
        traceback.print_exception(type(error), error, _from_script(error.__traceback__, script))
        print("the script raised; nothing was committed", file=sys.stderr)
        return 1
    finally:
        sys.argv = saved_argv
        sys.path[:] = saved_path
    return 0


def _from_script(tb, script):
    """The traceback from the script's first frame on, without the runner's frames."""
    start = tb
    while start is not None and start.tb_frame.f_code.co_filename != script:
        start = start.tb_next
    return start or tb


def _checkpoint_line(checkpoint):
    box = checkpoint.get("box")
    where = (f"box {' '.join(map(str, box[:3]))} .. {' '.join(map(str, box[3:]))}"
             if box else "box none")
    return (f"{checkpoint['branch']} {checkpoint['id']}  placed {checkpoint['placed']}  "
            f"replaced {checkpoint['replaced']}  {where}")


def _palette_line(palette):
    """The checkpoint's most placed block ids ({block id: count}), without the minecraft: namespace."""
    ranked = sorted(palette.items(), key=lambda item: (-item[1], item[0]))
    line = "palette  " + "  ".join(f"{id.removeprefix('minecraft:')} {count}"
                                   for id, count in ranked[:PALETTE_SIZE])
    if len(ranked) > PALETTE_SIZE:
        line += f"  +{len(ranked) - PALETTE_SIZE} more"
    return line
