"""`buildex run`: execute a script against the plugin, commit its placements as one checkpoint and
save its regions."""
import os
import runpy
import sys
import traceback

from . import _config, _core
from ._client import Client
from .errors import BuildexError

PALETTE_SIZE = 8


def run(script, origin, branch="main", script_args=(), preview=False, no_regions=False):
    """Run a script, commit its placements and save its regions; returns the process exit status.

    With preview the placements are counted and not committed. With no_regions the regions the
    script saves are dropped; the ones its last run saved are removed all the same.

    Prints the checkpoint, the palette and the regions on success. When the script raises,
    nothing is committed or saved and the traceback goes to stderr."""
    script = os.path.abspath(script)
    if not os.path.isfile(script):
        print(f"error: script not found: {script}", file=sys.stderr)
        return 2
    config = _config.require_world(_config.read())
    try:
        with Client(config["url"], config["token"]) as client:
            return _session(client, config["world"], script, origin, branch, script_args,
                            preview, no_regions)
    finally:
        _core.finish()


def print_checkpoint(checkpoint, branch):
    """The checkpoint and palette lines, or one line when the commit changed no cell and the
    plugin made no checkpoint (checkpoint is None)."""
    if checkpoint is None:
        # Every placement matched the branch already.
        print(f"{branch}  nothing changed")
        return
    print(_checkpoint_line(checkpoint))
    print(_palette_line(checkpoint.get("palette") or {}))


def _session(client, world, script, origin, branch, script_args, preview, no_regions):
    hello = client.hello(world)
    catalog = client.catalog(_config.store())
    _core.start(client, branch, origin, hello["world"], catalog.get("blocks", []),
                catalog.get("banner_patterns"))
    _core.minecraft_version = hello.get("minecraft_version")
    _merge_face_colors(_core.minecraft_version)
    _core.named_regions = client.region_list()
    _core.script_name = os.path.basename(script)
    _core.regions_off = no_regions
    status = _execute(script, script_args)
    if status != 0:
        return status
    changes = _core.changes()
    placed = len(changes["cells"])
    if not placed:
        print(f"{branch}  preview  nothing placed" if preview else f"{branch}  nothing placed")
    elif preview:
        print(f"{branch}  preview  {placed} placement{'' if placed == 1 else 's'} not committed")
    else:
        checkpoint = client.commit(branch, "run", _core.script_name, origin, changes["states"],
                                   changes["cells"], changes["reads"], changes["data"])
        # Printed before the regions are sent, so the output is right if that fails.
        print_checkpoint(checkpoint, branch)
    sys.stdout.flush()
    try:
        _save_regions(client, branch)
    except BuildexError:
        if placed and not preview:
            print("the commit succeeded, so the blocks are placed, but the regions were not saved:",
                  file=sys.stderr)
        raise
    return 0


def _save_regions(client, branch):
    """Replace the regions the script saved on the branch by this run's, and print the counts
    when there is anything to tell."""
    regions = [] if _core.regions_off else list(_core.saved_regions.values())
    result = client.region_save_script(_core.script_name, branch, regions)
    removed = len(result.get("removed", []))
    if _core.saved_regions or removed:
        print(f"regions  {len(result.get('saved', []))} saved"
              + ("  (--no-regions)" if _core.regions_off else "")
              + (f"  {removed} removed" if removed else ""))


def _merge_face_colors(version):
    """Adds `faces` from the assets' face-colors.json for the server's version to the catalog
    entries, for `catalog.query(color=...)`. Without the file the entries stay as they are."""
    from . import _assets
    try:
        faces = _assets.face_colors(version) if isinstance(version, str) else None
    except BuildexError:
        faces = None
    for id, entry in _core.catalog["blocks"].items() if faces else ():
        # A custom block has the faces of what it looks like.
        look = entry.get("looks_like", {}).get(entry["default_state"], id)
        found = faces.get(look.split("[", 1)[0])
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
