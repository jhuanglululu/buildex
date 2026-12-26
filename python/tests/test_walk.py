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
def walk(plugin, capsys):
    """walk(rows): the rows of a corridor from its top to y 60, walked from A to B, which are
    where the feet are."""
    def walk(*rows):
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
