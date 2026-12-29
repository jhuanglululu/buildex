"""`buildex slice` and `buildex check` on captures of small scenes in the fake world."""
import pytest

from buildex.cli import main

BOX = ["--box", "0", "60", "0", "9", "67", "6"]


@pytest.fixture
def look(plugin, capsys):
    """look(cells, *argv, data={}): capture a stone floor at y 60 with these cells and their
    block-entity data on it, run the command and return its status and lines."""
    def look(cells, *argv, data={}):
        plugin.world = {(x, 60, z): "minecraft:stone" for x in range(10) for z in range(7)}
        plugin.world.update({at: "minecraft:" + state for at, state in cells.items()})
        plugin.block_entities = dict(data)
        assert main(["capture", "scene", *BOX]) == 0
        capsys.readouterr()
        status = main([argv[0], "scene", *argv[1:]])
        return status, capsys.readouterr().out.splitlines()
    return look


def test_a_slice_has_the_world_the_way_up_and_round(look):
    cells = {(2, 61, 1): "stone", (3, 62, 1): "sand", (9, 61, 6): "glass"}
    assert look(cells, "slice", "--y", "61") == (0, [
        "scene  y 61  across: x 0 .. 9 (west to east)  down: z (north to south)",
        "  0", "  |",
        "0 ..........", "1 ..s.......", "2 ..........", "3 ..........", "4 ..........",
        "5 ..........", "6 .........g",
        "  s  stone 1", "  g  glass 1"])
    _, lines = look(cells, "slice", "--z", "1")
    assert lines[3:11] == ["67 ..........", "66 ..........", "65 ..........", "64 ..........",
                           "63 ..........", "62 ...S......", "61 ..s.......", "60 ssssssssss"]
    _, lines = look(cells, "slice", "--x", "9")
    assert lines[0].endswith("across: z 0 .. 6 (north to south)  down: y (top to bottom)")
    assert lines[9] == "61 ......g"


FENCE = "oak_fence[east={},north=false,south=false,waterlogged=false,west={}]"


@pytest.mark.parametrize("cells, found", [
    ({(4, 64, 3): "stone", (5, 64, 3): "glass", (4, 62, 2): "stone"},
     ["floating  2", "  2 blocks (glass 1, stone 1):  4 64 3 .. 5 64 3", "  1 block (stone 1):  4 62 2"]),
    # On the floor, and out of the capture's side.
    ({(4, 61, 3): "stone", (0, 64, 3): "stone", (1, 64, 3): "stone"}, []),
    # A pool with one side missing, and a torch in the way of the water.
    ({(4, 61, 3): "water[level=0]", (3, 61, 3): "stone", (4, 61, 2): "stone", (4, 61, 4): "stone",
      (5, 61, 3): "torch"}, ["leak  1", "  water would flow east:  4 61 3"]),
    # Water at its last level goes no further.
    ({(3, 62, 3): "water[level=7]", (3, 61, 3): "stone"}, []),
    ({(4, 62, 3): "sand", (4, 61, 3): "short_grass", (4, 60, 3): "grass_block", (5, 61, 3): "sand"},
     ["falling  1", "  sand  would fall:  4 62 3"]),
    ({(4, 61, 3): "short_grass", (6, 60, 3): "grass_block", (6, 61, 3): "short_grass"},
     ["unsupported  1", "  short_grass  no vegetation ground below:  4 61 3"]),
    ({(2, 62, 2): "torch", (2, 61, 2): "short_grass", (2, 60, 2): "grass_block",
      (6, 61, 2): "oak_wall_sign[facing=east,waterlogged=false]", (5, 61, 2): "stone",
      (6, 61, 4): "oak_wall_sign[facing=south,waterlogged=false]"},
     ["unsupported  2", "  torch  nothing below:  2 62 2",
      "  oak_wall_sign  nothing to the north:  6 61 4"]),
    ({(3, 61, 3): "oak_door[facing=east,half=lower,open=false]",
      (5, 61, 3): "oak_door[facing=east,half=lower,open=false]",
      (5, 62, 3): "oak_door[facing=east,half=upper,open=false]"},
     ["half  1", "  oak_door  without its upper half:  3 61 3"]),
    ({(3, 61, 3): FENCE.format("true", "false"), (4, 61, 3): FENCE.format("false", "true"),
      (6, 61, 3): FENCE.format("false", "false"), (7, 61, 3): FENCE.format("false", "true")},
     ["unconnected  1", "  oak_fence  not joined to its neighbors as the game would:  6 61 3"]),
])
def test_check_finds_what_is_wrong_and_only_that(look, cells, found):
    status, lines = look(cells, "check")
    assert [line for line in lines if not line.startswith("nothing found: ")] == found
    assert status == (1 if found else 0)


