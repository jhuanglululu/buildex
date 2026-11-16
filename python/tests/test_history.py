"""`buildex log`, `diff` and `undo` against the fake plugin."""
import os
import time

import pytest

from buildex.cli import main

ORIGIN = ["--origin", "100", "64", "-20"]


@pytest.fixture
def tokyo():
    """Local time is Asia/Tokyo (UTC+9, no daylight saving)."""
    saved = os.environ.get("TZ")
    os.environ["TZ"] = "Asia/Tokyo"
    time.tzset()
    yield
    if saved is None:
        del os.environ["TZ"]
    else:
        os.environ["TZ"] = saved
    time.tzset()


def _out(capsys):
    return capsys.readouterr().out.splitlines()


def test_log_and_diff_print_aligned_lines_and_pages(plugin, run, capsys, tokyo):
    assert main(["log"]) == 0
    assert _out(capsys) == ["main  no checkpoints"]
    plugin.world[(101, 64, -20)] = "minecraft:stone"
    assert run('import buildex\nbuildex.place_block(0, 0, 0, "stone")', *ORIGIN, name="a.py") == 0
    assert run('import buildex\nfor x in range(2): buildex.place_block(x, 0, 0, "glass")',
               *ORIGIN, name="tower.py") == 0
    assert run('import buildex\nbuildex.place_block(0, 0, -100, "stone")',
               "--origin", "5", "-60", "1000", name="a.py") == 0
    capsys.readouterr()

    assert main(["log", "--limit", "2"]) == 0
    assert _out(capsys) == [
        "cp-3  run  a.py      origin 5 -60 1000  placed 1  replaced 0  2026-11-16 15:33",
        "cp-2  run  tower.py  origin 100 64 -20  placed 2  replaced 2  2026-11-16 15:32",
        "page 1/2  (2 of 3)",
    ]
    assert main(["log", "--limit", "2", "--page", "2"]) == 0
    assert _out(capsys) == [
        "cp-1  run  a.py  origin 100 64 -20  placed 1  replaced 0  2026-11-16 15:31",
        "page 2/2  (1 of 3)",
    ]

    assert main(["diff"]) == 0
    assert _out(capsys) == [
        "cp-3  run  a.py  origin 5 -60 1000  placed 1  replaced 0  2026-11-16 15:33",
        "5 -60 900  air -> stone",
    ]
    assert main(["diff", "--checkpoint", "cp-2", "--limit", "1", "--page", "2"]) == 0
    assert _out(capsys) == [
        "cp-2  run  tower.py  origin 100 64 -20  placed 2  replaced 2  2026-11-16 15:32",
        "101 64 -20  stone -> glass",
        "page 2/2  (1 of 2)",
    ]


def test_undo_reports_restored_cells(plugin, run, capsys):
    assert run('import buildex\nbuildex.place_block(0, 0, 0, "stone")', *ORIGIN) == 0
    capsys.readouterr()
    assert main(["undo"]) == 0
    assert _out(capsys) == ["main cp-1 undone  restored 1  skipped 0"]
    assert "expected" not in plugin.ops("undo")[0]


def test_undo_of_several_checkpoints_lists_skipped_cells(plugin, run, capsys):
    assert run('import buildex\nbuildex.place_block(0, 0, 0, "stone")', *ORIGIN) == 0
    assert run('import buildex\nfor z in range(3): buildex.place_block(5, 0, z, "glass")',
               *ORIGIN) == 0
    capsys.readouterr()
    # A player changes two of the built cells; the plugin lists only one of them.
    plugin.world[(100, 64, -20)] = "minecraft:dirt"
    plugin.world[(105, 64, -18)] = "minecraft:oak_planks"
    plugin.skipped_items = 1
    assert main(["undo", "--count", "2"]) == 0
    assert _out(capsys) == [
        "main cp-2 undone",
        "main cp-1 undone",
        "restored 2  skipped 2",
        "105 64 -18  expected glass  found oak_planks",
        "+1 more skipped",
    ]
