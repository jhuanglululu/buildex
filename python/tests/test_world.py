"""`buildex world` commands: the params they send and the lines they print, against canned replies
(the simc server owns what a world is)."""
import pytest

from buildex import _config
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
    plugin.simc = True
    plugin.script(op, result)
    assert main(["world", *argv]) == 0
    assert plugin.ops(op) == [params]
    assert capsys.readouterr().out.splitlines() == out


@pytest.mark.parametrize("argv", [["list"], ["create", "desert"]])
def test_a_server_without_worlds_says_so_in_one_line(plugin, capsys, argv):
    assert main(["world", *argv]) == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    assert captured.err.splitlines() == [
        "error: This server doesn't have `buildex world`; only Buildex's own server on simc does."]


@pytest.mark.parametrize("server", ["saved", "default", "named"])
def test_worlds_need_no_configured_world(plugin, capsys, tmp_path, monkeypatch, server):
    plugin.simc = True
    plugin.script("world_list", {"items": [{"name": "world", "kind": "flat"}]})
    plugin.script("world_create", {"world": {"name": "desert", "kind": "flat"}})
    if server == "saved":
        # The world of the last `connect` is gone, for example because the data was deleted.
        plugin.world_name = "other"
    else:
        (tmp_path / "empty").mkdir()
        monkeypatch.chdir(tmp_path / "empty")
    if server == "default":
        monkeypatch.setattr(_config, "DEFAULT_URL", plugin.url)
    server = ["--url", plugin.url, "--token", "secret"] if server == "named" else []
    capsys.readouterr()
    assert main(["world", "list", *server]) == 0
    assert main(["world", "create", "desert", *server]) == 0
    assert capsys.readouterr().out.splitlines() == ["world  flat", "desert created"]
    assert plugin.ops("hello") == [{"protocol": 2}] * 2


def test_a_refused_world_name_is_not_taken_for_a_server_without_worlds(plugin, capsys):
    plugin.simc = True
    plugin.script("world_create", error={"code": "invalid_params", "message": "Bad world name."})
    assert main(["world", "create", "Desert"]) == 1
    assert capsys.readouterr().err.splitlines() == ["error invalid_params: Bad world name."]


def test_a_token_goes_only_to_a_server_named_with_it(plugin, capsys):
    assert main(["world", "list", "--token", "secret"]) == 1
    assert "--token needs --url" in capsys.readouterr().err
    assert plugin.requests == []
