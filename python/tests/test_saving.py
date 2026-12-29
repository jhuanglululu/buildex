"""`save_region`, `save_layout`, and what `buildex run` does with the saved regions, against the
fake plugin."""
import pytest

from buildex.cli import main

ORIGIN = ["--origin", "100", "64", "-20"]

TOWER = """
    from buildex import Box, offset, place_block, save_region
    place_block(0, 0, 0, "stone")
    save_region(Box(0, 0, 0, 8, 12, 8), name="tower", tags=["tower_base"], color="yellow",
                description="the tower")
    with offset(10, 1, 0):
        save_region(Box(0, 3, 0, 2, 0, 2), "shed")
"""
TOWER_REGIONS = [
    {"name": "tower", "box": [100, 64, -20, 108, 76, -12], "tags": ["tower_base"],
     "color": "yellow", "description": "the tower"},
    {"name": "shed", "box": [110, 65, -20, 112, 68, -18]},
]


def region(name, script=None, branch="main", tags=()):
    owner = {"script": script, "branch": branch} if script else {}
    return {"name": name, "box": [0, 0, 0, 1, 1, 1], "tags": list(tags), "color": "lime",
            "description": "", **owner}


def edits(plugin):
    """The changing requests of a run, in order."""
    return [op for op, _ in plugin.requests if op in ("commit", "region_save_script")]


def test_a_run_commits_and_then_replaces_the_scripts_regions(plugin, run, capsys):
    plugin.regions["old"] = region("old", script="build.py")
    # The script's own region from its last run may be saved again.
    plugin.regions["shed"] = region("shed", script="build.py")
    assert run(TOWER, *ORIGIN) == 0
    assert edits(plugin) == ["commit", "region_save_script"]
    assert plugin.ops("region_save_script") == [
        {"script": "build.py", "branch": "main", "regions": TOWER_REGIONS}]
    assert capsys.readouterr().out.splitlines() == [
        "main cp-1  placed 1  replaced 0  box 100 64 -20 .. 100 64 -20",
        "palette  stone 1",
        "regions  2 saved  1 removed",
    ]


def test_preview_saves_regions_and_commits_nothing(plugin, run, capsys):
    assert run(TOWER, *ORIGIN, "--preview") == 0
    assert edits(plugin) == ["region_save_script"]
    assert plugin.ops("region_save_script")[0]["regions"] == TOWER_REGIONS
    assert capsys.readouterr().out.splitlines() == [
        "main  preview  1 placement not committed", "regions  2 saved"]


def test_no_regions_commits_and_removes_the_earlier_ones(plugin, run, capsys):
    plugin.regions["old"] = region("old", script="build.py")
    # Taken by a player, which does not matter when nothing is saved.
    plugin.regions["tower"] = region("tower", tags=["from_player"])
    assert run(TOWER, *ORIGIN, "--no-regions") == 0
    assert edits(plugin) == ["commit", "region_save_script"]
    assert plugin.ops("region_save_script")[0]["regions"] == []
    assert capsys.readouterr().out.splitlines()[-1] == "regions  0 saved  (--no-regions)  1 removed"


def test_preview_and_no_regions_exclude_each_other(plugin, run):
    with pytest.raises(SystemExit):
        run(TOWER, *ORIGIN, "--preview", "--no-regions")
    assert plugin.requests == []


def test_a_run_that_places_nothing_saves_its_regions(plugin, run, capsys):
    assert run("""
        from buildex import Box, save_region
        save_region(Box(0, 0, 0, 1, 1, 1), name="plan")
    """, *ORIGIN) == 0
    assert run("", *ORIGIN) == 0
    assert run("", *ORIGIN) == 0
    # A run that saves nothing still removes what the last one saved.
    assert [len(params["regions"]) for params in plugin.ops("region_save_script")] == [1, 0, 0]
    assert capsys.readouterr().out.splitlines() == [
        "main  nothing placed", "regions  1 saved",
        "main  nothing placed", "regions  0 saved  1 removed",
        "main  nothing placed"]


def test_a_script_that_raises_changes_no_region(plugin, run):
    assert run(TOWER + "\n    raise RuntimeError('no')", *ORIGIN) == 1
    assert edits(plugin) == []


