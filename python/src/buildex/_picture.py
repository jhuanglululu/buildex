"""`buildex picture`: render captures with the `buildex-render` executable."""
import json
import math
import os
import shutil
import subprocess
from pathlib import Path

from . import _assets, _capture, _config, _skins
from .errors import BuildexError

VIEWS = ("top", "north", "south", "east", "west", "iso-ne", "iso-nw", "iso-se", "iso-sw")
BUILD_HINT = "Build it with `swift build -c release` in renderer/, or set BUILDEX_RENDER to its path."
# The renderer's look-at camera keeps +y up, which is undefined looking straight up or down.
# Steeper pitches are drawn at this one, so the yaw still turns the picture as it does in game.
STEEPEST_PITCH = 89.9
TIMES = ("sunrise", "day", "noon", "sunset", "night", "midnight")


def picture(captures, views=None, eye=None, look_at=None, fov=None, width=None, height=None,
            skins=True, out=None, time=None, show=None, cut=None):
    """Render each capture into out (default .buildex/pictures/); prints the written picture
    paths relative to the current directory. Returns the renderer's exit status. With skins,
    the player skins the captures need are downloaded first. time is a name in TIMES or ticks
    0 to 23999; the renderer's default is noon. show is the renderer's --show list, passed
    unchecked: the renderer owns the ids and sets (see list_shown), and cut its --cut list. views
    may name the views of `buildex view` beside the built-in ones."""
    if time is not None:
        time = _time(time)
    if views is not None:
        views, poses = _views(views)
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
    renderer = _renderer()
    sections = _config.store() / "sections"
    out = Path(out).resolve() if out is not None else _config.store() / "pictures"
    command = [renderer, "--assets", str(assets), "--sections", str(sections), "--out", str(out)]
    if skins:
        folder = _skins.prepare(renderer, sections, [path for path, _ in manifests])
        if folder is not None:
            command += ["--skins", str(folder)]
    if width is not None:
        command += ["--width", str(width)]
    if height is not None:
        command += ["--height", str(height)]
    if time is not None:
        command += ["--time", time]
    if show is not None:
        command += ["--show", show]
    if cut is not None:
        command += ["--cut", cut]
    if views is not None:
        if views:
            command += ["--views", ",".join(views)]
        for name, view in poses:
            command += ["--pose", name, *map(_decimal, view["eye"]),
                        *look_at_point(view["eye"], view["yaw"], view["pitch"]),
                        _decimal(view["fov"])]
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


def list_shown():
    """Print the renderer's --list: every id --show takes and every set with what it holds.
    Returns the renderer's exit status."""
    return subprocess.run([_renderer(), "--list"]).returncode


def look_at_point(eye, yaw, pitch):
    """A point one block from eye in the direction of Minecraft yaw and pitch (degrees): yaw 0
    looks toward +z, 90 toward -x; positive pitch looks down. Returned as text for the renderer."""
    pitch = float(pitch)
    if not -90 <= pitch <= 90:
        raise BuildexError(f"--pitch must be between -90 and 90, got {pitch:g}")
    yaw = math.radians(float(yaw))
    pitch = math.radians(max(-STEEPEST_PITCH, min(STEEPEST_PITCH, pitch)))
    direction = (-math.sin(yaw) * math.cos(pitch), -math.sin(pitch), math.cos(yaw) * math.cos(pitch))
    return [_decimal(float(e) + d) for e, d in zip(eye, direction)]


def _decimal(value):
    """Fixed-point text with at most six decimals; -0 prints as 0."""
    return f"{round(value, 6) + 0.0:.6f}".rstrip("0").rstrip(".")


def _time(text):
    if text not in TIMES and not (text.isascii() and text.isdigit() and int(text) < 24000):
        raise BuildexError(f"Unknown time {text!r}; times: {' '.join(TIMES)}, or ticks 0 to 23999")
    return text if text in TIMES else str(int(text))


def _views(text):
    """The built-in views and the (name, view) of the project's own in a comma-separated list."""
    from ._views import read
    own = read()
    names = list(dict.fromkeys(view.strip() for view in text.split(",") if view.strip()))
    wrong = [name for name in names if name not in VIEWS and name not in own]
    if wrong or not names:
        raise BuildexError(f"Unknown view {', '.join(map(repr, wrong)) or repr(text)}; "
                           f"views: {' '.join([*VIEWS, *sorted(own)])} (comma separated)")
    return [name for name in names if name in VIEWS], [(name, own[name]) for name in names
                                                       if name not in VIEWS]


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
