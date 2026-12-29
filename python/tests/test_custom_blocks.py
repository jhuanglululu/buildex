"""A server's custom blocks in scripts, `buildex check` and captures."""
import pytest

from buildex.cli import main
from fake_plugin import CATALOG, _entry

SIDES = ["north", "east", "south", "west"]
_FURNACE = _entry("minecraft:furnace", {"facing": SIDES, "lit": ["false", "true"]}, sturdy="all")
_ORE = {**_entry("better_ores:jade_ore", sturdy="all"),
        "looks_like": {"better_ores:jade_ore": "minecraft:stone"}}
_MACHINE = _entry("rpg:machine", {"charge": ["0", "1"], "facing": SIDES}, sturdy="all")
_MACHINE["looks_like"] = {
    f"rpg:machine[charge={charge},facing={side}]": f"minecraft:furnace[facing={side},lit=false]"
    for charge in "01" for side in SIDES}
# Named as a vanilla block that carries data.
_SIGN = {**_entry("rpg:shop_sign"), "looks_like": {"rpg:shop_sign": "minecraft:stone"}}

_DUST = {**_entry("rpg:dust", sturdy="all"), "looks_like": {"rpg:dust": "minecraft:sand"}}


@pytest.fixture
def custom(plugin):
    plugin.script("catalog", {"hash": "ab" * 16, "banner_patterns": [],
                              "blocks": [*CATALOG, _FURNACE, _ORE, _MACHINE, _SIGN, _DUST]})
    return plugin


def test_a_script_places_and_reads_custom_blocks(custom, run, capsys):
    custom.world[(0, 64, 5)] = "better_ores:jade_ore"
    assert run("""
        from buildex import Block, catalog, get_block, place_block
        place_block(0, 0, 0, "better_ores:jade_ore")
        place_block(1, 0, 0, Block("rpg:machine", facing="east"))
        place_block(2, 0, 0, "rpg:shop_sign")
        found = get_block(0, 0, 5)
        print(found, found.name, found.data)
        print([entry["id"] for entry in catalog.query("jade")])
    """, "--origin", "0", "64", "0") == 0
    assert custom.world[(0, 64, 0)] == "better_ores:jade_ore"
    assert custom.world[(1, 64, 0)] == "rpg:machine[charge=0,facing=east]"
    assert custom.world[(2, 64, 0)] == "rpg:shop_sign"
    assert "data" not in custom.commits[0]
    out = capsys.readouterr().out
    assert "better_ores:jade_ore better_ores:jade_ore None" in out
    assert "['better_ores:jade_ore']" in out


def test_a_turned_custom_block_is_the_state_whose_look_is_turned(custom, run, capsys):
    assert run("""
        from buildex import Block
        machine = Block("rpg:machine", charge=1)
        print(machine.rotated(1))
        print(machine.mirrored("z"))
        print(Block("better_ores:jade_ore").rotated(3))
    """, "--origin", "0", "64", "0") == 0
    assert capsys.readouterr().out.splitlines()[:3] == [
        "rpg:machine[charge=1,facing=east]", "rpg:machine[charge=1,facing=south]",
        "better_ores:jade_ore"]


def test_a_fence_joins_a_custom_block_as_what_it_looks_like(custom, run):
    assert run("""
        from buildex import place_block, update
        place_block(1, 0, 0, "better_ores:jade_ore")
        with update():
            place_block(0, 0, 0, "oak_fence")
    """, "--origin", "0", "64", "0") == 0
    assert "east=true" in custom.world[(0, 64, 0)]
    assert custom.world[(1, 64, 0)] == "better_ores:jade_ore"


def test_check_expects_no_reaction_of_a_custom_block(custom, capsys):
    custom.world.update({(x, 60, z): "minecraft:stone" for x in range(5) for z in range(5)})
    custom.world.update({(2, 62, 2): "rpg:dust", (1, 62, 1): "minecraft:sand"})
    assert main(["capture", "scene", "--box", "0", "60", "0", "4", "64", "4"]) == 0
    capsys.readouterr()
    assert main(["check", "scene", "--only", "falling"]) == 1
    assert capsys.readouterr().out.splitlines() == ["falling  1", "  sand  would fall:  1 62 1"]


def test_check_reads_no_custom_block_as_a_sign(custom, capsys):
    blank = {"lines": ["", "", "", ""], "color": "black", "glowing": False}
    for x, state in enumerate(("rpg:shop_sign", "minecraft:oak_sign[rotation=0,waterlogged=false]")):
        custom.world[(x, 61, 0)] = state
        custom.block_entities[(x, 61, 0)] = {"front": blank, "back": blank, "waxed": False}
    assert main(["capture", "scene", "--box", "0", "60", "0", "4", "64", "4"]) == 0
    capsys.readouterr()
    assert main(["check", "scene", "--only", "sign"]) == 1
    assert capsys.readouterr().out.splitlines() == ["sign  1", "  oak_sign  empty:  1 61 0"]


def test_an_unknown_custom_block_is_refused(custom, run, capsys):
    assert run("""
        from buildex import place_block
        place_block(0, 0, 0, "rpg:lamp")
    """, "--origin", "0", "64", "0") != 0
    assert "Unknown block id: rpg:lamp" in capsys.readouterr().err
    assert custom.commits == []
