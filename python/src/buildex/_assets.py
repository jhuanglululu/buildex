"""`buildex assets extract`: copy the vanilla client data the renderer reads out of a client jar.

The folder is `~/Library/Application Support/buildex/assets/<version>/`, in the jar's own layout,
with a `manifest.json` that names the version. Beside them, `face-colors.json` holds the average
colour of every block's faces, which the renderer computes from these assets for
`catalog.query(color=...)`."""
import hashlib
import json
import os
import re
import shutil
import subprocess
import zipfile
from pathlib import Path, PurePosixPath

from .errors import BuildexError

EXTRACTION_VERSION = 11
MAX_ENTRY = 16_777_216
PREFIXES = (
    "assets/minecraft/blockstates/", "assets/minecraft/models/",
    "assets/minecraft/textures/block/", "assets/minecraft/textures/colormap/",
    "assets/minecraft/textures/entity/", "assets/minecraft/textures/environment/",
    "assets/minecraft/textures/item/", "assets/minecraft/textures/painting/", "assets/minecraft/items/",
    "assets/minecraft/textures/misc/", "assets/minecraft/atlases/",
    "assets/minecraft/textures/trims/", "assets/minecraft/textures/palettes/",
    "assets/minecraft/equipment/", "assets/minecraft/lang/",
    "assets/minecraft/textures/map/", "assets/minecraft/textures/gui/sprites/map/",
    "assets/minecraft/textures/font/", "assets/minecraft/font/",
    "assets/minecraft/particles/", "assets/minecraft/textures/particle/",
    "data/minecraft/banner_pattern/", "data/minecraft/decorated_pot_pattern/",
    "data/minecraft/worldgen/biome/", "data/minecraft/painting_variant/",
    "data/minecraft/trim_pattern/", "data/minecraft/trim_material/",
    "data/minecraft/map_decoration_type/", "data/minecraft/tags/block/",
)
SUFFIXES = (".json", ".png", ".mcmeta")
FACE_COLORS = "face-colors.json"
# The face-colors.json format the renderer writes and `buildex run` reads.
FACE_COLORS_VERSION = 1


_VERSION = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]{0,63}")


def check_version(version):
    """The version as a safe single folder name. It comes from a jar, a server or a capture
    file, and is used in paths, so anything that could leave the assets folder is refused."""
    if not isinstance(version, str) or not _VERSION.fullmatch(version) or ".." in version:
        raise BuildexError(f"Minecraft version {version!r} is not usable as a folder name; "
                           f"expected something like 26.4.1")
    return version


def directory(version):
    return Path.home() / "Library" / "Application Support" / "buildex" / "assets" / check_version(version)


def complete(folder):
    """The folder's manifest when this extraction version wrote it and every file it counts is
    present, else None."""
    try:
        manifest = json.loads((folder / "manifest.json").read_text())
    except (OSError, ValueError):
        return None
    if manifest.get("extraction_version") != EXTRACTION_VERSION:
        return None
    files = sum(1 for path in folder.rglob("*")
                if path.is_file() and path.relative_to(folder).as_posix() not in ("manifest.json", FACE_COLORS))
    return manifest if files == manifest.get("files") else None


# Launchers that keep client jars as meta/versions/<version>-<loader version>/<folder>.jar:
# the Modrinth app, under its current and its earlier folder name.
MODRINTH_FOLDERS = ("ModrinthApp", "com.modrinth.theseus")


def jar_candidates(version):
    check_version(version)
    home = Path.home()
    support = home / "Library" / "Application Support"
    candidates = [support / "minecraft" / "versions" / version / f"{version}.jar"]
    for app in MODRINTH_FOLDERS:
        versions = support / app / "meta" / "versions"
        try:
            folders = sorted((path.name for path in versions.iterdir()
                              if path.name == version or path.name.startswith(version + "-")),
                             reverse=True)
        except OSError:
            folders = [version]
        candidates += [versions / name / f"{name}.jar" for name in folders]
    candidates.append(home / ".gradle" / "caches" / "fabric-loom" / version / "minecraft-client.jar")
    return candidates


def find_jar(version):
    """The first candidate jar whose own version.json names this version."""
    candidates = jar_candidates(version)
    rejected = []
    for path in candidates:
        if path.is_file():
            found = jar_version(path)
            if found == version:
                return path
            rejected.append(f"{path} is Minecraft {found}" if found else
                            f"{path} has no readable version.json")
    looked = "\n  ".join(map(str, candidates))
    skipped = "".join(f"\nSkipped: {reason}" for reason in rejected)
    raise BuildexError(f"No Minecraft {version} client jar found. Looked in:\n  {looked}{skipped}\n"
                       f"Pass its path with `buildex assets extract --jar PATH`.")


