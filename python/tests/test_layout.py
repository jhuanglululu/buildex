"""buildex.layout: declaring a plan with add(), the solver rules, problems and their fixes,
relations, lookup, frames, and the Volumes a solved plan gives."""
import pytest

import buildex
from buildex import Box, LayoutError, Volume, offset
from buildex.layout import Part, Row, centered, inside, level, touching


# Demo trees ----------------------------------------------------------------------------------
# Trees the layout proposal used as its demos, written with add(). The expected dumps and
# problems in DEMOS were produced by running the proposal on the same trees.

def house(dx=21, dy=None, rooms=4, upper_dy=None):
    house = Part("house", axis="y", dx=dx, dy=dy, dz=13)
    house.add("ground", dy=5, pad={"sides": 1, "down": 1})
    upper = house.add("upper", axis="z", gap=1, dy=upper_dy, pad={"sides": 1, "down": 1})
    upper.add("north_rooms", dz=4).add_row("room", axis="x", count=rooms, gap=1)
    upper.add("corridor", dz=2)
    upper.add("south_rooms").add_row("room", axis="x", count=rooms, gap=1)
    house.add("attic", dy=1)
    return house


def facade(dx):
    front = Part("front", axis="x", dx=dx, dy=5, dz=1)
    bays = front.add("posts_and_bays", pad={"east": 1, "west": 1}).add_row(
        "bay", axis="x", count=4, gap=1)
    bays.item.add("window", dx=1, dy=2, align={"x": "center", "y": 2})
    return front


def door_wall():
    wall = Part("wall", axis="x", dx=17, dy=5, dz=1)
    wall.add_space()
    wall.add("door", dx=2, dy=3)
    wall.add_space()
    return wall


def rhythm():
    wall = Part("wall", axis="x", dx=17, dy=4, dz=1, pad={"east": 1, "west": 1})
    wall.add_row("slot", size=[3, 2], gap=1)
    return wall


def inn(stair_x=2, jetty=1):
    inn = Part("inn", axis="y", dx=25, dz=15)
    ground = inn.add("ground", axis="x", gap=1, dy=5, pad={"sides": 1, "down": 1})
    tavern = ground.add("tavern")
    stair = tavern.add("stair", dx=2, dz=4, dy=4, align={"x": stair_x, "z": "end"})
    tavern.add("hearth", dx=1, dz=3, dy=4, align={"z": "center"})
    tavern.add("rug", dx=3, dz=3, dy=1, align={"z": "center"}, overlap=True)
    ground.add("kitchen", dx=8)
    upper = inn.add("upper", axis="z", gap=1, dy=5, pad={"sides": 1, "down": 1},
                    out={"north": jetty, "south": jetty})
    upper.add("rooms", dz=5).add_row("room", axis="x", count=3, gap=1)
    corridor = upper.add("corridor", dz=3)
    back = upper.add("back", axis="x", gap=1)
    stairhead = back.add("stairhead", dx=4)
    back.add("store")
    return inn.require(inside(stair, stairhead, axes="xz"),
                       level(upper, ground, side="west"),
                       centered(corridor, inn, "z"))


def hall():
    hall = Part("hall", dx=10, dy=4, dz=9)
    hall.add("table", dx=4, dz=3, dy=1, align={"x": "center", "z": "center"})
    hall.add("door_clear", dx=2, dz=3, dy=3, align={"x": "center", "z": "end"})
    hall.add("bench", dx=4, dz=1, dy=1, align={"x": "center", "z": 6})
    return hall


def pair():
    pair = Part("pair", axis="x", dy=2, dz=2)
    pair.add("a", dx=3)
    pair.add_space(2)
    pair.add("b", dx=3)
    return pair.require(touching("a", "b"))


def guild(tower_overlap=False):
    guild = Part("guild", axis="y", dx=20, dz=9)
    guild.add("ground", dy=5).add("tower", dx=5, dz=5, out={"up": 8}, align={"x": "end"},
                                  overlap=tower_overlap)
    upper = guild.add("upper", axis="x", gap=1, dy=5)
    upper.add("office")
    upper.add("maps", dx=6)
    guild.add("roof", dy=3)
    return guild


def plot(group):
    plot = Part("plot", dx=16, dy=4, dz=12)
    house = plot.add("house", axis="z", dx=12, dz=11, dy=4, group=group)
    house.add("main", dz=6)
    house.add("wing", dx=5, align={"x": "end"})
    plot.add("well", dx=2, dz=2, dy=2, align={"x": 1, "z": 8})
    return plot


def yard():
    yard = Part("yard", dx=6, dy=2, dz=10)
    yard.add("trough", dz=3, align={"z": 12})
    return yard


def window_wall():
    wall = Part("wall", axis="x")
    wall.add_space()
    wall.add("win", dx=2)
    wall.add_space()
    return wall


def chimney(out_east=2, dx=2):
    room = Part("room", dx=9, dy=4, dz=7)
    if dx == 2:
        room.add("stack", dx=2, dz=3, out={"east": out_east}, align={"x": "end", "z": "center"})
    else:
        room.add("h", dx=dx, out={"east": out_east}, align={"x": "end"})
    return room


def porch():
    p = Part("p", dx=3, dy=1, dz=12)
    porch = p.add("porch", dx=3, dz=4, dy=1)
    path = p.add("path", dx=3, dz=6, dy=1, align={"z": 3}, overlap=True)
    return p.require(touching(path, porch))


def timber_front(width=17):
    front = Part("front", axis="y", dx=width, dy=11, dz=1)
    front.add("ground", dy=5).add("door", dx=3, dy=3, align={"x": "center"})
    front.add("beam", dy=1)
    bays = front.add("upper", pad={"east": 1, "west": 1}).add_row("bay", axis="x", count=4, gap=1)
    bays.item.add("window", dx=1, dy=2, align={"x": "center", "y": 2})
    return front


def town_plot():
    ground = Part("ground", axis="x", gap=1, dy=6, pad={"sides": 1, "down": 1})
    hall = ground.add("hall")                              # no axis: children placed by align
    hall.add("hearth", dx=2, dy=3, dz=1, align={"x": "center", "z": "end"})
    hall.add("table", dx=4, dy=1, dz=3, align={"x": "center", "z": "center"})
    ground.add("stair", dx=3)
    service = ground.add("service", axis="z", gap=1, dx=6)
    service.add("kitchen")
    service.add("strongroom", dz=5, pad=1)

    upper = Part("upper", axis="z", gap=1, dy=5, pad={"sides": 1, "down": 1})
    upper.add("north_rooms", dz=4).add_row("room", axis="x", count=4, gap=1)
    upper.add("corridor", dz=2)
    south = upper.add("south_rooms", axis="x", gap=1)
    south.add("bath", dx=3)
    south.add_row("bed", size=[6, 5, 3], gap=1)

    attic = Part("attic", axis="x")
    attic.add_space(3)
    attic.add("loft")
    attic.add_space(3)

    house = Part("house", axis="y", dx=25, dz=15)
    for part in (ground, upper, attic):
        house.add(part)

    tower = Part("tower", axis="y", dx=5, dy=16, dz=5, pad={"sides": 1}, align={"z": "center"})
    tower.add("base", dy=4)
    tower.add_row("level", count=3).item.pad = {"down": 1}

    plot = Part("plot", axis="x")
    plot.add(house)
    plot.add_space(2)
    plot.add(tower)
    return plot


