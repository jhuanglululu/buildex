"""Volume and Box: set operations, the result-type rule, canonical boxes, frames, and region()
over a Volume."""
import operator

import pytest

from buildex import Box, Volume, mirrored, offset, rotated

ORIGIN = ["--origin", "100", "64", "-20"]


def _ell():
    """An L one block high with arms three blocks thick: x 0..6 by z 0..2 and x 0..2 by z 0..6."""
    return Box(0, 0, 0, 6, 0, 2) | Box(0, 0, 0, 2, 0, 6)


def _cases():
    room = Box(0, 0, 0, 8, 4, 6)
    ell = _ell()
    return [
        (room, Box(4, 2, 3, 12, 9, 9)),            # overlapping boxes
        (room, Box(20, 0, 0, 22, 1, 1)),           # disjoint boxes
        (room, room.expanded(-1)),                 # a box inside another
        (ell, Box(1, 0, 1, 4, 0, 4)),              # an L and a box across its corner
        (ell, ell.mirrored("x", at=3)),            # two Ls
        (ell, Volume()),                           # the empty volume
    ]


def test_operators_and_methods_give_the_set_operations_on_positions():
    for a, b in _cases():
        pa, pb = set(a), set(b)
        for op, method, expected in ((operator.or_, a.union, pa | pb),
                                     (operator.and_, a.intersection, pa & pb),
                                     (operator.sub, a.difference, pa - pb),
                                     (operator.xor, None, pa ^ pb)):
            result = op(a, b)
            assert set(result) == expected, (a, b, op)
            assert len(result) == len(expected) == len(list(result))
            if method is not None:
                assert method(b) == result
        lo, hi = (a | b).bounds.expanded(1).min, (a | b).bounds.expanded(1).max
        for p in Box(*lo, *hi):
            assert (p in a) == (p in pa) and a.contains(*p) == (p in pa)
        assert a.overlaps(b) == bool(pa & pb)
        assert a.contains(b) == (pb <= pa)


def test_methods_take_several_volumes():
    room, ell = Box(0, 0, 0, 8, 0, 6), _ell()
    door = Box(4, 0, 6, 4, 0, 6)
    assert set(room.union(ell, door, Box(9, 0, 0, 9, 0, 0))) == (
        set(room) | set(ell) | {(9, 0, 0)})
    assert set(room.intersection(ell, Box(0, 0, 0, 1, 0, 9))) == (
        set(room) & set(ell) & set(Box(0, 0, 0, 1, 0, 9)))
    assert set(room.difference(ell, door)) == set(room) - set(ell) - {(4, 0, 6)}


def test_a_result_that_is_one_box_is_a_box_and_anything_else_a_volume():
    a, b = Box(0, 0, 0, 4, 4, 4), Box(2, 2, 2, 9, 9, 9)
    assert type(a & b) is Box and a & b == Box(2, 2, 2, 4, 4, 4)
    assert type(Box(0, 0, 0, 3, 0, 0) | Box(0, 0, 1, 3, 0, 1)) is Box
    assert Box(0, 0, 0, 3, 0, 0) | Box(0, 0, 1, 3, 0, 1) == Box(0, 0, 0, 3, 0, 1)
    assert type(Volume(a)) is Box and Volume(a) == a
    assert type(a - a.expanded(-1)) is Volume
    assert type(_ell().expanded(east=-3)) is Box

    disjoint = a & Box(20, 0, 0, 21, 1, 1)
    assert type(disjoint) is Volume and not disjoint and len(disjoint) == 0
    assert disjoint == Volume() and a.intersection(Box(20, 0, 0, 21, 1, 1)) == Volume()
    shrunk = Box(0, 0, 0, 2, 2, 2).expanded(-2)
    assert type(shrunk) is Volume and shrunk == Volume()
    assert Volume().bounds is None and Volume().boxes == [] and list(Volume()) == []


