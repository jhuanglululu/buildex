"""`buildex publish`: a branch as a map that a game server on simc loads.

    OUTPUT/world.simc      the blocks, by name and properties, in simc's save format
    OUTPUT/regions.json    {world, branch, published, regions}: the places game code looks up"""
import json
import os
from datetime import datetime, timezone
from pathlib import Path

from ._history import _session
from ._worktree import _count
from .errors import BuildexError, PluginError


def publish(output, branch):
    folder = Path(output)
    if folder.exists() and not folder.is_dir():
        raise BuildexError(f"{output} is a file; publish writes a folder. Name another one.")
    try:
        result, blocks = _session(lambda client: client.publish(branch))
    except PluginError as error:
        if error.code != "unknown_op":
            raise
        raise BuildexError("This server cannot publish maps; only a current simc server of "
                           "Buildex can (`buildex connect` then prints a plugin version ending "
                           "in -simc).") from None
    regions = {"world": result["world"], "branch": result["branch"],
               "published": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
               "regions": result["regions"]}
    text = json.dumps(regions, indent=2, ensure_ascii=False) + "\n"
    try:
        _replace(folder, {"world.simc": blocks, "regions.json": text.encode()})
    except OSError as error:
        raise BuildexError(f"Cannot write to {output}: {error}") from None
    print(f"{result['branch']}  {_count(result['chunks'], 'chunk')}  "
          f"{_count(len(result['regions']), 'region')}  {output}")
    return 0


def _replace(folder, files):
    """Write every file under a temporary name first, so a full disk changes none of them."""
    folder.mkdir(parents=True, exist_ok=True)
    partials = {folder / name: folder / f".{name}.partial-{os.getpid()}" for name in files}
    try:
        for path, partial in partials.items():
            partial.write_bytes(files[path.name])
        for path, partial in partials.items():
            os.replace(partial, path)
    finally:
        for partial in partials.values():
            partial.unlink(missing_ok=True)