def house_facades(plan):
    upper_front = Part("upper_front", pad={"east": 1, "west": 1, "down": 1})
    upper_front.add_row("bay", axis="x", count=4, gap=1).item.add(
        "window", dx=1, dy=2, align={"x": "center", "y": 1})
    ground_front = Part("ground_front", axis="x")
    ground_front.add_space(4)
    ground_front.add("door", dx=3, dy=3, align={"y": 1})
    ground_front.add_space()
    tower_front = Part("tower_front", axis="x")
    tower_front.add_space()
    tower_front.add("door", dx=1, dy=2)
    tower_front.add_space()
    return [upper_front.solve(on=plan["upper"].box.face("north")),
            ground_front.solve(on=plan["ground"].box.face("north")),
            tower_front.solve(on=plan["tower"].box.face("north"))]


# name -> (tree, solve() arguments)
DEMO_TREES = {
    "house_free": (lambda: house(), {}),
    "house_from_floors": (lambda: house(upper_dy=5), {}),
    "house_dy12": (lambda: house(dy=12), {}),
    "house_dx22": (lambda: house(dx=22, dy=12), {}),
    "facade21": (lambda: facade(21), {}),
    "facade23": (lambda: facade(23), {}),
    "facade17": (lambda: facade(17), {}),
    "door_wall": (door_wall, {}),
    "rhythm": (rhythm, {}),
    "inn": (inn, {}),
    "inn_stair6": (lambda: inn(stair_x=6), {}),
    "hall": (hall, {}),
    "pair": (pair, {}),
    "guild": (guild, {}),
    "guild_overlap": (lambda: guild(True), {}),
    "plot": (lambda: plot(False), {}),
    "plot_group": (lambda: plot(True), {}),
    "yard": (yard, {}),
    "window_wall_on": (window_wall, {"on": Box(0, 0, 0, 6, 3, 0)}),
    "chimney": (chimney, {}),
    "out_too_large": (lambda: chimney(dx=1), {}),
    "porch": (porch, {}),
    "timber_front": (timber_front, {}),
    "test_house": (town_plot, {}),
}
# The proposal's dump() of each demo tree that solves, or its problems for one that does not.
# Problems are in this module's wording: add_space() for space(), a row for a repeat, the box
# a plan is solved on.
DEMOS = {
    'house_free': [
        ('house: dy is free and cannot be calculated from its children (free along y: '
         'house/upper). Give house a dy, or give every child along y a size.'),
    ],
    'house_from_floors': """\
house                    21x11x13   0 0 0 .. 20 10 12
  ground                 21x5x13    0 0 0 .. 20 4 12
  upper                  21x5x13    0 5 0 .. 20 9 12
    north_rooms          19x4x4     1 6 1 .. 19 9 4
      room               19x4x4     1 6 1 .. 19 9 4
        room0            4x4x4      1 6 1 .. 4 9 4
        room1            4x4x4      6 6 1 .. 9 9 4
        room2            4x4x4      11 6 1 .. 14 9 4
        room3            4x4x4      16 6 1 .. 19 9 4
    corridor             19x4x2     1 6 6 .. 19 9 7
    south_rooms          19x4x3     1 6 9 .. 19 9 11
      room               19x4x3     1 6 9 .. 19 9 11
        room0            4x4x3      1 6 9 .. 4 9 11
        room1            4x4x3      6 6 9 .. 9 9 11
        room2            4x4x3      11 6 9 .. 14 9 11
        room3            4x4x3      16 6 9 .. 19 9 11
  attic                  21x1x13    0 10 0 .. 20 10 12
""",
    'house_dy12': """\
house                    21x12x13   0 0 0 .. 20 11 12
  ground                 21x5x13    0 0 0 .. 20 4 12
  upper                  21x6x13    0 5 0 .. 20 10 12
    north_rooms          19x5x4     1 6 1 .. 19 10 4
      room               19x5x4     1 6 1 .. 19 10 4
        room0            4x5x4      1 6 1 .. 4 10 4
        room1            4x5x4      6 6 1 .. 9 10 4
        room2            4x5x4      11 6 1 .. 14 10 4
        room3            4x5x4      16 6 1 .. 19 10 4
    corridor             19x5x2     1 6 6 .. 19 10 7
    south_rooms          19x5x3     1 6 9 .. 19 10 11
      room               19x5x3     1 6 9 .. 19 10 11
        room0            4x5x3      1 6 9 .. 4 10 11
        room1            4x5x3      6 6 9 .. 9 10 11
        room2            4x5x3      11 6 9 .. 14 10 11
        room3            4x5x3      16 6 9 .. 19 10 11
  attic                  21x1x13    0 11 0 .. 20 11 12
""",
    'house_dx22': [
        ('house/upper/north_rooms/room: count 4 with gap 1 does not fill 20 cells along x. 20 '
         'cells with gap 1 divide as: 1 x 20, 3 x 6, 7 x 2. Or make '
         'house/upper/north_rooms/room 19 or 23 along x (now 20): it has no dx of its own, its '
         'size comes from house.'),
        ('house/upper/south_rooms/room: count 4 with gap 1 does not fill 20 cells along x. 20 '
         'cells with gap 1 divide as: 1 x 20, 3 x 6, 7 x 2. Or make '
         'house/upper/south_rooms/room 19 or 23 along x (now 20): it has no dx of its own, its '
         'size comes from house.'),
    ],
    'facade21': [
        ('front/posts_and_bays/bay/bay0/window: dx=1 has no centre position in 4 cells along x '
         '(inside front/posts_and_bays/bay/bay0). Use dx=2, or change '
         'front/posts_and_bays/bay/bay0 by 1 along x.'),
    ],
    'facade23': [
        ('front/posts_and_bays/bay: count 4 with gap 1 does not fill 21 cells along x. 21 '
         'cells with gap 1 divide as: 1 x 21, 2 x 10, 11 x 1. Or make front/posts_and_bays/bay '
         '19 or 23 along x (now 21): it has no dx of its own, its size comes from front.'),
    ],
    'facade17': """\
front                    17x5x1     0 0 0 .. 16 4 0
  posts_and_bays         17x5x1     0 0 0 .. 16 4 0
    bay                  15x5x1     1 0 0 .. 15 4 0
      bay0               3x5x1      1 0 0 .. 3 4 0
        window           1x2x1      2 2 0 .. 2 3 0
      bay1               3x5x1      5 0 0 .. 7 4 0
        window           1x2x1      6 2 0 .. 6 3 0
      bay2               3x5x1      9 0 0 .. 11 4 0
        window           1x2x1      10 2 0 .. 10 3 0
      bay3               3x5x1      13 0 0 .. 15 4 0
        window           1x2x1      14 2 0 .. 14 3 0
""",
    'door_wall': [
        ('wall: after the sized children and gaps, 15 cells are left along x for 2 free '
         'children (space, space), which do not split equally. Change a sized child by +1 or '
         '-1. Or use wall dx=16 or 18 (now 17).'),
    ],
    'rhythm': """\
wall                     17x4x1     0 0 0 .. 16 3 0
  slot                   15x4x1     1 0 0 .. 15 3 0
    slot0                3x4x1      1 0 0 .. 3 3 0
    slot1                3x4x1      5 0 0 .. 7 3 0
    slot2                3x4x1      9 0 0 .. 11 3 0
    slot3                3x4x1      13 0 0 .. 15 3 0
""",
    'inn': """\
inn                      25x10x15   0 0 0 .. 24 9 14
  ground                 25x5x15    0 0 0 .. 24 4 14
    tavern               14x4x13    1 1 1 .. 14 4 13
      stair              2x4x4      3 1 10 .. 4 4 13
      hearth             1x4x3      1 1 6 .. 1 4 8
      rug                3x1x3      1 1 6 .. 3 1 8
    kitchen              8x4x13     16 1 1 .. 23 4 13
  upper                  25x5x17    0 5 -1 .. 24 9 15
    rooms                23x4x5     1 6 0 .. 23 9 4
      room               23x4x5     1 6 0 .. 23 9 4
        room0            7x4x5      1 6 0 .. 7 9 4
        room1            7x4x5      9 6 0 .. 15 9 4
        room2            7x4x5      17 6 0 .. 23 9 4
    corridor             23x4x3     1 6 6 .. 23 9 8
    back                 23x4x5     1 6 10 .. 23 9 14
      stairhead          4x4x5      1 6 10 .. 4 9 14
      store              18x4x5     6 6 10 .. 23 9 14
""",
    'inn_stair6': [
        ('inn/ground/tavern/stair is not inside inn/upper/back/stairhead: along x '
         'inn/ground/tavern/stair spans 7..8 and inn/upper/back/stairhead spans 1..4 (move '
         'inn/ground/tavern/stair 4 west).'),
    ],
    'hall': [
        ('hall: door_clear and bench overlap in 2x1x1 cells at 4 0 6 .. 5 0 6. Move or resize '
         'one, or give overlap=True to the one that may share cells.'),
    ],
    'pair': [
        'pair/a and pair/b do not share a face: 2 apart along x.',
    ],
    'guild': [
        ('guild: guild/ground/tower and guild/upper overlap in 5x5x5 cells at 15 5 0 .. 19 9 '
         '4. Move or resize one, or give overlap=True to the one that may share cells.'),
        ('guild: guild/ground/tower and guild/roof overlap in 5x3x5 cells at 15 10 0 .. 19 12 '
         '4. Move or resize one, or give overlap=True to the one that may share cells.'),
    ],
    'guild_overlap': """\
guild                    20x13x9    0 0 0 .. 19 12 8
  ground                 20x5x9     0 0 0 .. 19 4 8
    tower                5x13x5     15 0 0 .. 19 12 4
  upper                  20x5x9     0 5 0 .. 19 9 8
    office               13x5x9     0 5 0 .. 12 9 8
    maps                 6x5x9      14 5 0 .. 19 9 8
  roof                   20x3x9     0 10 0 .. 19 12 8
""",
    'plot': [
        ('plot: house and well overlap in 2x2x2 cells at 1 0 8 .. 2 1 9. Move or resize one, '
         'or give overlap=True to the one that may share cells.'),
    ],
    'plot_group': """\
plot                     16x4x12    0 0 0 .. 15 3 11
  house                  12x4x11    0 0 0 .. 11 3 10
    main                 12x4x6     0 0 0 .. 11 3 5
    wing                 5x4x5      7 0 6 .. 11 3 10
  well                   2x2x2      1 0 8 .. 2 1 9
""",
    'yard': [
        ('yard/trough: needs 15 along z but yard has 10 inside. Its offset 12 is already past '
         'the 10 cells there; use an offset below 10.'),
    ],
    'window_wall_on': [
        ('wall: after the sized children and gaps, 5 cells are left along x for 2 free '
         'children (space, space), which do not split equally. Change a sized child by +1 or '
         '-1. (wall is 7 along x because of the box it is solved on; that cannot change.)'),
    ],
    'chimney': """\
room                     9x4x7      0 0 0 .. 8 3 6
  stack                  2x4x3      9 0 2 .. 10 3 4
""",
    'out_too_large': [
        ('room/h: its out is larger than its size. dx, dy and dz are the full size, out '
         'included: with out 2 the size must be at least that.'),
    ],
    'porch': [
        ('p/path and p/porch do not touch face to face: they overlap (3 along x, 1 along y, 1 '
         'along z). Move or shorten one by that much along the axis they should meet on.'),
    ],
    'timber_front': """\
front                    17x11x1    0 0 0 .. 16 10 0
  ground                 17x5x1     0 0 0 .. 16 4 0
    door                 3x3x1      7 0 0 .. 9 2 0
  beam                   17x1x1     0 5 0 .. 16 5 0
  upper                  17x5x1     0 6 0 .. 16 10 0
    bay                  15x5x1     1 6 0 .. 15 10 0
      bay0               3x5x1      1 6 0 .. 3 10 0
        window           1x2x1      2 8 0 .. 2 9 0
      bay1               3x5x1      5 6 0 .. 7 10 0
        window           1x2x1      6 8 0 .. 6 9 0
      bay2               3x5x1      9 6 0 .. 11 10 0
        window           1x2x1      10 8 0 .. 10 9 0
      bay3               3x5x1      13 6 0 .. 15 10 0
        window           1x2x1      14 8 0 .. 14 9 0
""",
    'test_house': """\
plot                     32x16x15   0 0 0 .. 31 15 14
  house                  25x16x15   0 0 0 .. 24 15 14
    ground               25x6x15    0 0 0 .. 24 5 14
      hall               12x5x13    1 1 1 .. 12 5 13
        hearth           2x3x1      6 1 13 .. 7 3 13
        table            4x1x3      5 1 6 .. 8 1 8
      stair              3x5x13     14 1 1 .. 16 5 13
      service            6x5x13     18 1 1 .. 23 5 13
        kitchen          6x5x7      18 1 1 .. 23 5 7
        strongroom       6x5x5      18 1 9 .. 23 5 13
    upper                25x5x15    0 6 0 .. 24 10 14
      north_rooms        23x4x4     1 7 1 .. 23 10 4
        room             23x4x4     1 7 1 .. 23 10 4
          room0          5x4x4      1 7 1 .. 5 10 4
          room1          5x4x4      7 7 1 .. 11 10 4
          room2          5x4x4      13 7 1 .. 17 10 4
          room3          5x4x4      19 7 1 .. 23 10 4
      corridor           23x4x2     1 7 6 .. 23 10 7
      south_rooms        23x4x5     1 7 9 .. 23 10 13
        bath             3x4x5      1 7 9 .. 3 10 13
        bed              19x4x5     5 7 9 .. 23 10 13
          bed0           3x4x5      5 7 9 .. 7 10 13
          bed1           3x4x5      9 7 9 .. 11 10 13
          bed2           3x4x5      13 7 9 .. 15 10 13
          bed3           3x4x5      17 7 9 .. 19 10 13
          bed4           3x4x5      21 7 9 .. 23 10 13
    attic                25x5x15    0 11 0 .. 24 15 14
      -                  3x5x15     0 11 0 .. 2 15 14
      loft               19x5x15    3 11 0 .. 21 15 14
      -                  3x5x15     22 11 0 .. 24 15 14
  -                      2x16x15    25 0 0 .. 26 15 14
  tower                  5x16x5     27 0 5 .. 31 15 9
    base                 3x4x3      28 0 6 .. 30 3 8
    level                3x12x3     28 4 6 .. 30 15 8
      level0             3x4x3      28 4 6 .. 30 7 8
      level1             3x4x3      28 8 6 .. 30 11 8
      level2             3x4x3      28 12 6 .. 30 15 8
""",
    'test_house_facades': [
        """\
upper_front              25x5x1     0 6 0 .. 24 10 0
  bay                    23x4x1     1 7 0 .. 23 10 0
    bay0                 5x4x1      1 7 0 .. 5 10 0
      window             1x2x1      3 8 0 .. 3 9 0
    bay1                 5x4x1      7 7 0 .. 11 10 0
      window             1x2x1      9 8 0 .. 9 9 0
    bay2                 5x4x1      13 7 0 .. 17 10 0
      window             1x2x1      15 8 0 .. 15 9 0
    bay3                 5x4x1      19 7 0 .. 23 10 0
      window             1x2x1      21 8 0 .. 21 9 0
""",
        """\
ground_front             25x6x1     0 0 0 .. 24 5 0
  -                      4x6x1      0 0 0 .. 3 5 0
  door                   3x3x1      4 1 0 .. 6 3 0
  -                      18x6x1     7 0 0 .. 24 5 0
""",
        """\
tower_front              5x16x1     27 0 5 .. 31 15 5
  -                      2x16x1     27 0 5 .. 28 15 5
  door                   1x2x1      29 0 5 .. 29 1 5
  -                      2x16x1     30 0 5 .. 31 15 5
""",
    ],
}


