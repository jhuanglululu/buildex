"""`buildex assets extract` against a small jar built here."""
import hashlib
import json
import zipfile

import pytest

from buildex.cli import main

KEPT = ["assets/minecraft/blockstates/stone.json", "assets/minecraft/models/block/stone.json",
        "assets/minecraft/textures/block/stone.png",
        "assets/minecraft/textures/block/water_still.png.mcmeta",
        "assets/minecraft/textures/gui/sprites/map/player.png",
        "data/minecraft/worldgen/biome/plains.json", "data/minecraft/tags/block/walls.json"]
LEFT_OUT = ["net/minecraft/Main.class", "assets/minecraft/sounds.json",
            "assets/minecraft/textures/gui/title/minecraft.png",
            "assets/minecraft/shaders/core/terrain.vsh", "assets/minecraft/lang/en_us.txt",
            "data/minecraft/recipe/stone.json"]


def _jar(path, version="26.4.1"):
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as jar:
        jar.writestr("version.json", json.dumps({"id": version}))
        for name in KEPT + LEFT_OUT:
            jar.writestr(name, name)
    return path


def _assets(home):
    return home / "Library" / "Application Support" / "buildex" / "assets" / "26.4.1"


def test_extract_keeps_the_renderer_layout(home, tmp_path, capsys):
    jar = _jar(tmp_path / "client.jar")
    folder = _assets(home)
    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    lines = capsys.readouterr().out.splitlines()
    assert lines[0] == f"assets 26.4.1 extracted  7 files  {folder}"
    assert lines[1].startswith("face colors not computed: buildex-render was not found")
    files = sorted(str(path.relative_to(folder)) for path in folder.rglob("*") if path.is_file())
    assert files == sorted(KEPT + ["manifest.json"])
    assert (folder / KEPT[0]).read_text() == KEPT[0]
    assert json.loads((folder / "manifest.json").read_text()) == {
        "version": "26.4.1", "sha256": hashlib.sha256(jar.read_bytes()).hexdigest(), "files": 7,
        "extraction_version": 11}

    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    assert capsys.readouterr().out.startswith("assets 26.4.1 already extracted  7 files")
    (folder / KEPT[0]).unlink()                         # incomplete: extracted again
    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    assert capsys.readouterr().out.startswith("assets 26.4.1 extracted")
    assert main(["assets", "extract", "--jar", str(jar), "--force"]) == 0
    assert capsys.readouterr().out.startswith("assets 26.4.1 extracted")


def test_extract_finds_the_jar_of_the_connected_version(plugin, home, capsys):
    assert main(["assets", "extract"]) == 1
    err = capsys.readouterr().err
    assert "No Minecraft 26.4.1 client jar found" in err and "--jar" in err
    assert str(home / ".gradle" / "caches" / "fabric-loom" / "26.4.1" / "minecraft-client.jar") in err

    _jar(home / "Library" / "Application Support" / "minecraft" / "versions" / "26.4.1" / "26.4.1.jar")
    assert main(["assets", "extract"]) == 0
    assert capsys.readouterr().out.startswith("assets 26.4.1 extracted  7 files")


def test_extract_finds_a_modrinth_jar_whose_version_json_matches(home, capsys):
    support = home / "Library" / "Application Support"
    # The newest loader folder holds a jar of another version; it is skipped.
    _jar(support / "ModrinthApp" / "meta" / "versions" / "26.4.1-0.20.1" / "26.4.1-0.20.1.jar", "26.2")
    found = _jar(support / "com.modrinth.theseus" / "meta" / "versions" / "26.4.1-0.19.5"
                 / "26.4.1-0.19.5.jar")
    assert main(["assets", "extract", "--version", "26.4.1"]) == 0
    assert capsys.readouterr().out.startswith("assets 26.4.1 extracted  7 files")
    manifest = json.loads((_assets(home) / "manifest.json").read_text())
    assert manifest["sha256"] == hashlib.sha256(found.read_bytes()).hexdigest()

    found.unlink()
    assert main(["assets", "extract", "--version", "26.4.1", "--force"]) == 1
    err = capsys.readouterr().err
    assert "No Minecraft 26.4.1 client jar found" in err
    assert "26.4.1-0.20.1.jar is Minecraft 26.2" in err


RENDERER = """#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open(os.environ["STAND_IN_LOG"], "a") as log:
    log.write(json.dumps(args) + "\\n")
status = int(os.environ.get("STAND_IN_STATUS", "0"))
if status == 0:
    with open(args[args.index("--out") + 1], "w") as out:
        json.dump({"version": 1, "minecraft_version": "26.4.1",
                   "blocks": {"minecraft:stone": {"all": {"color": [126, 126, 126], "variation": 0.04}}}}, out)
sys.exit(status)
"""


@pytest.fixture
def face_renderer(home, tmp_path, monkeypatch):
    """A stand-in renderer that writes a face-colors.json, or exits with STAND_IN_STATUS;
    returns the file its argument lists are logged to."""
    script = tmp_path / "stand-in"
    script.write_text(RENDERER)
    script.chmod(0o755)
    log = tmp_path / "stand-in.log"
    monkeypatch.setenv("BUILDEX_RENDER", str(script))
    monkeypatch.setenv("STAND_IN_LOG", str(log))
    return log


def test_extract_has_the_renderer_compute_face_colors_when_they_are_missing(
        home, tmp_path, monkeypatch, face_renderer, capsys):
    jar = _jar(tmp_path / "client.jar")
    folder = _assets(home)
    monkeypatch.setenv("STAND_IN_STATUS", "2")          # a renderer without face-colors
    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    out = capsys.readouterr().out.splitlines()
    assert out[1].startswith("face colors not computed: ") and "too old" in out[1]
    assert len(out) == 2 and not (folder / "face-colors.json").exists()

    monkeypatch.setenv("STAND_IN_STATUS", "0")
    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    assert capsys.readouterr().out.splitlines()[1] == (
        f"face colors 26.4.1 computed  {folder / 'face-colors.json'}")
    assert json.loads(face_renderer.read_text().splitlines()[-1]) == [
        "face-colors", "--assets", str(folder), "--out", str(folder / "face-colors.json")]
    # The assets stay complete with the file beside them, and a current file is not made again.
    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    assert capsys.readouterr().out.startswith("assets 26.4.1 already extracted  7 files")
    assert len(face_renderer.read_text().splitlines()) == 2

    # A file for another Minecraft version is made again.
    (folder / "face-colors.json").write_text(json.dumps({"version": 1, "minecraft_version": "26.2",
                                                         "blocks": {}}))
    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    assert len(face_renderer.read_text().splitlines()) == 3
    assert json.loads((folder / "face-colors.json").read_text())["minecraft_version"] == "26.4.1"