def jar_version(path):
    """The id in the jar's version.json, or None when it has none."""
    try:
        with zipfile.ZipFile(path) as archive:
            id = json.loads(archive.read("version.json"))["id"]
    except (OSError, KeyError, ValueError, TypeError, zipfile.BadZipFile):
        return None
    return id if isinstance(id, str) else None


def extract(jar, version=None, force=False):
    """Extract from the jar; version, when given, must match the jar's."""
    jar = Path(jar).expanduser()
    if not jar.is_file():
        raise BuildexError(f"Client jar not found: {jar}")
    with open(jar, "rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    try:
        archive = zipfile.ZipFile(jar)
    except zipfile.BadZipFile:
        raise BuildexError(f"{jar} is not a jar (zip) file") from None
    with archive:
        try:
            found = json.loads(archive.read("version.json"))["id"]
        except (KeyError, ValueError):
            raise BuildexError(f"{jar} has no version.json naming its Minecraft version; "
                               f"is it a client jar?") from None
        if version is not None and found != version:
            raise BuildexError(f"{jar} is Minecraft {found}, not {version}")
        target = directory(found)
        manifest = complete(target)
        if manifest and manifest.get("sha256") == digest and not force:
            print(f"assets {found} already extracted  {manifest['files']} files  {target}  "
                  f"(--force extracts again)")
            if face_colors(found) is None:
                make_face_colors(found)
            return 0
        entries = []
        for entry in archive.infolist():
            name = entry.filename
            if not name.startswith(PREFIXES) or not name.endswith(SUFFIXES):
                continue
            if ".." in PurePosixPath(name).parts or entry.file_size > MAX_ENTRY:
                raise BuildexError(f"Refusing jar entry {name!r}: it leaves the folder or is "
                                   f"larger than {MAX_ENTRY} bytes")
            entries.append(entry)
        # Extracted beside the target and swapped in, so a failure keeps the previous folder.
        target.parent.mkdir(parents=True, exist_ok=True)
        partial = target.with_name(f"{found}.partial-{os.getpid()}")
        shutil.rmtree(partial, ignore_errors=True)
        partial.mkdir()
        try:
            for entry in entries:
                path = partial / entry.filename
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(archive.read(entry))
            (partial / "manifest.json").write_text(json.dumps(
                {"version": found, "sha256": digest, "files": len(entries),
                 "extraction_version": EXTRACTION_VERSION}))
            old = target.with_name(f"{found}.old-{os.getpid()}")
            if target.exists():
                target.rename(old)
            partial.rename(target)
            shutil.rmtree(old, ignore_errors=True)
        finally:
            shutil.rmtree(partial, ignore_errors=True)
    print(f"assets {found} extracted  {len(entries)} files  {target}")
    make_face_colors(found)
    return 0


def face_colors(version):
    """{block id: faces} from the version's face-colors.json, or None when it is missing,
    unreadable, or of another format or Minecraft version."""
    try:
        document = json.loads((directory(version) / FACE_COLORS).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if (not isinstance(document, dict) or document.get("version") != FACE_COLORS_VERSION
            or document.get("minecraft_version") != version
            or not isinstance(document.get("blocks"), dict)):
        return None
    return document["blocks"]


def make_face_colors(version):
    """Has the renderer write the version's face-colors.json and prints one line. A missing or
    too old renderer, or one that fails, leaves color search unavailable but is no error."""
    from ._picture import BUILD_HINT, _renderer
    target = directory(version) / FACE_COLORS
    try:
        renderer = _renderer()
    except BuildexError:
        print(f"face colors not computed: buildex-render was not found; color search "
              f"(catalog.query(color=...)) needs the renderer built. {BUILD_HINT}")
        return
    finished = subprocess.run([renderer, "face-colors", "--assets", str(directory(version)),
                               "--out", str(target)], capture_output=True, text=True)
    if finished.returncode == 0 and face_colors(version) is not None:
        print(f"face colors {version} computed  {target}")
    elif finished.returncode == 2:
        print(f"face colors not computed: {renderer} is too old to compute them; color search "
              f"(catalog.query(color=...)) needs the renderer built again. {BUILD_HINT}")
    else:
        reason = (finished.stderr.strip().splitlines() or ["no face-colors.json was written"])[-1]
        print(f"face colors not computed: {reason}; color search (catalog.query(color=...)) "
              f"is unavailable until `buildex assets extract` succeeds in computing them")
