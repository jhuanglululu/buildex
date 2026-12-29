"""A stored capture as an array of blocks, for the commands that look at one without a server."""
import json
from functools import cached_property

from . import _capture, _config, _section
from ._client import Client
from ._picture import _manifest

SIDES = {"north": (0, 0, -1), "east": (1, 0, 0), "south": (0, 0, 1), "west": (-1, 0, 0),
         "up": (0, 1, 0), "down": (0, -1, 0)}


class Loaded:
    """cells[x, y, z] indexes states; cells[0, 0, 0] is the block at `low`. States are listed
    once each, with their ids without the minecraft: namespace in `names` and their properties in
    `props`. `looks` has what each looks like: the state itself, but for custom blocks."""

    def __init__(self, name):
        import numpy as np
        _, self.manifest = _manifest(name)
        self.name = name
        self.low, self.high = tuple(self.manifest["box"][:3]), tuple(self.manifest["box"][3:])
        numbers, files, entities = {}, {}, {}
        self._entities = []     # (position of a section, its block-entity data)
        self.cells = np.zeros([b - a + 1 for a, b in zip(self.low, self.high)], np.uint32)
        for entry in self.manifest["sections"]:
            hash = entry["hash"]
            if hash not in files:
                section = _section.decode(_capture._file(hash).read_bytes())
                known = np.array([numbers.setdefault(state, len(numbers))
                                  for state in section.states], np.uint32)
                files[hash] = (known[0] if section.indices is None else
                               known[np.array(section.indices, np.uint16)]
                               .reshape(16, 16, 16).transpose(2, 0, 1))
                entities[hash] = section.block_entities
            at = [n * 16 for n in entry["at"]]
            self._entities.append((at, entities[hash]))
            first = [max(a, n) for a, n in zip(self.low, at)]
            last = [min(b, n + 15) for b, n in zip(self.high, at)]
            if any(a > b for a, b in zip(first, last)):
                continue
            inside = tuple(slice(a - low, b - low + 1) for a, b, low in zip(first, last, self.low))
            cut = tuple(slice(a - n, b - n + 1) for a, b, n in zip(first, last, at))
            found = files[hash]
            self.cells[inside] = found[cut] if found.ndim else found
        self.states = list(numbers)
        looks = self.manifest.get("looks", {})
        self.looks = [looks.get(state, state) for state in self.states]
        parsed = [_parse(state) for state in self.states]
        self.names = [name for name, _ in parsed]
        self.props = [props for _, props in parsed]

    @cached_property
    def catalog(self):
        """The server's block catalog, as a run stored it; asked for when none did yet."""
        stored = sorted((_config.store() / "catalog").glob("*.json"),
                        key=lambda path: path.stat().st_mtime)
        if stored:
            return json.loads(stored[-1].read_text(encoding="utf-8"))
        config = _config.require_world(_config.read())
        with Client(config["url"], config["token"]) as client:
            client.hello(config["world"])
            return client.catalog(_config.store())

    @cached_property
    def tags(self):
        """The tags of the block that each state looks like, without the namespace: what the
        blocks beside it go by."""
        known = {entry["id"].removeprefix("minecraft:"):
                 {tag.removeprefix("minecraft:") for tag in entry["tags"]}
                 for entry in self.catalog["blocks"]}
        return [known.get(_parse(look)[0], set()) for look in self.looks]

    @cached_property
    def data(self):
        """{cell: block-entity data}, as the sections hold it, for the cells inside the box."""
        found = {}
        for at, entities in self._entities:
            for index, data in entities.items():
                position = (at[0] + index % 16, at[1] + index // 256, at[2] + index // 16 % 16)
                if all(a <= n <= b for a, n, b in zip(self.low, position, self.high)):
                    found[tuple(n - a for n, a in zip(position, self.low))] = data
        return found

    def where(self, test):
        """The cells whose state passes test(name, props, tags), as an array of booleans."""
        import numpy as np
        passed = [bool(test(*state)) for state in zip(self.names, self.props, self.tags)]
        return np.array(passed, bool)[self.cells]

    def at(self, cell):
        """The world position of a cell of the array."""
        return tuple(int(n) + low for n, low in zip(cell, self.low))


def is_custom(name):
    """Whether a name of `Loaded.names` is a custom block, which reacts to nothing: it doesn't fall,
    break or open."""
    return ":" in name


def beside(mask, side, outside):
    """For each cell what mask holds one block toward side; `outside` past the array's edge."""
    import numpy as np
    moved = np.full(mask.shape, outside, mask.dtype)
    to, of = [slice(None)] * 3, [slice(None)] * 3
    axis = next(i for i, n in enumerate(SIDES[side]) if n)
    if SIDES[side][axis] > 0:
        to[axis], of[axis] = slice(None, -1), slice(1, None)
    else:
        to[axis], of[axis] = slice(1, None), slice(None, -1)
    moved[tuple(to)] = mask[tuple(of)]
    return moved


def _parse(state):
    name, _, rest = state.removeprefix("minecraft:").partition("[")
    return name, dict(pair.split("=", 1) for pair in rest.rstrip("]").split(",") if pair)