def test_a_refused_commit_saves_no_regions(plugin, run):
    plugin.script("commit", error={"code": "world_changed", "message": "The block changed."})
    assert run(TOWER, *ORIGIN) == 1
    assert edits(plugin) == ["commit"]


def test_regions_refused_after_the_commit_say_the_blocks_are_placed(plugin, run, capsys):
    plugin.script("region_save_script", error={"code": "region_limit", "message": "Too many regions."})
    assert run(TOWER, *ORIGIN) == 1
    captured = capsys.readouterr()
    assert captured.out.splitlines()[0].startswith("main cp-1  placed 1")
    assert captured.err.splitlines() == [
        "the commit succeeded, so the blocks are placed, but the regions were not saved:",
        "error region_limit: Too many regions."]

    assert run(TOWER, *ORIGIN, "--preview") == 1
    assert capsys.readouterr().err.splitlines() == ["error region_limit: Too many regions."]


@pytest.mark.parametrize("taken, owner", [
    (region("tower", tags=["from_player"]), "a player"),
    (region("tower", tags=["from_agent"]), "the CLI"),
    (region("tower", script="castle.py"), "the script castle.py"),
    (region("tower"), "nobody known"),
])
def test_a_name_of_another_owner_stops_the_run_before_the_commit(plugin, run, capsys, taken, owner):
    plugin.regions["tower"] = taken
    assert run(TOWER, *ORIGIN) == 1
    assert f"RegionError: The region 'tower' belongs to {owner}" in capsys.readouterr().err
    assert edits(plugin) == []


SPOT = """
    import sys
    from buildex import Box, save_region
    x = int(sys.argv[1])
    save_region(Box(x, 0, 0, x, 0, 0), "gate")
"""


def test_a_run_on_a_worktree_leaves_the_regions_of_main(plugin, run, capsys):
    plugin.worktrees = {"other", "third"}
    assert run(SPOT, "--origin", "0", "64", "0", "--preview", "--", "5") == 0
    assert run(SPOT, "--origin", "0", "64", "0", "--preview", "--worktree", "other", "--", "9") == 0

    def captured(*argv):
        assert main(["capture", "spot", *argv]) == 0
        return plugin.ops("capture")[-1]["box"][0]
    assert captured("--region", "gate") == 5
    assert captured("--region", "gate", "--worktree", "other") == 9
    assert captured("--region", "gate", "--worktree", "third") == 5
    assert captured("--region", "gate+other") == 9

    assert main(["worktree", "remove", "other"]) == 0
    assert captured("--region", "gate") == 5
    capsys.readouterr()
    assert main(["capture", "spot", "--region", "gate+other"]) == 1
    assert "Known regions: gate." in capsys.readouterr().err


@pytest.mark.parametrize("taken, refused", [
    (region("tower", tags=["from_player"]), True),
    (region("tower", script="castle.py"), True),
    (region("tower+other", script="castle.py", branch="other"), True),
    (region("tower", script="build.py"), False),
    (region("tower+third", script="castle.py", branch="third"), False),
])
def test_which_names_are_free_on_a_worktree(plugin, run, capsys, taken, refused):
    plugin.worktrees = {"other", "third"}
    plugin.regions[taken["name"]] = taken
    assert run(TOWER, *ORIGIN, "--preview", "--worktree", "other") == int(refused)
    assert ("The region 'tower' belongs to" in capsys.readouterr().err) == refused
    assert plugin.regions[taken["name"]] == taken
    assert ("shed+other" in plugin.regions) != refused


def test_names_and_tags_may_hold_colons_but_not_start_with_one(plugin, run, capsys):
    assert run("""
        from buildex import Box, RegionError, save_region
        box = Box(0, 0, 0, 1, 1, 1)
        save_region(box, "town:gate", tags=["kind:door"])
        for name, tags in ((":gate", []), ("gate", [":door"]), ("gate+other", [])):
            try:
                save_region(box, name, tags=tags)
            except RegionError as error:
                print(error)
    """, *ORIGIN) == 0
    out = capsys.readouterr().out.splitlines()
    assert [line.split(":")[0] for line in out[:3]] == [
        "Invalid region name '", "Invalid tag '", "Invalid region name 'gate+other'"]
    saved, = plugin.ops("region_save_script")[0]["regions"]
    assert (saved["name"], saved["tags"]) == ("town:gate", ["kind:door"])