@pytest.mark.parametrize("name", list(DEMO_TREES))
def test_demo_trees_solve_as_in_the_proposal(name):
    tree, options = DEMO_TREES[name]
    expected = DEMOS[name]
    if isinstance(expected, list):
        with pytest.raises(LayoutError) as caught:
            tree().solve(**options)
        assert caught.value.problems == expected
        return
    plan = tree().solve(**options)
    assert plan.dump() == expected.removesuffix("\n")
    if name == "test_house":
        assert [front.dump() for front in house_facades(plan)] == [
            dump.removesuffix("\n") for dump in DEMOS["test_house_facades"]]


# Rules of the solver ---------------------------------------------------------------------------

def test_a_part_with_an_axis_lays_children_end_to_end_and_fills_or_aligns_them_across():
    row = Part("row", axis="x", dx=10, dy=3, dz=4)
    a = row.add("a", dx=3)
    b = row.add("b", dx=7, dy=1, dz=2, align={"y": "end", "z": "center"})
    plan = row.solve()
    assert plan[a].box == Box(0, 0, 0, 2, 2, 3)
    assert plan[b].box == Box(3, 2, 1, 9, 2, 2)

    column = Part("column", axis="z", dx=1, dy=1, dz=3)
    north = column.add("north", dz=1)
    south = column.add("south")
    plan = column.solve()
    assert plan[north].box == Box(0, 0, 0, 0, 0, 0)
    assert plan[south].box == Box(0, 0, 1, 0, 0, 2)


