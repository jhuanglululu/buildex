"""The record helpers rotated() and mirrored() with half centres and planes."""
import pytest

from buildex import mirrored, rotated

STONE = [{"x": 1, "y": 64, "z": 0, "state": "minecraft:stone"},
         {"x": 3, "y": 64, "z": 0, "state": "minecraft:stone"}]


def _positions(records):
    positions = [(r["x"], r["y"], r["z"]) for r in records]
    assert all(type(n) is int for p in positions for n in p)
    return positions


def test_half_centre_and_half_plane_give_integer_positions():
    assert _positions(rotated(STONE, 1, around=(0.5, 0.5))) == [(1, 64, 1), (1, 64, 3)]
    assert _positions(rotated(STONE, 2, around=(0.5, 64, 0))) == [(0, 64, 0), (-2, 64, 0)]
    assert _positions(mirrored(STONE, "x", at=0.5)) == [(0, 64, 0), (-2, 64, 0)]
    assert _positions(mirrored(STONE, "z", at=2.5)) == [(1, 64, 5), (3, 64, 5)]


def test_centres_and_planes_between_halves_are_refused():
    with pytest.raises(ValueError, match="two integers or two halves"):
        rotated(STONE, 1, around=(0.5, 0))
    with pytest.raises(ValueError, match=r"at must be an integer or a half \(n.5\), got 0.25"):
        mirrored(STONE, "x", at=0.25)
    with pytest.raises(TypeError, match="around x must be an integer or a half"):
        rotated(STONE, 1, around=("1", 0))
