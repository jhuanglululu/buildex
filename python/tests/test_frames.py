"""offset(turns=): a turned frame places, reads and copies as the record helper rotated() moves
records, so everything drawn inside looks the same from its own front."""
import pytest

ORIGIN = ["--origin", "100", "64", "-20"]

PIECE = """
    from buildex import *

    def piece():
        with region(Box(-3, 0, -3, 6, 3, 6)):
            fill(Box(0, 0, 0, 3, 0, 1) - Box(1, 0, 0, 1, 0, 0), "stone")
            place_block(1, 1, 0, Block("oak_wall_sign", facing="north"))
            with mirror("x", at=2.5):
                place_block(1, 2, 0, Block("oak_wall_sign", facing="west"))
            with mirror("z", at=1):
                place_block(0, 3, 0, Block("oak_fence", north=True, east=True))
            with symmetry(4, around=(0.5, 0.5)):
                place_block(2, 1, 1, Block("oak_wall_sign", facing="east"))
            with repeat(3, 2, 0, 1):
                place_block(-1, 0, 3, "glass")
"""


def _cells(plugin):
    commit = plugin.commits[-1]
    return {(x, y, z): commit["states"][i] for x, y, z, i in commit["cells"]}


@pytest.mark.parametrize("turns", [1, 2, 3, -1])
def test_a_piece_in_a_turned_frame_is_the_piece_rotated(plugin, run, turns):
    from buildex import rotated
    assert run(PIECE + "\n    piece()\n", "--origin", "0", "64", "0") == 0
    flat = [dict(x=x, y=y, z=z, state=state) for (x, y, z), state in _cells(plugin).items()]
    assert run(PIECE + f"""
    with offset(4, 1, 0), offset(1, 0, 5, turns={turns}):
        piece()
    """, "--origin", "0", "64", "0") == 0
    expected = {(r["x"] + 5, r["y"] + 1, r["z"] + 5): r["state"] for r in rotated(flat, turns)}
    assert _cells(plugin) == expected


def test_reads_masks_and_boxes_of_a_turned_frame_are_in_that_frame(plugin, run, capsys):
    status = run("""
        from buildex import *

        place_block(5, 0, 7, Block("oak_wall_sign", facing="east"))
        outer = Box(4, 0, 5, 5, 0, 8)
        with offset(5, 0, 5, turns=1):
            # North of this frame is the outer east, and its east the outer south.
            assert get_block(2, 0, 0).props["facing"] == "north"
            inner = Box(0, 0, 0, 3, 0, 1)
            assert inner == outer and outer.contains(inner) and len(inner & outer) == 8
            assert [r["state"] for r in inner.blocks()] == [r["state"] for r in get_blocks(inner)]
            with offset(0, 0, 0, turns=3):
                assert get_block(0, 0, 2).props["facing"] == "east"
            seen = []
            with mask(lambda x, y, z, now: seen.append((x, z, now.props.get("facing")))):
                fill(Box(2, 0, 0, 2, 0, 0), "stone")
            assert seen == [(2, 0, "north")]
        sign = [r for r in inner.blocks() if "sign" in r["state"]]
        assert [(r["x"], r["z"]) for r in sign] == [(2, 0)] and "facing=north" in sign[0]["state"]
        assert fill(inner, "stone") == 8
    """, *ORIGIN)
    assert status == 0, capsys.readouterr().err
    assert set(_cells(plugin)) == {(x, 64, z) for x in (104, 105) for z in range(-15, -11)}
