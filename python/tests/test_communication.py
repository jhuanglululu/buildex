"""`buildex players`, `region`, `annotate`, `tell`, `--region` in place of `--box`, and the
`regions` script API, against the fake plugin."""
import pytest

from buildex import regions
from buildex.cli import main
from buildex.errors import BuildexError


def _out(capsys):
    return capsys.readouterr().out.splitlines()


def test_players_lines(plugin, capsys):
    plugin.script("players", {"total": 2, "items": [
        {"name": "jhuang", "eye": [124.54, 71.6, -40.24], "yaw": 90, "pitch": 12.5,
         "feet": [124.54, 70.0, -40.24],
         "target": {"at": [124, 70, -30], "face": "north",
                    "state": "minecraft:oak_stairs[facing=east,half=bottom]"}},
        {"name": "al", "eye": [0.5, 64, 0.5], "yaw": -0.04, "pitch": -90, "feet": [0.5, 62.4, 0.5]},
    ]})
    assert main(["players"]) == 0
    assert _out(capsys) == [
        "jhuang  eye 124.5 71.6 -40.2  yaw 90.0  pitch 12.5   looking at 124 70 -30 oak_stairs north",
        "al      eye 0.5 64.0 0.5      yaw 0.0   pitch -90.0",
    ]
    plugin.script("players", {"total": 0, "items": []})
    assert main(["players"]) == 0
    assert _out(capsys) == ["no players"]


def test_region_put_list_remove(plugin, capsys):
    assert main(["region", "put", "courtyard", "--box", "140", "64", "-10", "100", "64", "-50"]) == 0
    assert main(["region", "put", "gate", "--box", "1", "2", "3", "4", "5", "6",
                 "--description", "the north gate"]) == 0
    assert plugin.ops("region_put") == [
        {"name": "courtyard", "box": [100, 64, -50, 140, 64, -10]},
        {"name": "gate", "box": [1, 2, 3, 4, 5, 6], "description": "the north gate"},
    ]
    assert main(["region", "list"]) == 0
    assert _out(capsys) == [
        "courtyard  box 100 64 -50 .. 140 64 -10",
        "gate  box 1 2 3 .. 4 5 6",
        "courtyard  box 100 64 -50 .. 140 64 -10",
        "gate       box 1 2 3 .. 4 5 6            the north gate",
    ]
    assert main(["region", "remove", "courtyard"]) == 0
    assert main(["region", "remove", "gate"]) == 0
    assert main(["region", "list"]) == 0
    assert _out(capsys) == ["courtyard removed", "gate removed", "no regions"]


def test_annotate_put_shapes(plugin, capsys, tokyo):
    plugin.regions["door"] = {"name": "door", "box": [124, 66, -30, 124, 65, -30], "description": ""}
    plugin.script("annotation_put", {"annotation": {
        "id": "door", "kind": "box", "box": [124, 65, -30, 124, 66, -30], "text": "",
        "color": "yellow", "expires": "2026-11-24T06:31:20Z"}})
    assert main(["annotate", "put", "door", "--region", "door", "--color", "yellow",
                 "--ttl", "600"]) == 0
    assert _out(capsys) == ["door  box 124 65 -30 .. 124 66 -30  yellow  expires 15:31"]
    assert [op for op, _ in plugin.requests] == ["hello", "region_list", "annotation_put"]

    plugin.script("annotation_put", {"annotation": {
        "id": "path", "kind": "line", "from": [0, 64, 0], "to": [10, 64, 5], "text": "",
        "color": "orange", "expires": "2026-11-24T15:00:00Z"}})
    # Line points are sent as written; --at whole numbers below are block centres.
    assert main(["annotate", "put", "path", "--line", "0", "64", "-12", "10.0", "64.25", "5"]) == 0
    assert _out(capsys) == ["path  line 0 64 0 .. 10 64 5  orange  expires 00:00"]

    plugin.script("annotation_put", {"annotation": {
        "id": "here", "kind": "label", "at": [3, 70, -2], "text": "put the well here",
        "color": "orange", "expires": "2026-11-24T06:00:00Z"}})
    assert main(["annotate", "put", "here", "--at", "3", "70", "-2", "--text", "put the well here"]) == 0
    assert _out(capsys) == ['here  at 3 70 -2  orange  "put the well here"  expires 15:00']

    assert plugin.ops("annotation_put") == [
        {"id": "door", "kind": "box", "box": [124, 65, -30, 124, 66, -30], "color": "yellow",
         "ttl_seconds": 600},
        {"id": "path", "kind": "line", "from": [0, 64, -12], "to": [10.0, 64.25, 5]},
        {"id": "here", "kind": "label", "at": [3.5, 70.5, -1.5], "text": "put the well here"},
    ]


def test_annotate_put_refused_before_sending(plugin, capsys):
    assert main(["annotate", "put", "here", "--at", "3", "70", "-2"]) == 1
    assert main(["annotate", "put", "door", "--box", "0", "0", "0", "1", "1", "1",
                 "--color", "teal"]) == 1
    errors = capsys.readouterr().err.splitlines()
    assert errors[0] == "error: An annotation placed with --at is a label and needs --text."
    assert errors[1].startswith("error: Unknown color 'teal'. Colors: white, orange, ")
    assert plugin.requests == []