def test_equal_volumes_have_the_same_boxes_and_hash_however_they_were_built():
    built = [
        _ell(),
        Box(0, 0, 0, 2, 0, 6) | Box(0, 0, 0, 6, 0, 2),
        Volume(Box(0, 0, 3, 2, 0, 6), Box(3, 0, 0, 6, 0, 2), Box(0, 0, 0, 2, 0, 2)),
        Box(0, 0, 0, 6, 0, 6) - Box(3, 0, 3, 6, 0, 6),
        (Box(0, 0, 0, 6, 0, 6) - Box(3, 0, 3, 9, 0, 9)) | Box(1, 0, 1, 2, 0, 2),
    ]
    with offset(5, 0, 0):
        built.append(Box(-5, 0, 0, 1, 0, 2) | Box(-5, 0, 0, -3, 0, 6))
    first = built[0]
    for volume in built:
        assert volume == first and hash(volume) == hash(first)
        assert volume.boxes == first.boxes
    assert len(set(built)) == 1
    assert first != first.shifted(1, 0, 0)

    boxes = first.boxes
    assert sum(len(box) for box in boxes) == len(first) == 33
    assert Volume(*boxes) == first
    assert not any(p.overlaps(q) for i, p in enumerate(boxes) for q in boxes[i + 1:])


def test_boxes_of_a_wall_with_a_doorway_cut_through_it():
    room, door = Box(0, 0, 0, 8, 4, 6), Box(4, 1, 6, 4, 2, 6)
    left, right = (room.face("south") - door.expanded(0, 9, 0)).boxes
    assert (left, right) == (Box(0, 0, 6, 3, 4, 6), Box(5, 0, 6, 8, 4, 6))


def test_a_result_is_in_the_frame_of_the_left_operand():
    outer = Box(0, 0, 0, 2, 0, 0)
    with offset(10, 0, 0):
        inner = Box(-7, 0, 0, -7, 0, 0)            # (3, 0, 0) of the outer frame
        joined = outer | inner
        reversed_ = inner | outer
        built = Volume(inner, outer)
    assert joined.bounds.min == (0, 0, 0) and (3, 0, 0) in joined
    assert reversed_.bounds.min == (-10, 0, 0) and (-7, 0, 0) in reversed_
    assert built.bounds.min == (-10, 0, 0)
    assert joined == reversed_ == built == Box(0, 0, 0, 3, 0, 0)


def test_expanded_grows_and_shrinks_a_volume_that_is_not_a_box():
    ell = _ell()
    grown = ell.expanded(1, 0, 1)
    assert grown == Box(-1, 0, -1, 7, 0, 3) | Box(-1, 0, -1, 3, 0, 7) and len(grown) == 65
    assert ell.expanded(-1, 0, -1) == Box(1, 0, 1, 5, 0, 1) | Box(1, 0, 1, 1, 0, 5)
    assert ell.expanded(east=-3) == Box(0, 0, 0, 3, 0, 2)
    assert ell.expanded(north=1, south=-1) == ell.shifted(0, 0, -1)
    assert ell.expanded(-2, 0, -2) == Volume()
    assert ell.expanded(-1) == Volume()            # one block high
    assert grown.expanded(-1, 0, -1) == ell


def test_layer_is_the_slice_at_a_height_inside_the_bounds():
    stack = Box(0, 0, 0, 2, 0, 2) | Box(0, 2, 0, 0, 3, 0)
    assert stack.layer(0) == Box(0, 0, 0, 2, 0, 2)
    assert stack.layer(1) == Volume()
    assert stack.layer(3) == Box(0, 3, 0, 0, 3, 0)
    assert stack.layers() == [Box(0, 0, 0, 2, 0, 2), Volume(), Box(0, 2, 0, 0, 2, 0),
                              Box(0, 3, 0, 0, 3, 0)]
    for volume, y in ((stack, 4), (stack, -1), (Volume(), 0)):
        with pytest.raises(ValueError, match=f"y={y} is outside"):
            volume.layer(y)
    assert Volume().layers() == []


def test_positions_run_x_fastest_then_z_then_y_across_the_whole_volume():
    volume = Volume(Box(0, 0, 0, 0, 0, 1), Box(2, 0, 0, 2, 0, 0), Box(1, 1, 0, 1, 1, 0))
    assert list(volume) == [(0, 0, 0), (2, 0, 0), (0, 0, 1), (1, 1, 0)]


