"""`buildex worktree` commands: the params they send and the lines they print, against canned
plugin replies (the plugin's own tests own worktree semantics)."""
import uuid

import pytest

from buildex.cli import main

STAIRS = "minecraft:spruce_stairs[facing=north,half=bottom,shape=straight,waterlogged=false]"


@pytest.mark.parametrize("argv, op, result, params, out", [
    (["create", "tower"], "worktree_create",
     {"worktree": {"name": "tower", "checkpoints": 0, "cells": 0, "box": None, "merged_at": None}},
     {"name": "tower"}, ["tower created"]),
    (["list"], "worktree_list", {"items": []}, {}, ["no worktrees"]),
    (["yield", "roof", "main", "--box", "128", "90", "-22", "120", "88", "-30"],
     "worktree_yield", {"dropped": 14, "checkpoint": {"id": "cp-20", "branch": "roof"}},
     {"name": "roof", "to": "main", "box": [120, 88, -30, 128, 90, -22]},
     ["roof cp-20  dropped 14 cells"]),
    (["yield", "roof", "tower"], "worktree_yield", {"dropped": 0},
     {"name": "roof", "to": "tower"}, ["roof  dropped 0 cells"]),
    (["sync", "roof"], "worktree_sync", {"updated": 3}, {"name": "roof"}, ["roof synced 3 cells"]),
    (["conflicts", "tower", "roof"], "worktree_conflicts", {"items": [], "total": 0, "box": None},
     {"a": "tower", "b": "roof", "page": 1, "limit": 50}, ["tower roof  no conflicts"]),
])
def test_command_sends_params_and_prints_result(plugin, capsys, argv, op, result, params, out):
    plugin.script(op, result)
    assert main(["worktree", *argv]) == 0
    assert plugin.ops(op) == [params]
    assert capsys.readouterr().out.splitlines() == out


WORKTREES = [
    {"name": "roof-a", "cells": 12, "merged_at": "cp-3"},
    {"name": "roof-b", "cells": 9, "merged_at": None},
    {"name": "wall", "cells": 0, "merged_at": None},
    {"name": "roof-c", "cells": 2, "merged_at": None},
]


@pytest.mark.parametrize("argv, removed, err", [
    (["wall", "roof-a"], ["wall", "roof-a"], []),
    (["--merged"], ["roof-a", "wall"], []),
    (["roof-*", "roof-b", "--force"], ["roof-a", "roof-b", "roof-c"], []),
    (["--all", "--force"], ["roof-a", "roof-b", "wall", "roof-c"], []),
    (["roof-*"], [], ["error worktree_unmerged: roof-b (9 cells), roof-c (2 cells) are not merged "
                      "into main; merge them, or remove with --force to discard their changes.",
                      "nothing removed"]),
    (["--all"], [], ["error worktree_unmerged: roof-b (9 cells), roof-c (2 cells) are not merged "
                     "into main; merge them, or remove with --force to discard their changes.",
                     "nothing removed"]),
    (["roof-a", "zz", "tower-*"], [], [
        "error worktree_not_found: No worktree is named 'zz' or matches 'tower-*'; "
        "worktrees: roof-a, roof-b, wall, roof-c.", "nothing removed"]),
])
def test_remove_checks_every_target_before_removing_any(plugin, capsys, argv, removed, err):
    plugin.script("worktree_list", {"items": WORKTREES})
    plugin.script("worktree_remove", {})
    assert main(["worktree", "remove", *argv]) == (1 if err else 0)
    force = {"force": True} if "--force" in argv else {}
    assert plugin.ops("worktree_remove") == [{"name": name, **force} for name in removed]
    captured = capsys.readouterr()
    assert captured.out.splitlines() == [f"{name} removed" for name in removed]
    assert captured.err.splitlines() == err


def test_list_aligns_columns(plugin, capsys):
    plugin.script("worktree_list", {"items": [
        {"name": "tower", "checkpoints": 1, "cells": 449, "box": [120, 64, -30, 128, 90, -22],
         "merged_at": None},
        {"name": "roof", "checkpoints": 2, "cells": 130, "box": [118, 88, -32, 130, 95, -20],
         "merged_at": "cp-14"},
        {"name": "empty", "checkpoints": 0, "cells": 0, "box": None, "merged_at": None},
    ]})
    assert main(["worktree", "list"]) == 0
    assert capsys.readouterr().out.splitlines() == [
        "tower  1 checkpoint   449 cells  box 120 64 -30 .. 128 90 -22",
        "roof   2 checkpoints  130 cells  box 118 88 -32 .. 130 95 -20  merged at main cp-14",
        "empty  0 checkpoints  0 cells",
    ]


def test_conflicts_between_two_worktrees(plugin, capsys):
    plugin.script("worktree_conflicts", {"total": 14, "box": [120, 88, -30, 128, 90, -22], "items": [
        {"at": [120, 88, -30], "a": "minecraft:stone_bricks", "b": STAIRS},
        {"at": [121, 90, -22], "a": "minecraft:glass", "b": "minecraft:air"},
    ]})
    assert main(["worktree", "conflicts", "tower", "roof", "--limit", "2"]) == 0
    assert capsys.readouterr().out.splitlines() == [
        "14 cells in box 120 88 -30 .. 128 90 -22",
        "x    y   z    tower         roof",
        "120  88  -30  stone_bricks  spruce_stairs[facing=north,half=bottom,shape=straight,waterlogged=false]",
        "121  90  -22  glass         air",
        "page 1/7  (2 of 14)",
    ]


