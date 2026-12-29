"""`buildex walk` in corridors one block wide, drawn from the side."""
import pytest

from buildex.cli import main

FULL = [[0, 0, 0, 1, 1, 1]]
BLOCKS = {
    " ": ("air", []),
    "#": ("stone", FULL),
    "_": ("oak_slab[type=bottom]", [[0, 0, 0, 1, 0.5, 1]]),
    # Rising to the east.
    "/": ("oak_stairs[facing=east,half=bottom,shape=straight]", [[0, 0, 0, 1, 0.5, 1], [0.5, 0.5, 0, 1, 1, 1]]),
    "f": ("oak_fence[east=false]", [[0.375, 0, 0.375, 0.625, 1.5, 0.625]]),
    "D": ("oak_door[facing=west,half=lower,open=false]", [[0, 0, 0, 0.1875, 1, 1]]),
    "I": ("iron_door[facing=west,half=lower,open=false]", [[0, 0, 0, 0.1875, 1, 1]]),
    # A ladder on the block to the east, and a closed trapdoor level with the floor.
    "H": ("ladder[facing=west]", [[0.8125, 0, 0, 1, 1, 1]]),
    "T": ("oak_trapdoor[half=top,open=false]", [[0, 0.8125, 0, 1, 1, 1]]),
    "w": ("water[level=0]", []),
    "l": ("lava[level=0]", []),
}
TAGS = {"oak_door": ["doors"], "iron_door": ["doors"], "ladder": ["climbable"], "oak_trapdoor": ["trapdoors"]}


@pytest.fixture
def corridor(plugin, capsys):
    """corridor(rows): captures the rows of a corridor, from its top to y 60, as `way`; returns
    the eyes of a player whose feet are at each letter A and B."""
    def corridor(*rows):
        ends = {}
        plugin.world = {}
        for y, row in zip(range(59 + len(rows), 59, -1), rows):
            for x, mark in enumerate(row):
                if mark in "AB":
                    ends[mark] = [str(x + 0.5), str(y + 1.62), "0.5"]
                else:
                    plugin.world[(x, y, 0)] = "minecraft:" + BLOCKS[mark][0]
        plugin.collision = {"minecraft:" + state: shape for state, shape in BLOCKS.values()}
        plugin.script("catalog", {"hash": "ab", "banner_patterns": [], "blocks": [
            {"id": "minecraft:" + name, "tags": ["minecraft:" + tag for tag in tags]}
            for name, tags in TAGS.items()]})
        assert main(["capture", "way", "--box", "0", "60", "0", str(len(rows[0]) - 1),
                     str(59 + len(rows)), "0"]) == 0
        capsys.readouterr()
        return ends
    return corridor


@pytest.fixture
def walk(corridor, capsys):
    """walk(rows): what is printed for the walk from A to B."""
    def walk(*rows):
        ends = corridor(*rows)
        status = main(["walk", "way", "--from", *ends["A"], "--to", *ends["B"]])
        lines = capsys.readouterr().out.splitlines()
        assert status == (0 if "  reached  " in lines[0] else 1)
        return [lines[0].split("  ", 1)[1], *lines[1:]]
    return walk


@pytest.mark.parametrize("rows, steps", [
    (["       ", "A  _  B", "#######"], "6 steps"),                    # over a slab
    (["        ", "      B ", "    /###", "A  /####", "########"], "6 steps"),   # up two stairs
    (["     ", "A D B", "#####"], "4 steps"),                          # a door that opens by hand
    (["A    ", "#    ", "#    ", "#   B", "#####"], "4 steps"),        # down three blocks
    (["      ", "   B  ", "  T###", "  H#  ", "A H#  ", "######"], "6 steps"),    # through a hatch
    (["      ", "   A  ", "##T###", " #H#  ", "  H#  ", "B H#  ", "######"], "7 steps"),   # and down
    (["     ", "AwwwB", "#####"], "4 steps"),                          # water to the knees
])
def test_what_a_player_can_walk(walk, rows, steps):
    assert walk(*rows) == [f"reached  {steps}"]


def test_a_full_block_takes_a_jump_that_is_named(walk):
    assert walk("     ", "     ", "A #B ", "#####") == [
        "reached  3 steps  1 jump", "  jump up to 2 62 0  onto stone"]


