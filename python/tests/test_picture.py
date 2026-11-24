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
out = args[args.index("--out") + 1]
print(out + "/before-top.png")
print(out + "/before-iso-ne.png")
print(os.environ.get("STAND_IN_ERROR", ""), file=sys.stderr, end="")
sys.exit(int(os.environ.get("STAND_IN_STATUS", "0")))
"""


@pytest.fixture
def renderer(plugin, home, tmp_path, monkeypatch):
    """A capture named `before`, complete 26.3 assets, and the stand-in renderer; returns the
    file its argument lists are logged to and the assets folder."""
    assert main(["capture", "before", *BOX]) == 0
    assets = home / "Library" / "Application Support" / "buildex" / "assets" / "26.3"
    (assets / "assets").mkdir(parents=True)
    (assets / "assets" / "pack.png").write_bytes(b"png")
    (assets / "manifest.json").write_text(json.dumps(
        {"version": "26.3", "sha256": "0" * 64, "files": 1, "extraction_version": 10}))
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
    (["--eye", "1", "-2", "3.5", "--look-at", "0", "64", "0", "--fov", "50"],
     ["--eye", "1", "-2", "3.5", "--look-at", "0", "64", "0", "--fov", "50"]),
])
def test_picture_runs_the_renderer_and_prints_relative_paths(renderer, tmp_path, capsys, pose, passed):
    log, assets = renderer
    capsys.readouterr()
    assert main(["picture", "before", *pose]) == 0
    store = tmp_path.resolve() / ".buildex"
    assert _calls(log) == [["--assets", str(assets), "--sections", str(store / "sections"),
                            "--out", str(store / "pictures"), *passed,
                            str(store / "captures" / "before.json")]]
    assert capsys.readouterr().out.splitlines() == [".buildex/pictures/before-top.png",
                                                    ".buildex/pictures/before-iso-ne.png"]


def test_renderer_failure_passes_its_stderr_and_status(renderer, capfd, monkeypatch):
    monkeypatch.setenv("STAND_IN_STATUS", "2")
    monkeypatch.setenv("STAND_IN_ERROR", "bad view\n")
    assert main(["picture", "before", "--views", "top"]) == 2
    assert "bad view" in capfd.readouterr().err     # the renderer writes to our stderr itself


@pytest.mark.parametrize("argv, change, message", [
    (["picture", "after", "--views", "top"], None, "No capture is named 'after'; captures: before."),
    (["picture", "before", "--views", "top,diagonal"], None, "Unknown view 'diagonal'"),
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
