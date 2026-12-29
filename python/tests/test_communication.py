"""`buildex players`, `region`, `annotate`, `tell`, `--region` in place of `--box`, and the
`regions` script API, against the fake plugin."""
import json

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


def test_region_put_list_remove(plugin, capsys, tokyo):
    assert main(["region", "put", "courtyard", "--box", "140", "64", "-10", "100", "64", "-50"]) == 0
    assert main(["region", "put", "gate", "--box", "1", "2", "3", "4", "5", "6",
                 "--tag", "wall", "--tag", "north", "--color", "red", "--ttl", "600",
                 "--description", "the north gate"]) == 0
    assert plugin.ops("region_put") == [
        {"name": "courtyard", "box": [100, 64, -50, 140, 64, -10]},
        {"name": "gate", "box": [1, 2, 3, 4, 5, 6], "tags": ["wall", "north"], "color": "red",
         "description": "the north gate", "ttl_seconds": 600},
    ]
    assert main(["region", "list"]) == 0
    assert main(["region", "list", "--tag", "wall", "--tag", "roof"]) == 0
    assert main(["region", "list", "--tag", "roof"]) == 0
    assert _out(capsys) == [
        "courtyard  box 100 64 -50 .. 140 64 -10  yellow  tags from_agent",
        "gate  box 1 2 3 .. 4 5 6  red  tags wall,north,from_agent  expires 15:31  the north gate",
        "courtyard  box 100 64 -50 .. 140 64 -10  yellow  tags from_agent",
        "gate       box 1 2 3 .. 4 5 6            red     tags wall,north,from_agent  "
        "expires 15:31  the north gate",
        "gate  box 1 2 3 .. 4 5 6  red  tags wall,north,from_agent  expires 15:31  the north gate",
        "no regions with the tag roof",
    ]
    assert main(["region", "remove", "courtyard", "gate"]) == 0
    assert main(["region", "remove", "--tag", "wall"]) == 0
    assert main(["region", "list"]) == 0
    assert _out(capsys) == ["courtyard removed", "gate removed", "no regions removed", "no regions"]


def test_region_list_as_json(plugin, capsys):
    gate = {"name": "gate+other", "box": [1, 2, 3, 4, 5, 6], "tags": ["wall", "from_script"],
            "color": "red", "description": "北門", "script": "wall.py", "branch": "other"}
    yard = {"name": "yard", "box": [0, 0, 0, 1, 1, 1], "tags": ["from_agent"], "color": "lime",
            "description": "", "expires": "2026-12-26T06:31:00Z"}
    plugin.regions.update({"yard": yard, "gate+other": gate})
    for argv, items in (([], [gate, yard]), (["--tag", "wall"], [gate]), (["--tag", "roof"], [])):
        assert main(["region", "list", "--json", *argv]) == 0
        assert json.loads(capsys.readouterr().out) == items


def test_region_list_fetches_every_page(plugin, capsys):
    for n in range(1001):
        name = f"r{n:04d}"
        plugin.regions[name] = {"name": name, "box": [n, 0, 0, n, 0, 0], "tags": [],
                                "color": "orange", "description": ""}
    assert main(["region", "list"]) == 0
    assert [line.split()[0] for line in _out(capsys)] == sorted(plugin.regions)


def test_region_patterns_pick_from_the_regions_there_are(plugin, capsys):
    def put():
        plugin.regions.update({name: {"name": name, "box": [0, 0, 0, 1, 1, 1], "tags": []}
                               for name in ("house", "house.hall", "house.roof", "last_change")})
    put()
    plugin.script("region_hide", {"players": ["al"]})
    assert main(["region", "hide", "house.*"]) == 0
    assert main(["region", "hide", "*"]) == 0
    assert plugin.ops("region_hide") == [
        {"names": ["house.hall", "house.roof"]},
        {"names": ["house", "house.hall", "house.roof", "last_change"]}]
    assert main(["region", "remove", "house", "tower.*"]) == 1
    assert "matches 'tower.*'" in capsys.readouterr().err
    assert "house" in plugin.regions
    # A last change cannot be removed, so a pattern does not pick it.
    assert main(["region", "remove", "*"]) == 0
    assert list(plugin.regions) == ["last_change"]


