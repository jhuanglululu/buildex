"""`buildex picture` against a stand-in renderer given through BUILDEX_RENDER."""
import json
import sys

import pytest

from buildex.cli import main

BOX = ["--box", "0", "64", "0", "3", "65", "3"]
STAND_IN = f"""#!{sys.executable}
import json, os, sys
args = sys.argv[1:]
with open(os.environ["STAND_IN_LOG"], "a") as log:
    log.write(json.dumps(args) + "\\n")
if args[0] == "skins":
    if os.environ.get("STAND_IN_OLD"):
        # What a renderer without the skins command answers.
        print("buildex-render: --assets is required.", file=sys.stderr)
        sys.exit(2)
    print(os.environ.get("STAND_IN_SKINS", ""), end="")
    sys.exit(0)
if args[0] == "--list":
    print("ids:\\n  blocks")
    sys.exit(0)
out = args[args.index("--out") + 1]
print(out + "/before-top.png")
print(out + "/before-iso-ne.png")
print(os.environ.get("STAND_IN_ERROR", ""), file=sys.stderr, end="")
sys.exit(int(os.environ.get("STAND_IN_STATUS", "0")))
"""


@pytest.fixture
def renderer(plugin, home, tmp_path, monkeypatch):
    """A capture named `before`, complete 26.4.1 assets, and the stand-in renderer; returns the
    file its argument lists are logged to and the assets folder."""
    assert main(["capture", "before", *BOX]) == 0
    assets = home / "Library" / "Application Support" / "buildex" / "assets" / "26.4.1"
    (assets / "assets").mkdir(parents=True)
    (assets / "assets" / "pack.png").write_bytes(b"png")
    (assets / "manifest.json").write_text(json.dumps(
        {"version": "26.4.1", "sha256": "0" * 64, "files": 1, "extraction_version": 11}))
    script = tmp_path / "stand-in"
    script.write_text(STAND_IN)
    script.chmod(0o755)
    log = tmp_path / "stand-in.log"
    monkeypatch.setenv("BUILDEX_RENDER", str(script))
    monkeypatch.setenv("STAND_IN_LOG", str(log))
    return log, assets


def _calls(log):
    return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []


@pytest.mark.parametrize("pose, passed", [
    (["--views", "top,iso-ne", "--width", "800"], ["--width", "800", "--views", "top,iso-ne"]),
    (["--views", "top", "--time", "sunset"], ["--time", "sunset", "--views", "top"]),
    (["--views", "top", "--time", "018000"], ["--time", "18000", "--views", "top"]),
    (["--views", "top", "--show", "default,-mobs,cat"],
     ["--show", "default,-mobs,cat", "--views", "top"]),
    (["--eye", "1", "-2", "3.5", "--look-at", "0", "64", "0", "--fov", "50"],
     ["--eye", "1", "-2", "3.5", "--look-at", "0", "64", "0", "--fov", "50"]),
])
def test_picture_runs_the_renderer_and_prints_relative_paths(renderer, tmp_path, capsys, pose, passed):
    log, assets = renderer
    capsys.readouterr()
    assert main(["picture", "before", *pose]) == 0
    store = tmp_path.resolve() / ".buildex"
    manifest = str(store / "captures" / "before.json")
    assert _calls(log) == [
        ["skins", "--sections", str(store / "sections"), manifest],
        ["--assets", str(assets), "--sections", str(store / "sections"), "--out",
         str(store / "pictures"), "--skins", str(store / "skins"), *passed, manifest]]
    assert capsys.readouterr().out.splitlines() == [".buildex/pictures/before-top.png",
                                                    ".buildex/pictures/before-iso-ne.png"]


def test_list_prints_the_renderers_list_without_a_capture(renderer, capfd):
    log, _ = renderer
    capfd.readouterr()
    assert main(["picture", "--list"]) == 0
    assert _calls(log) == [["--list"]]
    assert capfd.readouterr().out == "ids:\n  blocks\n"


def test_out_writes_the_pictures_to_another_folder(renderer, tmp_path, capsys):
    log, _ = renderer
    capsys.readouterr()
    assert main(["picture", "before", "--views", "top", "--out", "shots"]) == 0
    passed = _calls(log)[-1]
    assert passed[passed.index("--out") + 1] == str(tmp_path.resolve() / "shots")
    assert capsys.readouterr().out.splitlines() == ["shots/before-top.png",
                                                    "shots/before-iso-ne.png"]


def test_renderer_failure_passes_its_stderr_and_status(renderer, capfd, monkeypatch):
    monkeypatch.setenv("STAND_IN_STATUS", "2")
    monkeypatch.setenv("STAND_IN_ERROR", "bad view\n")
    assert main(["picture", "before", "--views", "top"]) == 2
    assert "bad view" in capfd.readouterr().err     # the renderer writes to our stderr itself


@pytest.mark.parametrize("argv, change, message", [
    (["picture", "after", "--views", "top"], None, "No capture is named 'after'; captures: before."),
    (["picture", "before", "--views", "top,diagonal"], None, "Unknown view 'diagonal'"),
    (["picture", "before", "--views", "top", "--time", "dusk"], None, "Unknown time 'dusk'"),
    (["picture", "before", "--views", "top", "--time", "24000"], None, "Unknown time '24000'"),
    (["picture", "before", "--views", "top"], "renderer", "swift build -c release"),
    (["picture", "before", "--views", "top"], "assets", "Run `buildex assets extract`"),
])
def test_picture_refuses_before_launching(renderer, capsys, monkeypatch, argv, change, message):
    log, assets = renderer
    if change == "renderer":
        monkeypatch.setenv("BUILDEX_RENDER", str(log.parent / "missing-renderer"))
    elif change == "assets":
        (assets / "manifest.json").unlink()
    capsys.readouterr()
    assert main(argv) == 1
    assert message in capsys.readouterr().err
    assert _calls(log) == []


