"""Section bytes: one 16x16x16 section of blocks, biomes and block-entity data.

Layout (unsigned little-endian; cell order y * 256 + z * 16 + x):

    "BXS1"
    u16 state_count, then each state as (u16 byte length, UTF-8), in order of first occurrence
    4,096 x u16 state index                  omitted when state_count is 1
    u16 biome_count, then each biome name as (u16 byte length, UTF-8)
    64 x u16 biome index (4x4x4 quarts)      omitted when biome_count is 1
    u32 byte length, then UTF-8 JSON {"<cell index>": block-entity data}

The hash is the first 16 bytes of SHA-256 over these bytes as 32 lowercase hex digits.
"""
import hashlib
import json
import struct
from dataclasses import dataclass

from .errors import BuildexError

MAGIC = b"BXS1"
CELLS = 4096
QUARTS = 64


@dataclass(frozen=True)
class Section:
    states: list            # block state strings
    indices: tuple | None   # 4,096 indices into states, or None when there is one state
    biomes: list            # biome names
    biome_indices: tuple | None
    block_entities: dict    # cell index -> block-entity data

    def state(self, index):
        """The block state at a cell index (y * 256 + z * 16 + x)."""
        return self.states[0] if self.indices is None else self.states[self.indices[index]]


def section_hash(data):
    return hashlib.sha256(data).digest()[:16].hex()


class _Reader:
    def __init__(self, data):
        self.data = data
        self.at = 0

    def take(self, count):
        if self.at + count > len(self.data):
            raise BuildexError(f"Section bytes end at byte {len(self.data)}, "
                               f"expected {count} more after byte {self.at}")
        chunk = self.data[self.at:self.at + count]
        self.at += count
        return chunk

    def u16(self):
        return struct.unpack("<H", self.take(2))[0]

    def u32(self):
        return struct.unpack("<I", self.take(4))[0]

    def strings(self, what):
        count = self.u16()
        if count == 0:
            raise BuildexError(f"Section bytes list no {what}s; a section has at least one")
        return [self.take(self.u16()).decode("utf-8") for _ in range(count)]

    def indices(self, count, limit, what):
        if limit == 1:
            return None
        values = struct.unpack(f"<{count}H", self.take(2 * count))
        if max(values) >= limit:
            raise BuildexError(f"Section {what} index {max(values)} is out of range; "
                               f"the section lists {limit} {what}s")
        return values


def decode(data):
    """Parse section bytes into a Section; raises BuildexError on malformed bytes."""
    data = bytes(data)
    reader = _Reader(data)
    magic = reader.take(4)
    if magic != MAGIC:
        raise BuildexError(f"Section bytes start with {magic!r}, expected {MAGIC!r}")
    states = reader.strings("state")
    indices = reader.indices(CELLS, len(states), "state")
    biomes = reader.strings("biome")
    biome_indices = reader.indices(QUARTS, len(biomes), "biome")
    try:
        raw = json.loads(reader.take(reader.u32()).decode("utf-8"))
        block_entities = {int(key): value for key, value in raw.items()}
    except (ValueError, AttributeError) as error:
        raise BuildexError(f"Section block-entity data is not a JSON object keyed by cell "
                           f"index: {error}") from None
    if reader.at != len(data):
        raise BuildexError(f"Section bytes have {len(data) - reader.at} bytes after the "
                           f"block-entity data")
    return Section(states, indices, biomes, biome_indices, block_entities)