@pytest.mark.parametrize("rows, stop", [
    (["     ", "     ", "A f B", "#####"], "east oak_fence at 2 61 0"),
    (["     ", "     ", "  #  ", "A # B", "#####"], "east stone at 2 61 0"),
    (["     ", "  I  ", "A I B", "#####"], "east iron_door at 2 61 0"),
    (["  #  ", "A   B", "#####"], "east stone at 2 62 0"),            # one block of headroom
    (["A    ", "#    ", "#    ", "#    ", "#   B", "#####"], "east a drop"),
    (["     ", " www ", "AwwwB", "#####"], "east water at 1 62 0"),
    (["     ", "A l B", "#####"], "east lava at 2 61 0"),
    # The hatch opens under a low roof.
    (["  #   ", "   B  ", "  T###", "  H#  ", "A H#  ", "######"], "up stone at 2 65 0"),
])
def test_what_stops_a_player_is_named(walk, rows, stop):
    head, *ends = walk(*rows)
    assert head.startswith("not reached")
    assert stop in ends[0], ends


def test_a_place_in_the_floor_counts_as_the_nearest_height_to_stand_at(corridor, capsys):
    corridor("   ", "   ", "###", "###")
    # The feet are at 61.2 and 63: the floor is at 62.
    assert main(["walk", "way", "--from", "0.5", "62.82", "0.5", "--to", "2.5", "64.62", "0.5"]) == 0
    assert capsys.readouterr().out.splitlines() == [
        "0.5 62.82 0.5  taken as 0 62 0, the nearest height to stand at",
        "0.5 62.82 0.5 -> 2.5 64.62 0.5  reached  2 steps"]


def test_a_place_deep_in_a_block_is_refused_with_the_height_to_stand_at(corridor, capsys):
    ends = corridor("  A", "###", "###", "###", "###")
    assert main(["walk", "way", "--from", *ends["A"], "--to", "0.5", "62.62", "0.5"]) == 1
    assert capsys.readouterr().err == (
        "error: A player cannot stand at 0.5 62.62 0.5: stone at 0 61 0 is in the way. The nearest "
        "height to stand at there is 64, with the eyes at 65.62.\n")


def test_places_without_a_way_back_are_printed_in_groups(corridor, capsys):
    ends = corridor("         ",
                    "   A     ",
                    "#  ##   #",
                    "#  ##   #",
                    "#  ##   #",
                    "#  ##   #",
                    "#########")
    start = " ".join(ends["A"])
    assert main(["walk", "way", "--from", start.replace(" ", ","), "--limit", "1"]) == 1
    assert capsys.readouterr().out.splitlines() == [
        f"{start}  7 places can be reached",
        "edge of the capture  north at 3 65 0,  south at 3 65 0",
        "no way back  5 places in 2 groups",
        "  3 places  box 5 61 0 .. 7 61 0:  5 61 0",
        "  ... (--limit 2)"]


@pytest.mark.parametrize("rows, places", [
    # A ladder leads out of the pit; each of its rungs is a place.
    (["     ", "A    ", "##H##", "##H##", "##H##", "##H##", "#####"], 9),
    # A fall of 23 blocks kills.
    (["    ", "A   ", *["## #"] * 23, "####"], 2),
])
def test_every_place_has_a_way_back(corridor, capsys, rows, places):
    ends = corridor(*rows)
    assert main(["walk", "way", "--from", *ends["A"]]) == 0
    head, _, back = capsys.readouterr().out.splitlines()
    assert head.endswith(f"  {places} places can be reached")
    assert back == "every place has a way back"


def test_walk_to_every_region_with_a_tag(plugin, corridor, capsys):
    ends = corridor("       ",
                    "   #   ",
                    "A  # f ",
                    "#######")
    plugin.regions = {name: {"name": name, "box": box, "tags": [tag]} for name, box, tag in (
        ("room", [1, 61, 0, 2, 62, 0], "goal"),
        ("button", [3, 62, 0, 3, 62, 0], "goal"),                   # in the wall
        ("behind", [4, 61, 0, 4, 62, 0], "goal"),
        ("far", [40, 61, 0, 44, 62, 0], "goal"),
        ("last_change.main", [1, 61, 0, 1, 61, 0], "goal"),
        ("room+other", [4, 61, 0, 4, 61, 0], "goal"),               # of a worktree
        ("shed", [4, 61, 0, 4, 61, 0], "other"))}
    assert main(["walk", "way", "--from", *ends["A"], "--to-tag", "goal", "spot"]) == 1
    lines = [line.removeprefix(" ".join(ends["A"]) + " -> ")
             for line in capsys.readouterr().out.splitlines()]
    assert lines == [
        "behind  not reached; 3 places can be",
        "  ends at 2 61 0: north the edge of the capture, east stone at 3 61 0, "
        "south the edge of the capture",
        "button  reached  2 steps",
        "far  outside the capture",
        "room  reached  1 steps"]

    assert main(["walk", "way", "--from", *ends["A"], "--to-tag", "gaol"]) == 1
    assert capsys.readouterr().err == "error: No region on main has the tag gaol; tags: goal, other.\n"