@pytest.mark.parametrize("yaw, pitch, expected", [
    ("0", "0", (10, 64, -4)),               # south, +z
    ("90", "0", (9, 64, -5)),               # west, -x
    ("180", "0", (10, 64, -6)),             # north, -z
    ("-90", "0", (11, 64, -5)),             # east, +x
    ("0", "90", (10, 63, -5)),              # straight down
    ("0", "-90", (10, 65, -5)),             # straight up
])
def test_yaw_and_pitch_become_a_look_at_point(renderer, capsys, yaw, pitch, expected):
    log, _ = renderer
    assert main(["picture", "before", "--eye", "10", "64", "-5", "--yaw", yaw, "--pitch", pitch,
                 "--no-skins"]) == 0
    [call] = _calls(log)                                # --no-skins: no skins command
    assert call[call.index("--eye") + 1:][:3] == ["10", "64", "-5"]
    look_at = [float(n) for n in call[call.index("--look-at") + 1:][:3]]
    assert look_at == pytest.approx(expected, abs=0.01)
    if pitch != "0":
        # Straight up or down is drawn just short of vertical, still turned toward the yaw.
        assert look_at[2] > -5


def test_picture_refuses_a_yaw_without_pitch_or_with_look_at(renderer, capsys):
    with pytest.raises(SystemExit):
        main(["picture", "before", "--eye", "0", "64", "0", "--yaw", "90"])
    with pytest.raises(SystemExit):
        main(["picture", "before", "--eye", "0", "64", "0", "--yaw", "0", "--pitch", "0",
              "--look-at", "1", "64", "0"])
    assert "--eye needs either --look-at X Y Z or --yaw DEG --pitch DEG" in capsys.readouterr().err


def test_an_older_renderer_renders_without_skins(renderer, capsys, monkeypatch):
    log, _ = renderer
    monkeypatch.setenv("STAND_IN_OLD", "1")
    assert main(["picture", "before", "--views", "top"]) == 0
    assert "swift build -c release" in capsys.readouterr().err
    assert "--skins" not in _calls(log)[-1]


PNG = b"\x89PNG\r\n\x1a\n" + b"skin"


class _Response:
    def __init__(self, url, body):
        self.url, self.body = url, body

    def geturl(self):
        return self.url

    def read(self, size):
        return self.body[:size]

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def test_skins_are_fetched_only_from_the_texture_host(renderer, tmp_path, capsys, monkeypatch):
    from buildex import _skins
    log, _ = renderer
    good = "https://textures.minecraft.net/texture/"
    monkeypatch.setenv("STAND_IN_SKINS", "\n".join([
        good + "abc123",
        "http://textures.minecraft.net/texture/abc123",       # the same skin again
        "http://textures.minecraft.net/texture/f00d",          # fetched over https
        good + "0000",                                         # already stored
        good + "def456",                                       # redirected elsewhere
        good + "b16",                                          # over 1 MiB
        good + "0bad",                                         # not a PNG
        good + "dead",                                         # the download fails
        "https://evil.example/texture/aa",
        "https://textures.minecraft.net.evil.example/texture/aa",
        "https://textures.minecraft.net@evil.example/texture/aa",
        "https://textures.minecraft.net:8443/texture/aa",
        good + "../../config",
        good + "xyz",
        "file:///etc/passwd",
    ]))
    skins = tmp_path / ".buildex" / "skins"
    skins.mkdir(parents=True)
    (skins / "0000.png").write_bytes(PNG)
    bodies = {"abc123": PNG, "f00d": PNG, "def456": PNG,
              "b16": PNG + b"\0" * (1 << 20), "0bad": b"GIF89a"}
    fetched = []

    def stand_in_open(url):
        fetched.append(url)
        hex = url.rsplit("/", 1)[1]
        if hex == "dead":
            raise OSError("timed out")
        final = "https://evil.example/skin.png" if hex == "def456" else url
        return _Response(final, bodies[hex])

    monkeypatch.setattr(_skins, "_open", stand_in_open)
    capsys.readouterr()
    assert main(["picture", "before", "--views", "top"]) == 0
    assert fetched == [good + hex for hex in ("abc123", "f00d", "def456", "b16", "0bad", "dead")]
    assert sorted(path.name for path in skins.iterdir()) == ["0000.png", "abc123.png", "f00d.png"]
    assert (skins / "abc123.png").read_bytes() == PNG
    warnings = capsys.readouterr().err.splitlines()
    assert len(warnings) == 11 and all(line.startswith("warning: ") for line in warnings)
    assert sum("Skipping skin URL" in line for line in warnings) == 7
    for hex, reason in (("def456", "redirected to https://evil.example/skin.png"),
                        ("b16", "larger than 1048576 bytes"), ("0bad", "not a PNG file"),
                        ("dead", "timed out")):
        assert f"warning: Skin {hex} not downloaded ({reason}); that player gets the default skin." in warnings
    assert "--skins" in _calls(log)[-1]                  # the picture is still rendered
