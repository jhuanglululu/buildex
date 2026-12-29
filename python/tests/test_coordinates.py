"""Coordinates on the command line, which can be written with commas."""
import pytest

from buildex.cli import main

LABEL = {"annotation": {"id": "x", "kind": "label", "at": [0, 0, 0], "text": "1,2", "color": "orange",
                        "expires": "2026-11-24T06:00:00Z"}}


@pytest.mark.parametrize("words", [["-3,72.0,.5"], ["-3, 72.0, .5"], ["-3,", "72.0,", ".5"]])
def test_commas_keep_how_each_number_is_written(plugin, words):
    plugin.script("annotation_put", LABEL)
    assert main(["annotate", "put", "x", "--at", *words, "--text", "1,2"]) == 0
    # A whole number is the centre of a block, one with a point is exact.
    assert plugin.ops("annotation_put") == [
        {"id": "x", "kind": "label", "at": [-2.5, 72.0, 0.5], "text": "1,2"}]


@pytest.mark.parametrize("box", [["--box=-3,72,0,4,5,-6"], ["--box", "-3,72,0", "4,5,-6"]])
def test_a_box_with_commas(plugin, box):
    assert main(["region", "put", "gate", *box]) == 0
    assert [params["box"] for params in plugin.ops("region_put")] == [[-3, 5, -6, 4, 72, 0]]


def test_other_arguments_keep_their_commas(plugin, run, capsys):
    plugin.script("tell", {"delivered": ["al"]})
    assert main(["tell", "1,2,3", "--tp", "-3,72,0"]) == 0
    assert plugin.ops("tell") == [{"text": "1,2,3", "teleport": {"eye": [-3.0, 72.0, 0.0]}}]
    capsys.readouterr()
    assert run("import sys; print(sys.argv[1:])", "--origin", "0,64,0", "--", "--at", "1,2,3") == 0
    assert "['--at', '1,2,3']" in capsys.readouterr().out