def test_a_part_without_an_axis_places_each_child_by_its_size_and_align():
    room = Part("room", dx=5, dy=5, dz=5)
    corner = room.add("corner", dx=1, dy=1, dz=1, align="end")
    shelf = room.add("shelf", dx=2, dy=1, dz=1, align={"x": 1, "z": 2})
    plan = room.solve()
    assert plan[corner].box == Box(4, 4, 4, 4, 4, 4)
    assert plan[shelf].box == Box(1, 0, 2, 2, 0, 2)


def test_free_sizes_come_from_sized_children_or_share_the_rest_and_a_free_root_fits_its_children():
    row = Part("row", axis="x", dx=13, dy=1, dz=1)
    wing = row.add("wing", axis="x")
    wing.add(dx=2)
    wing.add(dx=3)
    first, second = row.add("first"), row.add("second")
    plan = row.solve()
    assert [plan[p].box.min[0] for p in (wing, first, second)] == [0, 5, 9]
    assert [plan[p].size[0] for p in (wing, first, second)] == [5, 4, 4]

    stack = Part("stack", axis="y")
    stack.add("a", dx=3, dy=2, dz=1)
    stack.add("b", dx=5, dy=1, dz=2)
    assert stack.solve().size == (5, 3, 2)


def test_pad_is_the_shell_around_the_children():
    room = Part("room", dx=5, dy=4, dz=5, pad={"sides": 1, "down": 1})
    bed = room.add("bed")
    plan = room.solve()
    assert plan.inner == plan[bed].box == Box(1, 1, 1, 3, 3, 3)
    assert Part(dx=5, dy=4, dz=5, pad=1).solve().inner == Box(1, 1, 1, 3, 2, 3)
    assert Part(dx=5, dy=4, dz=5, pad={"all": 1, "up": 0, "east": 2}).solve().inner == Box(
        1, 1, 1, 2, 3, 3)


def test_gap_separates_neighbouring_children_and_is_returned_as_gaps():
    wall = Part("wall", axis="x", dx=8, dy=1, dz=2, gap=1)
    for _ in range(3):
        wall.add()
    plan = wall.solve()
    assert [c.box for c in plan.children] == [Box(0, 0, 0, 1, 0, 1), Box(3, 0, 0, 4, 0, 1),
                                              Box(6, 0, 0, 7, 0, 1)]
    assert plan.gaps == (Box(2, 0, 0, 2, 0, 1), Box(5, 0, 0, 5, 0, 1))


def test_align_takes_start_center_end_or_a_dict_per_axis_with_offsets():
    column = Part("column", axis="y", dx=9, dz=1)
    for align in ("start", "center", "end", {"x": 2}, {"x": "end"}):
        column.add(dx=3, dy=1, align=align)
    assert [c.box.min[0] for c in column.solve().children] == [0, 3, 6, 2, 6]
    with pytest.raises(TypeError, match=r"align=\{'x': 2\}"):       # a bare offset names no axis
        column.add(dx=3, dy=1, align=2)


def test_out_grows_a_child_past_the_place_its_parent_gives_it():
    house = Part("house", axis="y", dx=3, dz=4)
    house.add("ground", dy=1)
    upper = house.add("upper", dy=1, out={"north": 1})
    loft = house.add("loft", dy=1, dz=5, out={"north": 1})      # dz is the full size
    plan = house.solve()
    assert plan[upper].box == Box(0, 1, -1, 2, 1, 3) and plan[upper].size == (3, 1, 5)
    assert plan[loft].box == Box(0, 2, -1, 2, 2, 3)
    assert plan.box == Box(0, 0, 0, 2, 2, 3)
    assert plan.bounds == Box(0, 0, -1, 2, 2, 3)


