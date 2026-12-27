"""`buildex world` commands: the params they send and the lines they print, against canned replies
(the simc server owns what a world is)."""
import pytest

from buildex.cli import main


@pytest.mark.parametrize("argv, op, result, params, out", [
    (["list"], "world_list",
     {"items": [{"name": "world", "kind": "flat"}, {"name": "sky-islands", "kind": "void"}]}, {},
     ["world        flat", "sky-islands  void"]),
    (["create", "desert"], "world_create", {"world": {"name": "desert", "kind": "flat"}},
     {"name": "desert", "kind": "flat"}, ["desert created"]),
    (["create", "sky", "--void"], "world_create", {"world": {"name": "sky", "kind": "void"}},
     {"name": "sky", "kind": "void"}, ["sky created"]),
])
def test_command_sends_params_and_prints_result(plugin, capsys, argv, op, result, params, out):
    plugin.script(op, result)
    assert main(["world", *argv]) == 0
    assert plugin.ops(op) == [params]
    assert capsys.readouterr().out.splitlines() == out


@pytest.mark.parametrize("argv", [["list"], ["create", "desert"]])
def test_a_server_without_worlds_says_so_in_one_line(plugin, capsys, argv):
    # The Paper plugin's reply to an operation it doesn't have.
    unknown = {"code": "unknown_op", "message": "Unknown op; update the older side."}
    plugin.script("world_list", error=unknown)
    plugin.script("world_create", error=unknown)
    assert main(["world", *argv]) == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    assert captured.err.splitlines() == [
        "error: This server doesn't have `buildex world`; only Buildex's own server on simc does."]