def test_region_tag(plugin, capsys):
    plugin.script("region_tag", {"region": {
        "name": "gate", "box": [1, 2, 3, 4, 5, 6], "tags": ["north", "from_player"],
        "color": "cyan", "description": ""}})
    assert main(["region", "tag", "gate", "--add", "north", "--remove", "wall", "--remove", "old"]) == 0
    assert plugin.ops("region_tag") == [{"name": "gate", "add": ["north"], "remove": ["wall", "old"]}]
    assert _out(capsys) == ["gate  box 1 2 3 .. 4 5 6  cyan  tags north,from_player"]
    assert main(["region", "tag", "gate", "wall", "--add", "north"]) == 0
    assert [params["name"] for params in plugin.ops("region_tag")] == ["gate", "gate", "wall"]


@pytest.mark.parametrize("argv, target", [
    (["house", "gate"], {"names": ["house", "gate"]}),
    (["--tag", "wall", "roof", "--tag", "north"], {"tags": ["wall", "roof", "north"]}),
    (["--all"], {"all": True}),
])
def test_region_show_and_hide(plugin, capsys, argv, target):
    plugin.script("region_show", {"players": ["al", "jhuang"]})
    plugin.script("region_hide", {"players": []})
    assert main(["region", "show", *argv]) == 0
    assert main(["region", "hide", *argv]) == 0
    assert plugin.ops("region_show") == plugin.ops("region_hide") == [target]
    assert _out(capsys) == ["shown to al, jhuang", "no players online; nothing hidden"]


@pytest.mark.parametrize("argv", [[], ["gate", "--all"], ["gate", "--tag", "wall"]])
def test_region_remove_takes_exactly_one_kind_of_target(plugin, capsys, argv):
    with pytest.raises(SystemExit):
        main(["region", "remove", *argv])
    assert "(NAME... | --tag TAG... | --all)" in capsys.readouterr().err
    assert plugin.requests == []


def test_annotate_put_shapes(plugin, capsys, tokyo):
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
        {"id": "path", "kind": "line", "from": [0, 64, -12], "to": [10.0, 64.25, 5]},
        {"id": "here", "kind": "label", "at": [3.5, 70.5, -1.5], "text": "put the well here"},
    ]


def test_annotate_put_refused_before_sending(plugin, capsys):
    assert main(["annotate", "put", "here", "--at", "3", "70", "-2"]) == 1
    assert main(["annotate", "put", "path", "--line", "0", "0", "0", "1", "1", "1",
                 "--color", "teal"]) == 1
    errors = capsys.readouterr().err.splitlines()
    assert errors[0] == "error: An annotation placed with --at is a label and needs --text."
    assert errors[1].startswith("error: Unknown color 'teal'. Colors: white, orange, ")
    assert plugin.requests == []


def test_annotate_put_refuses_text_off_a_label(plugin, capsys):
    with pytest.raises(SystemExit):
        main(["annotate", "put", "path", "--line", "0", "64", "0", "1", "64", "0", "--text", "path"])
    assert "add a separate label with --at" in capsys.readouterr().err
    assert plugin.requests == []


@pytest.mark.parametrize("shape", [["--box", "0", "0", "-2", "1", "1", "1"], ["--region", "door"]])
def test_annotate_put_sends_boxes_to_region_put(plugin, capsys, shape):
    with pytest.raises(SystemExit):
        main(["annotate", "put", "door", *shape, "--color", "yellow"])
    assert "buildex region put NAME --box" in capsys.readouterr().err
    assert plugin.requests == []


