"""`buildex assets extract` against a small jar built here."""
import hashlib
import json
import zipfile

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


def _jar(path, version="26.3"):
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as jar:
        jar.writestr("version.json", json.dumps({"id": version}))
        for name in KEPT + LEFT_OUT:
            jar.writestr(name, name)
    return path


def _assets(home):
    return home / "Library" / "Application Support" / "buildex" / "assets" / "26.3"


def test_extract_keeps_the_renderer_layout(home, tmp_path, capsys):
    jar = _jar(tmp_path / "client.jar")
    folder = _assets(home)
    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    assert capsys.readouterr().out.splitlines() == [f"assets 26.3 extracted  7 files  {folder}"]
    files = sorted(str(path.relative_to(folder)) for path in folder.rglob("*") if path.is_file())
    assert files == sorted(KEPT + ["manifest.json"])
    assert (folder / KEPT[0]).read_text() == KEPT[0]
    assert json.loads((folder / "manifest.json").read_text()) == {
        "version": "26.3", "sha256": hashlib.sha256(jar.read_bytes()).hexdigest(), "files": 7,
        "extraction_version": 10}

    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    assert capsys.readouterr().out.startswith("assets 26.3 already extracted  7 files")
    (folder / KEPT[0]).unlink()                         # incomplete: extracted again
    assert main(["assets", "extract", "--jar", str(jar)]) == 0
    assert capsys.readouterr().out.startswith("assets 26.3 extracted")
    assert main(["assets", "extract", "--jar", str(jar), "--force"]) == 0
    assert capsys.readouterr().out.startswith("assets 26.3 extracted")


def test_extract_finds_the_jar_of_the_connected_version(plugin, home, capsys):
    assert main(["assets", "extract"]) == 1
    err = capsys.readouterr().err
    assert "No Minecraft 26.3 client jar found" in err and "--jar" in err
    assert str(home / ".gradle" / "caches" / "fabric-loom" / "26.3" / "minecraft-client.jar") in err

    _jar(home / "Library" / "Application Support" / "minecraft" / "versions" / "26.3" / "26.3.jar")
    assert main(["assets", "extract"]) == 0
    assert capsys.readouterr().out.startswith("assets 26.3 extracted  7 files")