def test_overlap_is_a_problem_across_the_tree_unless_a_part_or_one_around_it_allows_it():
    p = Part("p", axis="x", dx=4, dy=1, dz=1)
    a = p.add("a", dx=2)
    a.add("c", dx=1, out={"east": 1}, align={"x": "end"})       # reaches into b
    p.add("b", dx=2)
    with pytest.raises(LayoutError) as caught:
        p.solve()
    assert caught.value.problems == [
        "p: p/a/c and p/b overlap in 1x1x1 cells at 2 0 0 .. 2 0 0. Move or resize one, or give "
        "overlap=True to the one that may share cells."]
    a.overlap = True
    assert p.solve()["c"].box == Box(2, 0, 0, 2, 0, 0)


def test_a_group_claims_only_its_childrens_positions():
    plan = plot(group=True).solve()
    house = plan["house"]
    assert house.volume == Box(0, 0, 0, 11, 3, 5) | Box(7, 0, 6, 11, 3, 10)
    assert len(house.volume) == 388
    assert not house.volume.overlaps(plan["well"].box)
    assert house.box == Box(0, 0, 0, 11, 3, 10)


def _parent(*children, **options):
    part = Part("p", **options)
    for child in children:
        part.add(**child)
    return part


def _row_without_count_or_size():
    part = Part("p", axis="x", dx=5, dy=1, dz=1)
    part.add_row("r")
    return part


def _row_without_axis():
    part = Part("p", dx=9, dy=1, dz=1)
    part.add_row("room", count=3)
    return part


def _space_without_axis():
    part = Part("p", dx=3, dy=1, dz=1)
    part.add_space(1)
    return part


def _pair(rule, a, b, axis="z", dx=5, dy=1):
    """p with children a and b (option dicts) along axis, and the rule on 'a' and 'b'."""
    return _parent(dict(name="a", **a), dict(name="b", **b), axis=axis, dx=dx, dy=dy,
                   dz=2).require(rule("a", "b"))


def _handle_not_under():
    part = Part("p", axis="x", dx=1, dy=1, dz=1)
    a = part.add("a")
    return part.require(inside(a, Part("other")))


# Problems whose message proposes a fix, other than those the demo trees give. The messages are
# the proposal's, except free_child_offset_past (the proposal said the out was too large),
# duplicate_names, row_without_axis and handle_not_under (new problems).
PROBLEMS = {
    "children_too_long": (
        lambda: _parent(dict(name="a", dx=7), axis="x", dx=5, dy=1, dz=1),
        "p: children and gaps need 7 along x but only 5 is available. Shrink them by 2. Or use p "
        "dx=7 (now 5)."),
    "positions_left_over": (
        lambda: _parent(dict(name="a", dx=2), axis="x", dx=5, dy=1, dz=1),
        "p: children and gaps take 2 along x, leaving 3 of 5 unassigned. Add a free child or "
        "add_space(). Or use p dx=2 (now 5)."),
    "too_deep_across": (
        lambda: _parent(dict(name="a", dz=4), axis="x", dx=5, dy=1, dz=3),
        "p/a: needs 4 along z but p has 3 inside. Use dz=3 or less."),
    "free_child_offset_past": (
        lambda: _parent(dict(name="a", align={"z": 12}), dx=6, dy=2, dz=10),
        "p/a: its offset 12 along z is past the 10 cells inside p. Use an offset below 10."),
    "unknown_align": (
        lambda: _parent(dict(name="a", dx=1, align="middle"), dx=3, dy=1, dz=1),
        "p/a: unknown align 'middle'; valid: start, center, end, or an int offset in a dict per axis."),
    "row_without_count_or_size": (
        _row_without_count_or_size,
        "p/r: give count= or size= (either may be a list of candidates)."),
    "row_without_axis": (
        _row_without_axis,
        "p/room: a row needs axis='x', 'y' or 'z', or a parent with an axis."),
    "space_without_axis": (
        _space_without_axis,
        "p/(space): add_space() needs a parent with an axis."),
    "duplicate_names": (
        lambda: _parent(dict(name="a", dx=2), dict(name="a", dx=2), axis="x", dy=1, dz=1),
        "p: 2 children are named 'a'. Sibling names must be unique."),
    "inside_longer": (
        lambda: _pair(lambda a, b: inside(a, b, axes="x"), dict(dx=4), dict(dx=3)),
        "p/a is not inside p/b: along x p/a spans 0..3 and p/b spans 0..2 (p/a is 1 longer than "
        "p/b there)."),
    "level": (
        lambda: _pair(lambda a, b: level(a, b, side="up"), dict(dx=1, dy=1), dict(dx=1, dy=2),
                      axis="x", dx=None, dy=3),
        "p/a and p/b are not level on the up side: y=0 and y=1. Move p/a 1 up."),
    "centered_odd": (
        lambda: _pair(lambda a, b: centered(a, b, "x"), dict(dx=2), dict(dx=3)),
        "p/a cannot be centered on p/b along x: their sizes are 2 and 3, one odd and one even. "
        "Change one of them by 1."),
    "centered_move": (
        lambda: _pair(lambda a, b: centered(a, b, "x"), dict(dx=1),
                      dict(dx=3, align={"x": "end"})),
        "p/a is not centered on p/b along x. Move p/a 3 east."),
    "unknown_path": (
        lambda: _parent(dict(name="a", dx=1), axis="x", dx=1, dy=1, dz=1).require(
            inside("zz", "a")),
        "p: require('zz'): no node named 'zz' under p; names: a"),
    "handle_not_under": (
        _handle_not_under,
        "p: require(Part('other')): Part('other') is not under p."),
}


@pytest.mark.parametrize("name", list(PROBLEMS))
def test_a_problem_names_the_part_and_a_fix(name):
    tree, message = PROBLEMS[name]
    with pytest.raises(LayoutError) as caught:
        tree().solve()
    assert caught.value.problems == [message]


def test_layout_error_is_a_buildex_value_error_listing_every_problem():
    with pytest.raises(LayoutError) as caught:
        house(dx=22, dy=12).solve()
    error = caught.value
    assert isinstance(error, buildex.BuildexError) and isinstance(error, ValueError)
    assert len(error.problems) == 2 and str(error) == "\n".join(error.problems)


# Declaring, copying and looking up -------------------------------------------------------------

def test_a_row_runs_along_its_parents_axis_and_copies_its_item_into_every_child():
    wall = Part("wall", axis="x", dx=11, dy=3, dz=1)
    bays = wall.add_row("bay", count=3, gap=1)
    window = bays.item.add("window", dx=1, dy=1, align={"x": "center", "y": 1})
    plan = wall.solve()
    assert [c.box for c in plan[bays].children] == [Box(0, 0, 0, 2, 2, 0), Box(4, 0, 0, 6, 2, 0),
                                                    Box(8, 0, 0, 10, 2, 0)]
    assert [c[window].box for c in plan[bays].children] == [
        Box(1, 1, 0, 1, 1, 0), Box(5, 1, 0, 5, 1, 0), Box(9, 1, 0, 9, 1, 0)]
    assert plan[bays].children[2][window] is plan["bay2/window"]
    with pytest.raises(KeyError, match="was copied, so it has 3 solved nodes under wall: "
                                       "wall/bay/bay0/window, wall/bay/bay1/window, "
                                       "wall/bay/bay2/window"):
        plan[window]

    fence = Part("fence", axis="x", dx=11, dy=1, dz=1)
    posts = fence.add_row("post", gap=1)
    posts.item.dx = 1                                   # the item's size in place of size=
    assert [c.box.min[0] for c in fence.solve()[posts].children] == [0, 2, 4, 6, 8, 10]

    root = Row("pair", axis="z", count=2, gap=1, dx=1, dy=1, dz=5).solve()
    assert [c.box for c in root.children] == [Box(0, 0, 0, 0, 0, 1), Box(0, 0, 3, 0, 0, 4)]


