"""`buildex schematic save | info | place`."""
import os

from . import _config, _core, schematics
from ._client import Client
from ._communication import resolve_box
from ._run import _palette_line, print_checkpoint
from .blocks import Block, _AIR
from .errors import BuildexError


def _block_id(state):
    return state.split("[", 1)[0]


def _summary(name, size, states):
    blocks = sum(1 for state in states if _block_id(state) not in _AIR)
    return f"{name}  {'x'.join(map(str, size))}  {blocks} block{'' if blocks == 1 else 's'}"


def save(file, box, branch, overwrite, region=None):
    """Read the box, or the named region's box, from the branch and write it as a schematic."""
    path = schematics.check_path(file)
    if not overwrite and path.exists():
        raise BuildexError(f"{file} already exists. Pass --overwrite to replace it.")
    if box is not None:
        _box_size(box)
    config = _config.require_world(_config.read())
    with Client(config["url"], config["token"]) as client:
        hello = client.hello(config["world"])
        box = resolve_box(client, box, region, branch)
        size = _box_size(box)
        low, high = box[:3], box[3:]
        world = hello["world"]
        if low[1] < world["min_y"] or high[1] > world["max_y"]:
            raise BuildexError(f"The box spans y {low[1]}..{high[1]}, outside the world's "
                               f"{world['min_y']}..{world['max_y']}")
        at = [(sx, sy, sz) for sy in range(low[1] >> 4, (high[1] >> 4) + 1)
              for sz in range(low[2] >> 4, (high[2] >> 4) + 1)
              for sx in range(low[0] >> 4, (high[0] >> 4) + 1)]
        sections = {}
        step = client.MAX_SECTIONS_PER_REQUEST
        for start in range(0, len(at), step):
            sections.update(zip(at[start:start + step], client.get_sections(branch, at[start:start + step])))
    width, _, length = size
    states = []
    entities = {}
    for y in range(low[1], high[1] + 1):
        for z in range(low[2], high[2] + 1):
            for x in range(low[0], high[0] + 1):
                section = sections[(x >> 4, y >> 4, z >> 4)]
                cell = ((y & 15) * 16 + (z & 15)) * 16 + (x & 15)
                state = section.state(cell)
                data = section.block_entities.get(cell)
                if isinstance(data, dict) and state.startswith("minecraft:"):
                    # The raw section data: the client tag and the written fields. That of a custom
                    # block is only of its look.
                    entities[len(states)] = schematics.nbt_from_section(_block_id(state), data)
                states.append(state)
    version = schematics.DATA_VERSIONS.get(hello.get("minecraft_version"),
                                           schematics.DEFAULT_DATA_VERSION)
    schematics.write_file(path, size, states, entities, version, overwrite)
    print(_summary(file, size, states))
    return 0


def _box_size(box):
    """The size of a box, checked against the schematic limits."""
    size = tuple(abs(box[i + 3] - box[i]) + 1 for i in range(3))
    schematics.check_size(size)
    return size


def info(file):
    size, states, _, _ = schematics.read_file(file)
    print(_summary(file, size, states))
    palette = {}
    for state in states:
        if _block_id(state) not in _AIR:
            palette[_block_id(state)] = palette.get(_block_id(state), 0) + 1
    if palette:
        print(_palette_line(palette))
    return 0


def place(file, origin, branch, skip_air):
    """Commit the schematic with its minimum corner at origin as one checkpoint."""
    size, states, entities, data_version = schematics.read_file(file)
    config = _config.require_world(_config.read())
    with Client(config["url"], config["token"]) as client:
        hello = client.hello(config["world"])
        catalog = client.catalog(_config.store())
        try:
            # The catalog validates the file's states the way a script's are.
            _core.start(client, branch, origin, hello["world"], catalog.get("blocks", []),
                        catalog.get("banner_patterns"))
            commit = _cells(size, states, entities, origin, skip_air, data_version)
        finally:
            _core.finish()
        if not commit["cells"]:
            print(f"{branch}  nothing placed")
            return 0
        checkpoint = client.commit(branch, "schematic", os.path.basename(file), origin,
                                   commit["states"], commit["cells"], [], commit["data"])
    print_checkpoint(checkpoint, branch)
    return 0


def _cells(size, states, entities, origin, skip_air, data_version=None):
    width, _, length = size
    canonical = {}
    indices = {}
    cells, data = [], {}
    for index, state in enumerate(states):
        if skip_air and _block_id(state) in _AIR:
            continue
        nbt = entities.get(index)
        written = schematics.written_from_nbt(state, nbt, data_version) if nbt is not None else None
        if written is None:
            text = canonical.get(state)
            if text is None:
                text = canonical[state] = str(Block.parse(state))
            block_data = None
        else:
            block = Block.parse(state, written)
            text, block_data = str(block), block.data
        x, z, y = index % width, index // width % length, index // (width * length)
        if block_data is not None:
            data[str(len(cells))] = block_data
        cells.append([origin[0] + x, origin[1] + y, origin[2] + z, indices.setdefault(text, len(indices))])
    return {"states": list(indices), "cells": cells, "data": data}
