"""place_array and get_array against the fake plugin, which holds the world by position."""
import pytest

ORIGIN = ["--origin", "100", "64", "-20"]


def _cells(commit):
    return {(x, y, z): commit["states"][i] for x, y, z, i in commit["cells"]}


def test_place_array_places_only_what_differs(plugin, run, capsys):
    plugin.world[(101, 64, -19)] = "minecraft:stone"
    plugin.world[(102, 64, -20)] = "minecraft:glass"
    status = run("""
        import numpy as np
        from buildex import *
        cells = np.zeros((30, 2, 3), np.int64)
        cells[1, 0, 1] = 1                    # stone is there already
        cells[0, 0, 0] = 1
        cells[29, 1, 2] = 1                   # in another section
        cells[2, 0, 0] = 2                    # None: the glass stays
        assert place_array(cells, ["air", "stone", None]) == 2
        # A cell this run placed is placed over, though the world still holds the wanted block.
        assert place_array(cells * 0, ["air"], at=(0, 0, 0)) == 4
        assert get_block(0, 0, 0).is_air and get_block(1, 0, 1).is_air
        with mirror("x", at=-1):
            assert place_array(np.zeros((1, 1, 1), int), ["air"], at=(5, 5, 5)) == 2
        try:
            place_array(np.full((1, 1, 1), 3), ["air", "stone"])
        except ValueError as error:
            print(error)
    """, *ORIGIN)
    out = capsys.readouterr()
    assert status == 0, out.err
    assert "The array has the index 3, but the palette has 2 entries (0 to 1)" in out.out


@pytest.mark.parametrize("turns", [0, 1, 2, 3])
def test_an_array_read_from_a_turned_box_places_the_same_blocks_elsewhere(plugin, run, turns, capsys):
    plugin.world.update({
        (105, 64, -13): "minecraft:oak_wall_sign[facing=east,waterlogged=false]",
        (99, 65, -18): "minecraft:stone",
        (100, 63, -30): "minecraft:glass"})
    status = run(f"""
        from buildex import *
        with offset(3, 0, 2, turns={turns}):
            box = Box(-20, -1, -15, 17, 1, 16)
            cells, palette = get_array(box)
            assert cells.shape == box.size
            for x, y, z in [(0, 0, 0), *((r["x"], r["y"], r["z"]) for r in box.blocks()
                                         if not r["state"].startswith("minecraft:air"))]:
                assert palette[cells[tuple(int(n - m) for n, m in zip((x, y, z), box.min))]] == get_block(x, y, z)
            assert place_array(cells, palette, at=box.min) == (1 if any(b.data for b in palette) else 0)
            place_array(cells, palette, at=(-20, 99, -15))
    """, *ORIGIN)
    assert status == 0, capsys.readouterr().err
    placed = {at: state for at, state in _cells(plugin.commits[-1]).items() if at[1] > 100}
    assert placed == {(105, 164, -13): "minecraft:oak_wall_sign[facing=east,waterlogged=false]",
                      (99, 165, -18): "minecraft:stone", (100, 163, -30): "minecraft:glass"}
