"""`buildex slice`: one layer of a capture as text, a character for each block."""
from collections import Counter

from ._loaded import Loaded
from .errors import BuildexError

AIR = ("air", "cave_air", "void_air")
# After the letters of a block's own name.
SPARE = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789#%&@+=*$~^<>/|"
# Across and down for a cut at right angles to each axis: as `top`, and as seen from the west
# and from the south, so that up is up and the lowest coordinate is on the left.
ACROSS = {"y": ("x", "z", 1), "x": ("z", "y", -1), "z": ("x", "y", -1)}


def print_slice(capture, axis, at):
    loaded = Loaded(capture)
    index = "xyz".index(axis)
    if not loaded.low[index] <= at <= loaded.high[index]:
        raise BuildexError(f"The capture {capture} goes from {axis} {loaded.low[index]} to "
                           f"{loaded.high[index]}; {axis} {at} is outside it.")
    across, down, step = ACROSS[axis]
    a, d = "xyz".index(across), "xyz".index(down)
    layer = loaded.cells.take(at - loaded.low[index], axis=index)
    # What is left of x, y, z keeps that order; rows go down and columns across.
    rows = layer if d < a else layer.T
    rows = rows[::step].tolist()
    counts = Counter(loaded.names[state] for row in rows for state in row)
    marks = _marks([name for name, _ in counts.most_common()])
    first, last = loaded.low[a], loaded.high[a]
    toward = {"x": "west to east", "z": "north to south", "y": "top to bottom"}
    print(f"{capture}  {axis} {at}  across: {across} {first} .. {last} ({toward[across]})  "
          f"down: {down} ({toward[down]})")
    labels = list(range(loaded.low[d], loaded.high[d] + 1))[::step]
    width = max(len(str(label)) for label in labels)
    _ruler(first, last, width)
    for label, row in zip(labels, rows):
        line = "".join(marks[loaded.names[state]] for state in row)
        print(f"{label:>{width}} {line}")
    for name, count in counts.most_common():
        if name not in AIR:
            print(f"  {marks[name]}  {name} {count}")
    return 0


def _ruler(first, last, width):
    """Column coordinates: each multiple of ten above a tick over its column."""
    numbers, ticks = "", ""
    for n in range(first, last + 1):
        ticks += "|" if n % 10 == 0 else " "
        if n % 10 == 0 and len(numbers) <= n - first:
            numbers = numbers.ljust(n - first) + str(n) + " "
    print(" " * (width + 1) + numbers.rstrip())
    print(" " * (width + 1) + ticks.rstrip())


def _marks(names):
    """A character for each block name, the most common first: a letter of its own words where
    one is free. Air is a dot; past the spare characters every block is a question mark."""
    marks = {name: "." for name in names if name in AIR}
    used = {".", "?"}
    for name in names:
        if name in marks:
            continue
        own = name.split(":")[-1]
        words = [word for word in own.split("_") if word]
        wanted = [word[0] for word in words] + [word[0].upper() for word in words] + list(own)
        mark = next((c for c in [*wanted, *SPARE] if c not in used and c != "_"), "?")
        marks[name] = mark
        used.add(mark)
    return marks