def test_annotate_list_and_remove(plugin, capsys, tokyo):
    plugin.script("annotation_list", {"total": 2, "items": [
        {"id": "path", "kind": "line", "from": [0, 64, 0], "to": [10, 64, 5], "text": "",
         "color": "orange", "expires": "2026-11-24T15:00:00Z"},
        {"id": "door", "kind": "label", "at": [124.5, 67, -29.5], "text": "door here",
         "color": "yellow", "expires": "2026-11-24T06:31:00Z"},
    ]})
    plugin.script("annotation_remove", {})
    assert main(["annotate", "list"]) == 0
    assert main(["annotate", "remove", "door"]) == 0
    assert main(["annotate", "remove", "p*", "door", "path"]) == 0
    assert main(["annotate", "remove", "--all"]) == 0
    assert _out(capsys) == [
        'door  at 124.5 67 -29.5       yellow  "door here"  expires 15:31',
        "path  line 0 64 0 .. 10 64 5  orange               expires 00:00",
        "door removed",
        "path removed", "door removed",
        "door removed", "path removed",
    ]
    assert [params["id"] for params in plugin.ops("annotation_remove")] == [
        "door", "path", "door", "door", "path"]

    plugin.requests.clear()
    assert main(["annotate", "remove", "door", "gate", "x-*"]) == 1
    assert capsys.readouterr().err.splitlines() == [
        "error annotation_not_found: No annotation is named 'gate' or matches 'x-*'; "
        "annotations: door, path.", "nothing removed"]
    assert plugin.ops("annotation_remove") == []

    # One that expires after it was listed is gone as well.
    plugin.script("annotation_remove", error={"code": "annotation_not_found", "message": "gone"})
    assert main(["annotate", "remove", "--all"]) == 0
    assert _out(capsys) == ["door removed", "path removed"]
    plugin.script("annotation_list", {"total": 0, "items": []})
    assert main(["annotate", "list"]) == 0
    assert main(["annotate", "remove", "--all"]) == 0
    assert _out(capsys) == ["no annotations", "no annotations"]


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


@pytest.mark.parametrize("argv, box", [
    (["roof", "main", "--region", "gate"], [9, 0, 0, 9, 0, 0]),
    (["wall", "roof", "--region", "gate"], [5, 0, 0, 5, 0, 0]),
    (["wall", "roof", "--region", "gate+roof"], [9, 0, 0, 9, 0, 0]),
])
def test_yield_takes_the_region_of_the_worktree_that_gives_way(plugin, argv, box):
    plugin.regions["gate"] = {"name": "gate", "box": [5, 0, 0, 5, 0, 0]}
    plugin.regions["gate+roof"] = {"name": "gate+roof", "box": [9, 0, 0, 9, 0, 0]}
    plugin.script("worktree_yield", {"dropped": 0})
    assert main(["worktree", "yield", *argv]) == 0
    assert plugin.ops("worktree_yield")[0]["box"] == box


def test_a_run_sees_the_regions_of_its_branch(plugin, run, capsys):
    plugin.worktrees = {"other"}
    for name, x in (("gate", 5), ("gate+other", 9), ("gate+third", 7), ("hall+other", 1),
                    ("yard", 2)):
        plugin.regions[name] = {"name": name, "box": [x, 0, 0, x, 0, 0], "tags": ["spot"]}
    source = """
        from buildex import regions
        print([(r.name, r.box.min[0]) for r in regions.list("spot")])
        print(regions.get("gate").min[0], regions.get("gate+third").min[0])
    """
    origin = ["--origin", "0", "0", "0"]
    assert run(source, *origin) == 0
    assert _out(capsys)[:2] == ["[('gate', 5), ('yard', 2)]", "5 7"]
    assert run(source, *origin, "--worktree", "other") == 0
    assert _out(capsys)[:2] == ["[('gate', 9), ('hall', 1), ('yard', 2)]", "9 7"]


def test_regions_in_a_run_are_in_the_script_frame(plugin, run, capsys):
    plugin.regions["yard"] = {"name": "yard", "box": [110, 64, -10, 120, 70, 0],
                              "tags": ["garden", "from_player"], "color": "lime",
                              "description": "the yard"}
    plugin.regions["wall"] = {"name": "wall", "box": [100, 64, -20, 100, 64, -20],
                              "tags": ["from_agent"], "color": "yellow", "description": ""}
    status = run("""
        from buildex import regions, offset, RegionError

        yard = regions.get("yard")
        print(yard.min, yard.max)
        with offset(1, 0, 0):
            print(regions.get("yard").min)
            print(regions.list(tag="from_player"))
        print([r.name for r in regions.list()])
        try:
            regions.get("gate")
        except RegionError as error:
            print(error)
    """, "--origin", "100", "64", "-20")
    assert status == 0
    assert _out(capsys)[:5] == [
        "(10, 0, 10) (20, 6, 20)",
        "(9, 0, 10)",
        "[NamedRegion(name='yard', description='the yard', box=Box(9, 0, 10, 19, 6, 20), "
        "tags=('garden', 'from_player'), color='lime')]",
        "['wall', 'yard']",
        "No region named 'gate'. Known regions: wall, yard.",
    ]
    assert len(plugin.ops("region_list")) == 1


def test_regions_outside_a_run():
    with pytest.raises(BuildexError, match="buildex run SCRIPT --origin"):
        regions.get("yard")
