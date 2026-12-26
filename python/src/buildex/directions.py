"""The six directions, named as everywhere else: north (-z), south (+z), east (+x), west (-x), up
and down."""

_STEPS = {"north": (0, 0, -1), "east": (1, 0, 0), "south": (0, 0, 1), "west": (-1, 0, 0),
          "up": (0, 1, 0), "down": (0, -1, 0)}
_OPPOSITES = {"north": "south", "south": "north", "east": "west", "west": "east",
              "up": "down", "down": "up"}
_AROUND = ("north", "east", "south", "west")


def opposite(side):
    """The direction behind side: opposite("north") is "south"."""
    return _OPPOSITES[_known(side)]


def right(side):
    """The direction to the right of one who faces side: right("north") is "east"."""
    return _turned(side, 1)


def left(side):
    """The direction to the left of one who faces side: left("north") is "west"."""
    return _turned(side, 3)


def step(side, count=1):
    """(dx, dy, dz) of count blocks toward side: step("north", 2) is (0, 0, -2)."""
    return tuple(n * count for n in _STEPS[_known(side)])


def _turned(side, turns):
    if _known(side) not in _AROUND:
        raise ValueError(f"{side} has no left or right; valid: {', '.join(_AROUND)}")
    return _AROUND[(_AROUND.index(side) + turns) % 4]


def _known(side):
    if side not in _STEPS:
        raise ValueError(f"Unknown side {side!r}; valid: {', '.join(_STEPS)}")
    return side


__all__ = ["opposite", "right", "left", "step"]