@pytest.mark.parametrize("call, error", [
    ("save_region(box, 'a'); save_region(box, 'a')", "RegionError: This run already saved a region named 'a'"),
    ("save_region(box - Box(0, 0, 0, 0, 0, 0), 'a')", "volume.bounds"),
    ("save_region(box, 'Tower')", "RegionError: Invalid region name 'Tower'"),
    ("save_region(box, 'last_change.roof')", "reserved for the last change"),
    ("save_region(box, 'a', tags='from_me')", "RegionError: The tag 'from_me' is not allowed"),
    ("save_region(box, 'a', tags=['Big'])", "RegionError: Invalid tag 'Big'"),
    ("save_region(box, 'a', color='teal')", "RegionError: Unknown color 'teal'"),
    ("save_region(box, 'a', description='two\\nlines')", "Write it as one line"),
])
def test_what_the_plugin_would_refuse_is_refused_at_the_call(plugin, run, capsys, call, error):
    assert run(f"""
        from buildex import Box, place_block, save_region
        box = Box(0, 0, 0, 3, 3, 3)
        place_block(0, 0, 0, "stone")
        {call}
    """, *ORIGIN) == 1
    assert error in capsys.readouterr().err
    assert edits(plugin) == []


HOUSE = """
    from buildex import layout, save_layout
    house = layout.Part("house", axis="y", dx=9, dz=5)
    house.add("Ground Floor", dy=4).add("stair.1", dx=1, dy=1, dz=2)
    house.add_space(1)
    upper = house.add("upper", dy=4, axis="x")
    rooms = upper.add_row("room", count=2, gap=1)
    unnamed = house.add(dy=1, axis="x")
    unnamed.add("chimney", dx=2)
    unnamed.add_space()
    plan = house.solve()
"""


def saved_names(plugin):
    return [item["name"] for item in plugin.ops("region_save_script")[-1]["regions"]]


def test_save_layout_names_every_named_part_by_its_path(plugin, run):
    assert run(HOUSE + "    save_layout(plan, tags=['plan'], color='cyan')", *ORIGIN) == 0
    items = plugin.ops("region_save_script")[0]["regions"]
    assert [(item["name"], item["box"]) for item in items] == [
        ("house", [100, 64, -20, 108, 73, -16]),
        ("house.ground_floor", [100, 64, -20, 108, 67, -16]),
        ("house.ground_floor.stair_1", [100, 64, -20, 100, 64, -19]),
        ("house.upper", [100, 69, -20, 108, 72, -16]),
        ("house.upper.room", [100, 69, -20, 108, 72, -16]),
        ("house.upper.room.room0", [100, 69, -20, 103, 72, -16]),
        ("house.upper.room.room1", [105, 69, -20, 108, 72, -16]),
        ("house.chimney", [100, 73, -20, 101, 73, -16]),
    ]
    assert all(item["tags"] == ["plan"] and item["color"] == "cyan" for item in items)


def test_save_layout_depth_and_part_of_a_plan(plugin, run):
    assert run(HOUSE + "    save_layout(plan, depth=1)", *ORIGIN) == 0
    assert saved_names(plugin) == ["house", "house.ground_floor", "house.upper"]
    assert run(HOUSE + "    save_layout(plan[upper], depth=0)", *ORIGIN) == 0
    assert saved_names(plugin) == ["house.upper"]


@pytest.mark.parametrize("change, error", [
    ("house.add('ground_floor', dy=1)",
     "The parts 'house/Ground Floor' and 'house/ground_floor' would both be the region "
     "'house.ground_floor'"),
    ("house.add('Ground:Floor', dy=1)",
     "The parts 'house/Ground Floor' and 'house/Ground:Floor' would both be the region "
     "'house.ground_floor'"),
    ("house.add('客廳', dy=1)", "The part 'house/客廳' cannot name a region"),
    ("house.name = 'h' * 60", "Shorten the part names"),
])
def test_save_layout_refuses_names_it_cannot_map(plugin, run, capsys, change, error):
    assert run(HOUSE + f"    {change}\n    save_layout(house.solve())", *ORIGIN) == 1
    assert error in capsys.readouterr().err
    assert edits(plugin) == []