def test_a_part_added_in_two_places_is_copied_with_its_rules():
    room = Part("room", axis="x", dx=3, dy=2, dz=2)
    bed = room.add("bed", dx=2)
    room.add_space()                                    # 0 wide while room is 3 wide
    chest = room.add("chest", dx=1)
    room.require(touching(bed, chest))
    house = Part("house", axis="z")
    east, west = house.add(room, name="east"), house.add(room, name="west")
    plan = house.solve()
    assert plan[east][bed].box == Box(0, 0, 0, 1, 1, 1)
    assert plan[west][bed].box == Box(0, 0, 2, 1, 1, 3)
    with pytest.raises(KeyError, match="2 solved nodes under house: house/east/bed, "
                                       "house/west/bed"):
        plan[bed]

    room.dx = 5                                         # the copies already made keep dx=3
    assert house.solve().dump() == plan.dump()

    apart = Part("apart", axis="z")
    apart.add(room)
    apart.add(room, name="other")
    with pytest.raises(LayoutError) as caught:
        apart.solve()
    assert caught.value.problems == [
        "apart/room/bed and apart/room/chest do not share a face: 2 apart along x.",
        "apart/other/bed and apart/other/chest do not share a face: 2 apart along x."]


def test_lookup_by_handle_path_or_unique_name():
    house = Part("house", axis="y", dx=5, dz=3)
    ground = house.add("ground", dy=2)
    hall = ground.add("hall", dx=2, dy=1, dz=1)
    house.add("upper", dy=1)
    plan = house.solve()
    found = plan[hall]
    assert found.path == "house/ground/hall" and found.box == Box(0, 0, 0, 1, 0, 0)
    for ref in ("ground/hall", "hall", "house/ground/hall"):
        assert plan[ref] is found
    assert plan[ground]["hall"] is found and plan[house] is plan
    with pytest.raises(KeyError, match="no node named 'attic' under house; names: ground, hall, "
                                       "upper"):
        plan["attic"]


def test_a_name_cannot_contain_a_slash():
    with pytest.raises(LayoutError, match="cannot contain '/'"):
        Part("house").add("upper/room")


def test_a_solved_node_is_read_only():
    plan = rhythm().solve()
    for member in ("name", "path", "size", "box", "inner", "bounds", "gaps", "children", "shell",
                   "volume", "anything"):
        with pytest.raises(AttributeError):
            setattr(plan, member, None)
    assert isinstance(plan.children, tuple) and isinstance(plan["slot"].gaps, tuple)
    for member in ("add", "add_space", "add_row", "require", "solve"):
        assert not hasattr(plan, member)


def test_solve_leaves_the_description_unchanged_so_it_can_be_extended_and_solved_again():
    wall = window_wall()
    slab = Box(0, 0, 0, 7, 3, 0)
    first = wall.solve(on=slab)
    with pytest.raises(LayoutError) as caught:
        wall.solve()                                    # on= did not give the description a size
    assert caught.value.problems[0].startswith("wall: dx is free")
    wall.add("sill", dx=2)
    second = wall.solve(on=slab)
    assert first["win"].box == Box(3, 0, 0, 4, 3, 0) and len(first.children) == 3
    assert second["win"].box == Box(2, 0, 0, 3, 3, 0)
    assert second["sill"].box == Box(6, 0, 0, 7, 3, 0)


# Relations and frames --------------------------------------------------------------------------

def test_relations_hold_between_handles_paths_solved_nodes_and_boxes():
    room = Part("room", axis="x", dx=6, dy=2, dz=3)
    bed = room.add("bed", dx=2)
    chest = room.add("chest", dx=4, dy=1, dz=1)
    room.require(touching(bed, "chest"), level(bed, chest, side="down"))
    plan = room.solve()

    lamp = Part("lamp", dx=2, dy=1, dz=1)
    lamp.require(inside("lamp", plan[chest], axes="xz"), centered("lamp", plan[chest], "x"),
                 touching(lamp, plan[chest]), level("lamp", Box(0, 1, 0, 9, 1, 0), side="up"))
    assert lamp.solve(at=(3, 1, 0)).box == Box(3, 1, 0, 4, 1, 0)
    with pytest.raises(LayoutError) as caught:
        lamp.solve(at=(4, 1, 0))
    assert caught.value.problems == [
        "lamp is not centered on room/chest along x. Move lamp 1 west."]


def test_at_on_and_box_rules_are_read_in_their_frames():
    with offset(10, 0, 0):
        placed = Part("p", dx=2, dy=1, dz=1).solve(at=(1, 0, 0))
    assert placed.box == Box(11, 0, 0, 12, 0, 0)

    with offset(100, 0, 0):
        slab = Box(0, 0, 0, 6, 3, 0)
    wall = Part("wall", axis="x")
    wall.add_space(2)
    win = wall.add("win", dx=3)
    wall.add_space(2)
    wall.require(inside(win, slab), level(win, Box(102, 0, 0, 102, 0, 0), side="west"))
    with offset(5, 0, 0):
        plan = wall.solve(on=slab)
    assert plan.box == Box(100, 0, 0, 106, 3, 0)
    assert plan[win].box == Box(102, 0, 0, 104, 3, 0)


def test_a_volume_that_is_not_one_box_is_refused_where_a_box_is_needed():
    ell = Box(0, 0, 0, 6, 0, 2) | Box(0, 0, 0, 2, 0, 6)
    with pytest.raises(TypeError, match="volume.bounds or one of volume.boxes"):
        window_wall().solve(on=ell)
    with pytest.raises(TypeError, match="volume.bounds or one of volume.boxes"):
        inside("win", ell)


# Volumes of a solved plan ----------------------------------------------------------------------

def test_shell_is_the_pad_and_volume_the_claimed_positions():
    room = Part("room", dx=5, dy=4, dz=5, pad={"sides": 1, "down": 1}).solve()
    assert len(room.shell) == 5 * 4 * 5 - 3 * 3 * 3
    assert not room.shell.overlaps(room.inner) and room.shell | room.inner == room.box
    assert room.volume == room.box
    assert not Part(dx=2, dy=1, dz=1).solve().shell

    wall = Part("wall", axis="x", dx=2, dy=1, dz=1)
    wall.add("a", dx=2)
    rest = wall.add_space()                             # nothing is left for it
    gap = wall.solve()[rest]
    assert gap.box is None and gap.volume == Volume() and not gap.shell


# Parts made of several boxes ------------------------------------------------------------------

WALLS = {"sides": 1, "down": 1}


def drawing(y, x, z, **volumes):
    """The layer at height y as text, one character for each position."""
    return "\n".join("".join(next((mark for mark, v in volumes.items() if (i, y, k) in v), " ")
                             for i in range(x[0], x[1] + 1)) for k in range(z[0], z[1] + 1))


