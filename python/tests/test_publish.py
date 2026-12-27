"""`buildex publish` against the fake plugin: the two files, and when nothing is written."""
import json

from buildex.cli import main

BOX = ["--box", "0", "64", "0", "3", "66", "3"]


def test_publishing_again_replaces_both_files(plugin, capsys, tmp_path):
    output = tmp_path / "maps" / "arena"
    assert main(["region", "put", "spawn-red", *BOX, "--tag", "spawn"]) == 0
    plugin.map = b"first"
    capsys.readouterr()
    assert main(["publish", str(output)]) == 0
    assert capsys.readouterr().out == f"main  2 chunks  1 region  {output}\n"
    assert (output / "world.simc").read_bytes() == b"first"
    published = json.loads((output / "regions.json").read_text())
    assert (published["world"], published["branch"]) == ("world", "main")
    region, = published["regions"]
    assert (region["name"], region["box"]) == ("spawn-red", [0, 64, 0, 3, 66, 3])
    assert "spawn" in region["tags"]

    plugin.map = b"second"
    assert main(["region", "remove", "spawn-red"]) == 0
    assert main(["publish", str(output)]) == 0
    assert (output / "world.simc").read_bytes() == b"second"
    assert json.loads((output / "regions.json").read_text())["regions"] == []
    assert sorted(path.name for path in output.iterdir()) == ["regions.json", "world.simc"]


def test_a_failure_leaves_the_published_map(plugin, capsys, tmp_path):
    output = tmp_path / "arena"
    plugin.map = b"first"
    assert main(["publish", str(output)]) == 0
    before = {path.name: path.read_bytes() for path in output.iterdir()}

    plugin.map = b"second"
    assert main(["publish", str(output), "--worktree", "nope"]) == 1
    assert "worktree_not_found" in capsys.readouterr().err
    plugin.map = None                                   # the Paper plugin has no `publish`
    assert main(["publish", str(output)]) == 1
    error = capsys.readouterr().err
    assert "simc" in error and "unknown_op" not in error
    assert {path.name: path.read_bytes() for path in output.iterdir()} == before


def test_an_output_that_is_a_file_is_refused_before_anything_is_asked(plugin, capsys, tmp_path):
    output = tmp_path / "arena"
    output.write_text("mine")
    assert main(["publish", str(output)]) == 1
    assert "is a file" in capsys.readouterr().err
    assert output.read_text() == "mine"
    assert plugin.requests == []