def _says(front, back='""'):
    """A sign's block-entity data with these SNBT text components as the first lines."""
    side = '{{color:"black",has_glowing_text:0b,messages:[{},"","",""]}}'.format
    return {"clientSnbt": f"{{back_text:{side(back)},front_text:{side(front)},is_waxed:0b}}"}


STANDING = "oak_sign[rotation=0,waterlogged=false]"
WALL = "oak_wall_sign[facing=south,waterlogged=false]"
HANGING = "oak_hanging_sign[attached=false,rotation=0,waterlogged=false]"
WALL_HANGING = "oak_wall_hanging_sign[facing=south,waterlogged=false]"


# Widths: "A" and most letters take 6 pixels, "i" 2, a space 4, a Chinese letter 9.
@pytest.mark.parametrize("state, data, found", [
    (STANDING, _says('""', '" "'), ["empty"]),
    (STANDING, _says('"Inn"'), ["empty on the back"]),
    (STANDING, _says('""', '"Inn"'), ["empty on the front"]),
    (WALL, _says('"Inn"'), []),
    (WALL, _says('""', '"Inn"'), ["empty on the front"]),
    (HANGING, _says('"Inn"'), ["empty on the back"]),
    (WALL_HANGING, _says('"Inn"'), ["empty on the back"]),
    (WALL, _says(f'"{"A" * 15}"'), []),
    (WALL, _says(f'"{"A" * 15}   "'), []),
    (WALL, _says(f'"{"A" * 15}i"'), [f'"{"A" * 15}i" on line 1 of the front is 2 pixels too wide']),
    (WALL, _says('"Inn"', f'"{"A" * 40}"'), []),
    (WALL_HANGING, _says('"Inn"', '"冒險者公會大廳"'),
     ['"冒險者公會大廳" on line 1 of the back is 3 pixels too wide']),
    # Bold from a component, inherited by what follows it, and from a formatting code.
    (WALL, _says('{text:"AAAAAAA",bold:1b,extra:["AAAAAA"]}'),
     ['"AAAAAAAAAAAAA" on line 1 of the front is 1 pixel too wide']),
    (WALL, _says('"§lAAAAAAAAAAAAA"'), ['"AAAAAAAAAAAAA" on line 1 of the front is 1 pixel too wide']),
    # Only the game knows what a translation says: it is some text, of unknown width.
    (WALL, _says('{translate:"block.minecraft.waxed_weathered_cut_copper_stairs"}'), []),
    (WALL, _says(f'["{"A" * 16}",{{translate:"a.b"}}]'),
     [f'"{"A" * 16}..." on line 1 of the front is at least 6 pixels too wide']),
    # Without the client's tag there are the lines a script writes, or nothing to go by.
    (WALL, {"clientSnbt": "{}", "front": {"lines": ["", "A" * 16, "", ""]}, "back": {"lines": [""] * 4}},
     [f'"{"A" * 16}" on line 2 of the front is 6 pixels too wide']),
    (STANDING, {"clientSnbt": "{}"}, []),
])
def test_check_reads_signs(look, state, data, found):
    at = (4, 61, 3)
    status, lines = look({at: state}, "check", "--only", "sign", data={at: data})
    name = state.partition("[")[0]
    assert lines == ([f"sign  {len(found)}", *(f"  {name}  {what}:  4 61 3" for what in found)]
                     if found else ["nothing found: sign"])
    assert status == (1 if found else 0)


def test_only_and_limit(look):
    sands = {(x, 63, 3): "sand" for x in range(1, 9)}
    status, lines = look(sands, "check", "--only", "falling,leak", "--limit", "2")
    assert (status, lines) == (1, ["falling  8", "  8 x sand  would fall:  1 63 3,  2 63 3, ... (--limit 8)",
                                   "nothing found: leak"])