def test_conflicts_with_main_named_first_show_base_main_worktree(plugin, capsys):
    plugin.script("worktree_conflicts", {"total": 1, "box": [5, -60, 7, 5, -60, 7], "items": [
        {"at": [5, -60, 7], "a": "minecraft:dirt", "b": "minecraft:stone",
         "base": "minecraft:grass_block[snowy=false]"},
    ]})
    assert main(["worktree", "conflicts", "main", "tower"]) == 0
    assert plugin.ops("worktree_conflicts")[0]["a"] == "main"
    assert capsys.readouterr().out.splitlines() == [
        "1 cell in box 5 -60 7 .. 5 -60 7",
        "x  y    z  base                      main  tower",
        "5  -60  7  grass_block[snowy=false]  dirt  stone",
    ]


def test_merge_prints_the_checkpoint_and_sends_a_request_id(plugin, capsys):
    plugin.script("worktree_merge", {"checkpoint": {
        "id": "cp-13", "branch": "main", "kind": "merge", "label": "tower", "placed": 449}})
    assert main(["worktree", "merge", "tower"]) == 0
    params = plugin.ops("worktree_merge")[0]
    assert params["name"] == "tower"
    uuid.UUID(params["request_id"])
    assert capsys.readouterr().out.splitlines() == ["main cp-13  merged tower  placed 449"]


def test_merge_conflict_lists_cells_and_applies_nothing(plugin, capsys):
    plugin.script("worktree_merge", error={
        "code": "conflicts", "message": "tower conflicts with main at 3 cells.",
        "total": 3, "box": [1, 2, 3, 4, 2, 3], "items": [
            {"at": [1, 2, 3], "a": "minecraft:stone", "b": "minecraft:dirt", "base": "minecraft:air"},
        ]})
    assert main(["worktree", "merge", "tower"]) == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    assert captured.err.splitlines() == [
        "conflict with main: 3 cells",
        "x  y  z  base  main  tower",
        "1  2  3  air   dirt  stone",
        "+2 more",
        "nothing applied",
    ]


def test_scratch_is_listed_and_survives_merged_cleanup(plugin, capsys):
    items = [{"name": "roof", "cells": 0}, {"name": "scratch-roof", "scratch_of": "roof", "cells": 0}]
    plugin.script("worktree_list", {"items": items})
    assert main(["worktree", "list"]) == 0
    assert "scratch of roof" in capsys.readouterr().out
    plugin.script("worktree_list", {"items": items})
    assert main(["worktree", "remove", "--merged"]) == 0
    assert not plugin.ops("worktree_remove")


def test_remove_scratch_before_its_source(plugin, capsys):
    items = [{"name": "wall", "cells": 0}, {"name": "scratch-wall", "scratch_of": "wall", "cells": 2}]
    plugin.script("worktree_list", {"items": items})
    assert main(["worktree", "remove", "wall", "--force"]) == 1
    assert "scratch_open" in capsys.readouterr().err
    assert not plugin.ops("worktree_remove")
    plugin.script("worktree_list", {"items": items})
    plugin.script("worktree_remove", {})
    assert main(["worktree", "remove", "--all", "--force"]) == 0
    assert [op["name"] for op in plugin.ops("worktree_remove")] == ["scratch-wall", "wall"]


def test_live_diff_summary_and_script_coordinates(plugin, run, capsys):
    change = {"at": [12, 9, -3], "before": "minecraft:stone", "after": "minecraft:air"}
    plugin.script("worktree_diff", {"source": "roof", "total": 1, "box": change["at"] * 2,
                                    "summary": [dict(change, count=1)], "items": [change]})
    assert main(["worktree", "diff", "scratch"]) == 0
    assert capsys.readouterr().out.splitlines() == [
        "roof -> scratch  1 cell  box 12 9 -3 .. 12 9 -3", "1  stone -> air"]
    assert main(["worktree", "diff", "scratch", "--blocks"]) == 0
    assert "12 9 -3  stone -> air" in capsys.readouterr().out
    assert run("""
        from buildex import Block, worktree_diff
        assert worktree_diff("scratch") == [
            dict(x=2, y=1, z=-1, before=Block("stone"), after=Block("air"))]
    """, "--origin", "10", "8", "-2") == 0


def test_feedback_list_and_resolve(plugin, capsys):
    item = {"id": 7, "branch": "scratch", "box": [0, 1, 2, 3, 4, 5],
            "author": "A", "message": "raise this roof"}
    plugin.script("feedback_list", {"items": [item]})
    plugin.script("feedback_resolve", {"resolved": item})
    assert main(["feedback", "list"]) == 0
    assert "#7  scratch  box 0 1 2 .. 3 4 5  A  raise this roof" in capsys.readouterr().out
    assert main(["feedback", "resolve", "7"]) == 0
    assert plugin.ops("feedback_resolve") == [{"id": 7}]