def test_rotated_and_mirrored_move_positions_like_the_record_helpers():
    ell = _ell() | Box(5, 1, 0, 6, 1, 0)
    records = [{"x": x, "y": y, "z": z, "state": "minecraft:stone"} for x, y, z in ell]
    for moved, helper in ((ell.rotated(1), rotated(records, 1)),
                          (ell.rotated(3, around=(0.5, 2.5)),
                           rotated(records, 3, around=(0.5, 2.5))),
                          (ell.mirrored("x", at=0.5), mirrored(records, "x", at=0.5)),
                          (ell.mirrored("z", at=2), mirrored(records, "z", at=2))):
        assert set(moved) == {(r["x"], r["y"], r["z"]) for r in helper}
    assert _ell().rotated(1) == Box(-2, 0, 0, 0, 0, 6) | Box(-6, 0, 0, 0, 0, 2)


def test_rotated_and_mirrored_refuse_the_same_arguments_on_any_volume():
    for volume in (Box(0, 0, 0, 3, 0, 3), _ell(), Volume()):
        with pytest.raises(ValueError, match="two integers or two halves"):
            volume.rotated(1, around=(0.5, 0))
        with pytest.raises(ValueError, match=r"at must be an integer or a half \(n.5\), got 0.25"):
            volume.mirrored("x", at=0.25)
        with pytest.raises(ValueError, match="axis must be 'x' or 'z'"):
            volume.mirrored("y")


def test_operands_that_are_not_volumes_raise_type_error():
    box = Box(0, 0, 0, 1, 1, 1)
    for op in (operator.or_, operator.and_, operator.sub, operator.xor):
        with pytest.raises(TypeError):
            op(box, (0, 0, 0))
    for call in (lambda: box.union(3), lambda: box.intersection(box, "a"),
                 lambda: box.difference(None), lambda: Volume(box, 3),
                 lambda: box.overlaps([0, 0, 0]), lambda: box in _ell(),
                 lambda: box.contains(0.5, 0, 0), lambda: _ell().contains(0, 0.5, 0)):
        with pytest.raises(TypeError):
            call()


def test_region_over_a_volume_restricts_placements_to_its_positions(plugin, run, capsys):
    status = run("""
        from buildex import Box, Volume, RegionError, mirror, place_block, region

        ell = Box(0, 0, 0, 6, 0, 2) | Box(0, 0, 0, 2, 0, 6)
        with region(ell):
            place_block(6, 0, 2, "stone")
            try:
                place_block(4, 0, 4, "stone")
            except RegionError as error:
                print(error)
        with region(ell, violation="skip"):
            print(place_block(1, 0, 6, "glass"), place_block(6, 0, 6, "glass"))
            with mirror("x", at=1.5):              # copies at x' = 3 - x
                print(place_block(0, 0, 5, "oak_planks"), place_block(1, 0, 0, "oak_planks"))
        with region(Volume(), violation="skip"):
            print(place_block(0, 1, 0, "glass"))
        try:
            with region(Volume()):
                place_block(0, 1, 0, "glass")
        except RegionError as error:
            print(error)
    """, *ORIGIN)
    assert status == 0
    assert capsys.readouterr().out.splitlines()[:5] == [
        "place_block(4, 0, 4) is outside region of 2 boxes within (0, 0, 0)-(6, 0, 6)",
        "1 0",
        "1 2",
        "0",
        "place_block(0, 1, 0) is outside an empty region",
    ]
    commit = plugin.commits[0]
    cells = {(x, y, z): commit["states"][i] for x, y, z, i in commit["cells"]}
    assert cells == {(106, 64, -18): "minecraft:stone", (101, 64, -14): "minecraft:glass",
                     (100, 64, -15): "minecraft:oak_planks", (101, 64, -20): "minecraft:oak_planks",
                     (102, 64, -20): "minecraft:oak_planks"}