def floor_with_corridor():
    floor = Part("floor", dx=16, dy=5, dz=12)
    corridor = floor.add("corridor", group=True, pad=WALLS)
    corridor.add("west", dx=2)
    corridor.add("south", dx=12, dz=2, align={"x": "end", "z": "end"})
    return floor, corridor, floor.add("room", dx=12, dz=8, align={"x": "end"}, pad=WALLS)


def test_the_walls_of_a_group_follow_its_children():
    floor, corridor, room = floor_with_corridor()
    plan = floor.solve()
    hall, bedroom = plan[corridor], plan[room]
    assert drawing(2, (0, 15), (0, 11), c=hall.inner, r=bedroom.inner,
                   **{"#": hall.shell | bedroom.shell}) == """\
################
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc##rrrrrrrrrr#
#cc#############
#cc#############
#cccccccccccccc#
#cccccccccccccc#
################"""
    assert hall.volume == hall.inner | hall.shell and not hall.volume.overlaps(bedroom.box)
    assert not hall.inner.layer(1).overlaps(hall.shell)
    assert len(hall.shell.layer(0)) == 4 * 12 + 12 * 4      # a floor under the L only


def test_a_wall_of_a_group_cannot_run_through_another_part():
    floor, corridor, room = floor_with_corridor()
    room.dx = 13                                            # into the wall of the west leg
    with pytest.raises(LayoutError, match="floor: corridor and room overlap in 1x5x8 cells at "
                                          "3 0 0 .. 3 4 7"):
        floor.solve()


def test_a_child_that_sticks_out_of_a_group_opens_into_it_and_belongs_to_the_volume():
    house = Part("house", axis="y", dx=12, dy=9, dz=8)
    house.add("ground", dy=4, pad=WALLS)
    upper = house.add("upper", group=True, pad=WALLS)
    upper.add("main")
    upper.add("bay", dx=4, dz=2, out={"north": 2}, align={"x": "center"})
    plan = house.solve()
    assert drawing(6, (0, 11), (-2, 7), c=plan[upper].inner, **{"#": plan[upper].shell}) == """\
   ######   
   #cccc#   
####cccc####
#cccccccccc#
#cccccccccc#
#cccccccccc#
#cccccccccc#
#cccccccccc#
#cccccccccc#
############"""
    assert (5, 6, -2) in plan.volume and (0, 6, -2) not in plan.volume
    assert plan.bounds == Box(0, 0, -2, 11, 8, 7) and plan.box == Box(0, 0, 0, 11, 8, 7)


def test_a_space_in_a_group_claims_nothing():
    court = Part("court", dx=9, dy=1, dz=2)
    wings = court.add("wings", axis="x", group=True)
    wings.add("west", dx=3)
    wings.add_space(3)
    wings.add("east", dx=3)
    court.add("tree", dx=3, align="center")
    plan = court.solve()
    assert plan[wings].volume == Box(0, 0, 0, 2, 0, 1) | Box(6, 0, 0, 8, 0, 1)
    assert plan["tree"].box == Box(3, 0, 0, 5, 0, 1)


def test_rules_see_the_real_positions_of_a_group():
    floor, corridor, room = floor_with_corridor()
    floor.require(inside(room, corridor))
    with pytest.raises(LayoutError, match="floor/room is not inside"):
        floor.solve()

    floor, corridor, room = floor_with_corridor()
    lamp = floor.add("lamp", dx=1, dy=1, dz=1, align={"x": 7, "y": 1, "z": 5}, overlap=True)
    floor.require(inside(lamp, corridor))                   # in the corner of the L
    with pytest.raises(LayoutError) as caught:
        floor.solve()
    assert caught.value.problems == [
        "floor/lamp is not inside floor/corridor: it is within the box around it, "
        "but covers positions that do not belong to it (x 7..7, y 1..1, z 5..5)."]
    lamp.align = {"x": 7, "y": 1, "z": 9}
    assert floor.solve()[lamp].box == Box(7, 1, 9, 7, 1, 9)


def test_inside_leaves_out_the_pad_and_inner_refers_to_it():
    house = Part("house", dx=5, dy=4, dz=5)
    room = house.add("room", pad=WALLS)
    lamp = house.add("lamp", dx=1, dy=1, dz=1, align={"x": 1, "y": 1, "z": 1}, overlap=True)
    house.require(inside(lamp, room), level(lamp, room.inner, "north"), level(lamp, room.inner))
    assert house.solve()[lamp].box == Box(1, 1, 1, 1, 1, 1)
    lamp.align = {"x": 1, "y": 1, "z": 0}                   # in the north wall
    with pytest.raises(LayoutError) as caught:
        house.solve()
    assert caught.value.problems == [
        "house/lamp is not inside house/room: along z house/lamp spans 0..0 and "
        "the inside of house/room spans 1..3 (move house/lamp 1 south).",
        "house/lamp and house/room.inner are not level on the north side: z=0 and z=1. Move "
        "house/lamp 1 south."]


def test_empty_parts_may_share_positions_with_each_other_only():
    hall = Part("hall", dx=4, dy=2, dz=1)
    for name, x in (("a", 0), ("b", 1)):                    # x 1 is in front of both doors
        door = hall.add(name, axis="x", dx=3 - x, align={"x": x})
        door.add("frame", dx=1) if x == 0 else None
        door.add("clear", empty=True)
    assert hall.solve()["b"].box == Box(1, 0, 0, 2, 1, 0)
    hall.add("plant", dx=1, dy=1, dz=1, align={"x": 2})
    with pytest.raises(LayoutError) as caught:
        hall.solve()
    assert [p.split(" overlap")[0] for p in caught.value.problems] == ["hall: a and plant",
                                                                      "hall: b and plant"]


# Places and sizes that rules decide ------------------------------------------------------------

def two_floors(shelf=None):
    """lobby and kitchen under room and hallway. The walls between room and hallway are at x 7
    and 8; a shelf stands against them from z 1."""
    house = Part("house", axis="y", dx=18, dy=9, dz=9)
    ground = house.add("ground", axis="x", dy=4)
    upper = house.add("upper", axis="x")
    lobby, kitchen = ground.add("lobby", dx=13, pad=WALLS), ground.add("kitchen", pad=WALLS)
    room, hallway = upper.add("room", dx=8, pad=WALLS), upper.add("hallway", dx=10, pad=WALLS)
    if shelf:
        room.add("shelf", dx=1, dy=3, dz=shelf, align={"x": "end"})
    return house, lobby, room, hallway


def add_door(house, a, b, **options):
    door = house.add_floating("door", axis="x", dy=2, dz=1, **options)
    near = door.add("near", dx=1, empty=True)
    door.add("opening")
    far = door.add("far", dx=1, empty=True)
    house.require(inside(near, a), inside(far, b), level(door, a.inner, "down"))
    return door


def add_stairs(house, low, high):
    stairs = house.add_floating("stairs", axis="x", group=True)
    entry = stairs.add("entry", dx=1, dy=3, dz=1, empty=True)
    for i in range(4):
        stairs.add(f"step{i}", dx=1, dy=4, dz=1, align={"y": i})
    top = stairs.add("top", dx=1, dy=3, dz=1, align={"y": 4}, empty=True)
    house.require(inside(entry, low), level(entry, low.inner, "down"),
                  inside(top, high), level(top, high.inner, "down"))
    return stairs


