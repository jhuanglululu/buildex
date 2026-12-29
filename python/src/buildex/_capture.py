"""`buildex capture`: named, frozen captures in `.buildex/`.

    sections/<first 2 hex>/<hash>   section bytes (or a capture's entities JSON), by hash
    captures/<name>.json            the manifest: the plugin's capture result plus `name`

A stored file is deleted when no manifest lists its hash. Store changes hold
`.buildex/store.lock`, so captures from parallel commands in one directory do not prune each
other's new sections."""
import fcntl
import json
import os
import re
import sys
from contextlib import contextmanager
from pathlib import Path

from . import _config, _section
from ._communication import resolve_box
from ._history import _session, _time
from ._worktree import _box, _columns, _count, _is_pattern, _nothing_named, _select
from .errors import BuildexError

NAME = re.compile(r"[a-z0-9][a-z0-9_-]{0,63}")
HASH = re.compile(r"[0-9a-f]{32}")
RESERVED = ("list", "remove")
MAX_HAVE = 20_000


def check_name(name):
    if not NAME.fullmatch(name) or name in RESERVED:
        raise BuildexError(f"Invalid capture name {name!r}: use 1 to 64 of a-z, 0-9, _ and -, "
                           f"starting with a letter or digit, and not {' or '.join(RESERVED)}.")
    return name


def capture(name, box, branch, region=None):
    """Capture the box, or the named region's box, of a branch under name."""
    check_name(name)
    config = _config.require_world(_config.read())

    def download(client):
        nonlocal box
        box = resolve_box(client, box, region, branch)
        return _download(client, config["world"], name, branch, box)

    with _locked():
        try:
            manifest, new = _session(download)
        finally:
            # Frees what a replaced capture alone listed, or what a failed one downloaded.
            _prune()
    size = "x".join(str(box[i + 3] - box[i] + 1) for i in range(3))
    print(f"{name}  {manifest['branch']}  {size}  "
          f"{_count(len(manifest['sections']), 'section')} ({new} new)")
    return 0


def _download(client, world, name, branch, box):
    """Fetch the capture and store its frames; returns (manifest, section files downloaded).
    The manifest is written last, so a failure leaves any existing capture of the name."""
    result, frames = client.capture(branch, box, _have(world, box))
    sections = {entry["hash"] for entry in result.get("sections", [])}
    entities = result.get("entities")
    for hash in sections | ({entities} if entities else set()):
        if not isinstance(hash, str) or not HASH.fullmatch(hash):
            raise BuildexError(f"The capture lists hash {hash!r}; expected 32 lowercase hex digits")
    new = 0
    for hash, data in frames:
        if hash in sections:
            _section.decode(data)
            new += 1
        elif hash == entities:
            _check_entities(data)
        else:
            raise BuildexError(f"The plugin sent frame {hash}, which the capture does not list")
        _write(_file(hash), data)
    missing = [hash for hash in sections | ({entities} if entities else set())
               if not _file(hash).is_file()]
    if missing:
        raise BuildexError(f"The plugin did not send {len(missing)} of the capture's sections "
                           f"(first {missing[0]}) and they are not stored")
    manifest = {"name": name, **{key: value for key, value in result.items()
                                 if key not in ("sent", "name")}}
    _write(_manifests() / f"{name}.json", json.dumps(manifest, separators=(",", ":")).encode())
    return manifest, new


def list_():
    manifests = sorted(_read_manifests(), key=lambda m: str(m.get("captured_at", "")), reverse=True)
    if not manifests:
        print("no captures")
        return 0
    rows = [[m["name"], m.get("branch", ""), _box(m.get("box")),
             _count(len(m.get("sections", [])), "section"), _time(m.get("captured_at"))]
            for m in manifests]
    for line in _columns(rows):
        print(line)
    return 0


def remove(names, every=False):
    """Remove the named captures (names may be glob patterns), or every capture, then delete
    the sections no remaining capture lists. An unknown name or a pattern that matches
    nothing removes nothing."""
    for name in names:
        if not _is_pattern(name):
            check_name(name)
    with _locked():
        manifests = sorted(_read_manifests(), key=lambda m: m["name"])
        if every:
            targets = manifests
            if not targets:
                print("no captures")
                return 0
        else:
            targets, missing = _select(manifests, names, lambda m: m["name"])
            if missing:
                known = ", ".join(m["name"] for m in manifests) or "none"
                print(f"error: {_nothing_named(missing, 'capture')}; captures: {known}.",
                      file=sys.stderr)
                print("nothing removed", file=sys.stderr)
                return 1
        for manifest in targets:
            (_manifests() / f"{manifest['name']}.json").unlink()
            print(f"{manifest['name']} removed")
        freed = _prune()
    print(f"{_count(freed, 'section')} freed")
    return 0


# Store -------------------------------------------------------------------------------------

def _sections():
    return _config.store() / "sections"


def _manifests():
    return _config.store() / "captures"


def _file(hash):
    return _sections() / hash[:2] / hash


@contextmanager
def _locked():
    _config.store().mkdir(parents=True, exist_ok=True)
    with open(_config.store() / "store.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)


def _write(path, data):
    """Write under a temporary name in the same folder, then move into place."""
    path.parent.mkdir(parents=True, exist_ok=True)
    partial = path.with_name(f"{path.name}.partial-{os.getpid()}")
    with open(partial, "wb") as file:
        file.write(data)
    os.replace(partial, path)


def _read_manifests():
    folder = _manifests()
    if not folder.is_dir():
        return []
    manifests = []
    for path in folder.glob("*.json"):
        try:
            manifest = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as error:
            raise BuildexError(f"Capture manifest {path} cannot be read ({error}); "
                               f"remove it or capture that name again") from None
        manifest.setdefault("name", path.stem)
        manifests.append(manifest)
    return manifests


def _have(world, box):
    """Stored hashes that manifests of this world list at section positions the box touches,
    then their entities hashes, at most MAX_HAVE."""
    low = [n >> 4 for n in box[:3]]
    high = [n >> 4 for n in box[3:]]
    sections, entities = [], []
    seen = set()
    for manifest in _read_manifests():
        if manifest.get("world") != world:
            continue
        for entry in manifest.get("sections", []):
            hash = entry["hash"]
            if hash not in seen and all(lo <= n <= hi for n, lo, hi in zip(entry["at"], low, high)):
                seen.add(hash)
                sections.append(hash)
        if manifest.get("entities"):
            entities.append(manifest["entities"])
    have = [hash for hash in dict.fromkeys(sections + entities)
            if isinstance(hash, str) and HASH.fullmatch(hash) and _file(hash).is_file()]
    return have[:MAX_HAVE]


def _prune():
    """Delete stored files no manifest lists, and leftover partial files; returns how many
    section and entities files were deleted."""
    listed = set()
    for manifest in _read_manifests():
        listed.update(entry["hash"] for entry in manifest.get("sections", []))
        if manifest.get("entities"):
            listed.add(manifest["entities"])
    freed = 0
    folder = _sections()
    if not folder.is_dir():
        return 0
    for path in folder.glob("*/*"):
        if ".partial-" in path.name:
            path.unlink(missing_ok=True)
        elif path.name not in listed:
            path.unlink(missing_ok=True)
            freed += 1
    for sub in folder.iterdir():
        if sub.is_dir() and not any(sub.iterdir()):
            sub.rmdir()
    return freed


def _check_entities(data):
    try:
        records = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as error:
        raise BuildexError(f"The capture's entities frame is not UTF-8 JSON ({error})") from None
    if not isinstance(records, list):
        raise BuildexError("The capture's entities frame is not a JSON array")