@pytest.mark.parametrize("shape", [["--box", "0", "0", "0", "1", "1", "1"], ["--region", "door"],
                                   ["--line", "0", "64", "0", "1", "64", "0"]])
def test_annotate_put_refuses_text_off_a_label(plugin, capsys, shape):
    with pytest.raises(SystemExit):
        main(["annotate", "put", "door", *shape, "--text", "door here"])
    assert "add a separate label with --at" in capsys.readouterr().err
    assert plugin.requests == []


def test_annotate_list_and_remove(plugin, capsys, tokyo):
    plugin.script("annotation_list", {"total": 2, "items": [
        {"id": "path", "kind": "line", "from": [0, 64, 0], "to": [10, 64, 5], "text": "",
         "color": "orange", "expires": "2026-11-24T15:00:00Z"},
        {"id": "door", "kind": "box", "box": [124, 65, -30, 124, 66, -30], "text": "door here",
         "color": "yellow", "expires": "2026-11-24T06:31:00Z"},
    ]})
    plugin.script("annotation_remove", {})
    assert main(["annotate", "list"]) == 0
    assert main(["annotate", "remove", "door"]) == 0
    assert _out(capsys) == [
        'door  box 124 65 -30 .. 124 66 -30  yellow  "door here"  expires 15:31',
        "path  line 0 64 0 .. 10 64 5        orange               expires 00:00",
        "door removed",
    ]
    assert plugin.ops("annotation_remove") == [{"id": "door"}]
    plugin.script("annotation_list", {"total": 0, "items": []})
    assert main(["annotate", "list"]) == 0
    assert _out(capsys) == ["no annotations"]


def test_tell(plugin, capsys):
    plugin.script("tell", {"delivered": ["jhuang"], "blocked": True})
    assert main(["tell", "look here", "--player", "jhuang", "--tp", "124.5", "71.6", "-40.2",
                 "--yaw", "90"]) == 0
    plugin.script("tell", {"delivered": ["a", "b", "c"]})
    assert main(["tell", "done"]) == 0
    assert _out(capsys) == ["told jhuang  (teleport target blocked; sent without the button)",
                            "told 3 players"]
    assert plugin.ops("tell") == [
        {"text": "look here", "player": "jhuang", "teleport": {"eye": [124.5, 71.6, -40.2], "yaw": 90.0}},
        {"text": "done"},
    ]


def test_tell_length_is_checked_before_sending(plugin, capsys):
    plugin.script("tell", {"delivered": ["jhuang"]})
    assert main(["tell", "x" * 45]) == 0
    plugin.requests.clear()
    assert main(["tell", "x" * 46]) == 1
    assert capsys.readouterr().err.splitlines()[-1] == (
        "error: The text is 46 characters; tell sends at most 45.")
    assert plugin.requests == []


def test_capture_region_resolves_and_unknown_names_the_known_ones(plugin, capsys):
    plugin.regions["tower"] = {"name": "tower", "box": [23, 70, 23, 8, 60, 8], "description": ""}
    plugin.regions["gate"] = {"name": "gate", "box": [0, 64, 0, 1, 64, 1], "description": ""}
    assert main(["capture", "t", "--region", "tower"]) == 0
    assert _out(capsys) == ["t  main  16x11x16  8 sections (8 new)"]
    assert plugin.ops("capture")[0]["box"] == [8, 60, 8, 23, 70, 23]

    plugin.requests.clear()
    assert main(["capture", "t", "--region", "towr"]) == 1
    assert capsys.readouterr().err.splitlines() == [
        "error: No region named 'towr'. Known regions: gate, tower."]
    assert [op for op, _ in plugin.requests] == ["hello", "region_list"]


def test_regions_in_a_run_are_in_the_script_frame(plugin, run, capsys):
    plugin.regions["yard"] = {"name": "yard", "box": [110, 64, -10, 120, 70, 0],
                              "description": "the yard"}
    status = run("""
        from buildex import regions, offset, RegionError

        yard = regions.get("yard")
        print(yard.min, yard.max)
        with offset(1, 0, 0):
            print(regions.get("yard").min)
            print(regions.list())
        try:
            regions.get("gate")
        except RegionError as error:
            print(error)
    """, "--origin", "100", "64", "-20")
    assert status == 0
    assert _out(capsys)[:4] == [
        "(10, 0, 10) (20, 6, 20)",
        "(9, 0, 10)",
        "[NamedRegion(name='yard', description='the yard', region=Region(9, 0, 10, 19, 6, 20))]",
        "No region named 'gate'. Known regions: yard.",
    ]
    assert len(plugin.ops("region_list")) == 1


def test_regions_outside_a_run():
    with pytest.raises(BuildexError, match="buildex run SCRIPT --origin"):
        regions.get("yard")