def test_stairs_come_out_in_the_part_their_rule_names():
    house, lobby, room, hallway = two_floors()
    add_stairs(house, lobby, hallway)
    plan = house.solve()
    # one further west and the first step would cut the floor of room, which ends at x 7
    assert plan["stairs/entry"].box == Box(7, 1, 1, 7, 3, 1)
    assert plan["stairs/top"].box == Box(12, 5, 1, 12, 7, 1)
    assert not plan["stairs"].volume.overlaps(plan[room].box)


def test_a_door_moves_past_what_stands_in_front_of_it_and_goes_through_both_walls():
    house, _, room, hallway = two_floors(shelf=5)
    door = add_door(house, room, hallway)
    plan = house.solve()
    assert plan["door/near"].box == Box(6, 5, 6, 6, 6, 6)
    assert plan["door/opening"].box == Box(7, 5, 6, 8, 6, 6)
    assert plan["door/far"].box == Box(9, 5, 6, 9, 6, 6)

    with pytest.raises(LayoutError, match="house/door can be at z=6 or 7") as caught:
        house.solve(unique=True)
    plans = caught.value.plans
    assert [p[door].box.min[2] for p in plans] == [6, 7] == [p[door].box.min[2] for p in plans]
    house.require(level(door, Box(0, 0, 7, 0, 0, 7), "north"))
    assert house.solve(unique=True)[door].box.min[2] == 7

    house, _, room, hallway = two_floors(shelf=7)
    add_door(house, room, hallway)
    with pytest.raises(LayoutError) as caught:
        house.solve()
    assert caught.value.problems == [
        "house/door: 7 places satisfy its rules, and each overlaps house/upper/room/shelf. Move "
        "or shorten what is in the way. A part that door may pass through must be named by an "
        "inside rule."]
    assert not list(caught.value.plans)


def test_align_picks_among_the_places_that_are_left():
    for align, z in (("start", 1), ("center", 4), ("end", 7), (2, 3)):
        house, _, room, hallway = two_floors()
        # an offset counts from the inside of house, which has no pad
        door = add_door(house, room, hallway, align={"z": z if align == 2 else align})
        assert house.solve()[door].box.min[2] == z


def test_floating_parts_are_placed_together_and_inside_the_part_they_were_added_to():
    room = Part("room", dx=6, dy=4, dz=5, pad=WALLS)        # 4 x 3 inside
    small = room.add_floating("small", dx=1, dy=1, dz=1)    # the corner is its first choice
    bed = room.add_floating("bed", dx=3, dy=1, dz=3)
    stand = room.add_floating("stand", dx=1, dy=1, dz=1)
    room.require(touching(bed, stand), level(bed, stand, "north"), level(bed, room.inner))
    plan = room.solve()
    assert plan[bed].box in (Box(1, 1, 1, 3, 1, 3), Box(2, 1, 1, 4, 1, 3))
    assert plan[stand].box.min[2] == 1
    assert not plan[small].box.overlaps(plan[bed].box | plan[stand].box)
    assert all(plan.inner.contains(plan[p].box) for p in (small, bed, stand))

    room.add_floating("wardrobe", dx=2, dy=3, dz=3)
    with pytest.raises(LayoutError, match="room/bed and room/wardrobe each have a place, but not "
                                          "together"):
        room.solve()


def test_a_floating_part_may_enter_a_group_but_not_what_stands_in_it():
    floor, corridor, room = floor_with_corridor()
    south = corridor._children[1]
    south.add("plant", dx=11, dz=1)                         # leaves x 14 in front of the wall
    door = floor.add_floating("door", axis="z", dx=1, dy=2)
    near = door.add("near", dz=1, empty=True)
    door.add("opening")
    far = door.add("far", dz=1, empty=True)
    floor.require(inside(near, room), inside(far, corridor), level(door, room.inner, "down"))
    assert floor.solve()[door].box == Box(14, 1, 6, 14, 2, 9)


def test_every_copy_places_its_own_floating_parts():
    wing = Part("wing", axis="x", dx=12, dy=4, dz=6)
    rooms = wing.add_row("room", count=2)
    rooms.item.pad = WALLS
    table = rooms.item.add_floating("table", dx=2, dy=1, dz=2, align={"x": "end"})
    plan = wing.solve()
    assert [room[table].box for room in plan[rooms].children] == [
        Box(3, 1, 1, 4, 1, 2), Box(9, 1, 1, 10, 1, 2)]


def test_rules_decide_free_sizes_that_equal_shares_do_not_fit():
    def house(hallway_dx):
        house = Part("house", axis="y", dx=18, dz=5)
        ground, upper = (house.add(name, axis="x", dy=4) for name in ("ground", "upper"))
        lobby, kitchen = ground.add("lobby"), ground.add("kitchen")
        hallway = upper.add("hallway", dx=hallway_dx)
        upper.add("room")
        return house.require(level(lobby, hallway, "east")), lobby, kitchen
    for dx in (9, 7):
        tree, lobby, kitchen = house(dx)
        plan = tree.solve()
        assert (plan[lobby].size[0], plan[kitchen].size[0]) == (dx, 18 - dx)

    tree, lobby, _ = house(7)
    lobby.dx = 9                                            # a size that is set stays
    with pytest.raises(LayoutError) as caught:
        tree.solve()
    assert caught.value.problems == ["house/ground/lobby and house/upper/hallway are not level on "
                                     "the east side: x=8 and x=6. Move house/ground/lobby 2 west."]


def test_rules_that_cannot_hold_together_are_named():
    house, lobby, room, hallway = two_floors()
    door = add_door(house, room, hallway)
    house.require(level(door, lobby.inner, "down"))
    with pytest.raises(LayoutError) as caught:
        house.solve()
    problem, = caught.value.problems
    assert problem.startswith("house/door: no place in house satisfies these rules together:\n")
    assert 'level(house/door, house/ground/lobby.inner, "down")' in problem

    wall = Part("wall", axis="x", dx=12, dy=1, dz=1)
    a = wall.add("a")
    wall.add("b")
    wall.require(level(a, Box(0, 0, 0, 3, 0, 0), "east"), level(a, Box(0, 0, 0, 7, 0, 0), "east"),
                 level(a, Box(0, 0, 0, 0, 0, 0), "west"))
    with pytest.raises(LayoutError) as caught:
        wall.solve()
    assert caught.value.problems == [
        'wall: no sizes satisfy these rules together:\n'
        '  level(wall/a, Box(0, 0, 0, 3, 0, 0), "east")\n'
        '  level(wall/a, Box(0, 0, 0, 7, 0, 0), "east")']


def test_a_search_that_stops_does_not_say_impossible(monkeypatch):
    monkeypatch.setattr("buildex._layout_search.LIMIT", 2000)
    room = Part("room", dx=12, dy=2, dz=12)
    for i in range(17):                                     # 16 fit
        room.add_floating(f"box{i}", dx=3, dy=2, dz=3)
    with pytest.raises(LayoutError, match="room: stopped after 2000 steps. There may be a plan"):
        room.solve()
