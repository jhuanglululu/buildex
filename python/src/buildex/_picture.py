"""`buildex picture`: render captures with the `buildex-render` executable."""
import json
import os
import shutil
import subprocess
from pathlib import Path

from . import _assets, _capture, _config
from .errors import BuildexError

VIEWS = ("top", "north", "south", "east", "west", "iso-ne", "iso-nw", "iso-se", "iso-sw")
BUILD_HINT = "Build it with `swift build -c release` in renderer/, or set BUILDEX_RENDER to its path."


def picture(captures, views=None, eye=None, look_at=None, fov=None, width=None, height=None):
    """Render each capture; prints the written picture paths relative to the current directory.
    Returns the renderer's exit status."""
    if views is not None:
        views = _views(views)
    manifests = [_manifest(name) for name in captures]
    versions = {manifest.get("minecraft_version") for _, manifest in manifests}
    if len(versions) > 1:
        raise BuildexError(f"The captures are of different Minecraft versions "
                           f"({', '.join(sorted(map(str, versions)))}); picture them separately.")
    version = versions.pop()
    assets = _assets.directory(str(version))
    if not _assets.complete(assets):
        raise BuildexError(f"No complete Minecraft {version} assets at {assets}. "
                           f"Run `buildex assets extract`.")
    command = [_renderer(), "--assets", str(assets), "--sections", str(_config.store() / "sections"),
               "--out", str(_config.store() / "pictures")]
    if width is not None:
        command += ["--width", str(width)]
    if height is not None:
        command += ["--height", str(height)]
    if views is not None:
        command += ["--views", ",".join(views)]
    else:
        command += ["--eye", *eye, "--look-at", *look_at]
        if fov is not None:
            command += ["--fov", fov]
    command += [str(path) for path, _ in manifests]
    # stderr goes straight to ours; stdout holds the written paths.
    finished = subprocess.run(command, stdout=subprocess.PIPE, text=True)
    for line in finished.stdout.splitlines():
        if line.strip():
            print(os.path.relpath(line.strip()))
    return finished.returncode


def _views(text):
    views = [view.strip() for view in text.split(",") if view.strip()]
    wrong = [view for view in views if view not in VIEWS]
    if wrong or not views:
        raise BuildexError(f"Unknown view {', '.join(map(repr, wrong)) or repr(text)}; "
                           f"views: {' '.join(VIEWS)} (comma separated)")
    return views


def _manifest(name):
    path = _config.store() / "captures" / f"{name}.json"
    if not _capture.NAME.fullmatch(name) or not path.is_file():
        known = ", ".join(sorted(m["name"] for m in _capture._read_manifests())) or "none"
        raise BuildexError(f"No capture is named {name!r}; captures: {known}.")
    try:
        return path.resolve(), json.loads(path.read_text(encoding="utf-8"))
    except ValueError as error:
        raise BuildexError(f"Capture manifest {path} cannot be read ({error})") from None


def _renderer():
    """BUILDEX_RENDER, then buildex-render on PATH, then a build in this checkout's renderer/."""
    configured = os.environ.get("BUILDEX_RENDER")
    if configured:
        if not (os.path.isfile(configured) and os.access(configured, os.X_OK)):
            raise BuildexError(f"BUILDEX_RENDER is {configured!r}, which is not an executable "
                               f"file. {BUILD_HINT}")
        return configured
    on_path = shutil.which("buildex-render")
    if on_path:
        return on_path
    checkout = Path(__file__).resolve().parents[3] / "renderer" / ".build"
    builds = [checkout / "release" / "buildex-render", checkout / "debug" / "buildex-render"]
    for build in builds:
        if build.is_file() and os.access(build, os.X_OK):
            return str(build)
    looked = "\n  ".join(["$BUILDEX_RENDER (not set)", "buildex-render on PATH", *map(str, builds)])
    raise BuildexError(f"Cannot find buildex-render. Looked at:\n  {looked}\n{BUILD_HINT}")
