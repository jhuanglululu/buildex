"""Signs: the builder's refusals, a round trip through `buildex run`, and schematic files."""
import pytest

from buildex import BlockError, Sign, schematics
from buildex import _nbt

BLANK = {"lines": ["", "", "", ""], "color": "black", "glowing": False}


def test_sign_data_has_the_commit_shape():
    sign = Sign(front=["Shop", "open"], back="Closed", color="Red", glowing=True, back_color="blue",
                waxed=True, hanging=True, wall=True, facing="east")
    assert sign == "minecraft:oak_wall_hanging_sign[facing=east]"
    assert sign.data == {
        "front": {"lines": ["Shop", "open", "", ""], "color": "red", "glowing": True},
        "back": {"lines": ["Closed", "", "", ""], "color": "blue", "glowing": True},
        "waxed": True}
    assert (sign.wood, sign.wall, sign.hanging, sign.front[0], sign.back[0]) == (
        "oak", True, True, "Shop", "Closed")
    assert Sign("cherry", rotation=4) == "minecraft:cherry_sign[rotation=4]"
    assert Sign("cherry", rotation=4).data == {"front": BLANK, "back": BLANK, "waxed": False}


@pytest.mark.parametrize("kwargs, message", [
    ({"front": [{"text": "op", "clickEvent": {"action": "run_command", "value": "/op me"}}]},
     "front line 1 must be a plain string, got dict"),
    ({"back": ["a", "b", "c", "d", "e"]}, "back has 5 lines; a side holds at most 4"),
    ({"front": "§cred"}, "formatting sign"),
    ({"front": ["", "a\nb"]}, "front line 2 holds the control character U\\+000A"),
    ({"front": "x" * 257}, "257 characters; at most 256"),
    ({"color": "crimson"}, "Unknown sign color 'crimson'; valid: white, orange"),
])
def test_sign_refuses_anything_but_plain_text(kwargs, message):
    with pytest.raises(BlockError, match=message):
        Sign(**kwargs)


def test_a_placed_sign_reads_back_as_a_sign_and_copies_exactly(plugin, run, capsys):
    status = run("""
        from buildex import Sign, place_block
        place_block(0, 0, 0, Sign(front=["Welcome", "to the", "shop"], back="Closed",
                                  color="lime", glowing=True, rotation=2))
    """, "--origin", "100", "64", "-20")
    assert status == 0
    written = plugin.commits[0]["data"]["0"]
    assert written == {"front": {"lines": ["Welcome", "to the", "shop", ""], "color": "lime", "glowing": True},
                       "back": {"lines": ["Closed", "", "", ""], "color": "lime", "glowing": True},
                       "waxed": False}
    capsys.readouterr()
    status = run("""
        from buildex import Sign, get_block, place_block
        sign = get_block(0, 0, 0)
        assert isinstance(sign, Sign), repr(sign)
        assert sign.front == ("Welcome", "to the", "shop", "") and sign.color == "lime" and sign.glowing
        place_block(0, 0, 0, sign)                      # unchanged: no cell changes
        place_block(1, 0, 0, sign.rotated(1))
    """, "--origin", "100", "64", "-20")
    assert status == 0
    commit = plugin.commits[1]
    cells = {tuple(cell[:3]): (commit["states"][cell[3]], commit["data"].get(str(i)))
             for i, cell in enumerate(commit["cells"])}
    assert cells[(101, 64, -20)] == ("minecraft:oak_sign[rotation=6,waterlogged=false]", written)
    assert capsys.readouterr().out.splitlines()[0].startswith("main cp-2  placed 1  ")


def test_a_saved_sign_is_vanilla_sign_nbt_and_loads_back(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    sign = Sign(front=["a", "b"], back="c", color="red", glowing=True, back_glowing=False, waxed=True)
    schematics.save("sign.schem", [sign.record(0, 0, 0)])
    _, _, entities, _ = schematics.read_file("sign.schem")
    assert entities == {0: {
        "front_text": {"messages": ["a", "b", "", ""], "color": "red", "has_glowing_text": 1},
        "back_text": {"messages": ["c", "", "", ""], "color": "red", "has_glowing_text": 0},
        "is_waxed": 1}}
    assert schematics.load("sign.schem") == [sign.record(0, 0, 0)]


def test_a_worldedit_sign_loads_as_plain_text(tmp_path, monkeypatch):
    """Styles, click and hover events are dropped; files from before 1.21.5 hold JSON strings."""
    monkeypatch.chdir(tmp_path)
    clickable = {"text": "Click", "bold": _nbt.Byte(1),
                 "click_event": {"action": "run_command", "command": "/op me"},
                 "extra": _nbt.List([{"": " me"}, {"translate": "block.minecraft.stone", "fallback": "Stone"}])}
    modern = {"front_text": {"messages": _nbt.List([clickable, {"": "§cred"}, {"text": ""}, {"text": ""}]),
                             "color": "blue", "has_glowing_text": _nbt.Byte(1),
                             "filtered_messages": _nbt.List(["f", "", "", ""])},
              "is_waxed": _nbt.Byte(0)}
    old = {"front_text": {"messages": _nbt.List(['{"text":"Old","clickEvent":{"action":"run_command","value":"/op"}}',
                                                 '""', '""', '"x"']),
                          "color": "black", "has_glowing_text": _nbt.Byte(0)}}
    for data_version, nbt, front in (
            (5023, modern, {"lines": ["Click meStone", "red", "", ""], "color": "blue", "glowing": True}),
            (3953, old, {"lines": ["Old", "", "", "x"], "color": "black", "glowing": False})):
        path = tmp_path / "we.schem"
        schematics.write_file(path, (1, 1, 1), ["minecraft:oak_sign[rotation=0,waterlogged=false]"],
                              {0: ("minecraft:sign", nbt)}, data_version, True)
        assert schematics.load("we.schem")[0]["data"] == {"front": front, "back": BLANK, "waxed": False}
