"""Section bytes decoding against hand-built vectors; the hashes were computed with `shasum -a 256`."""
from buildex import _section

# Two states with stone at cell 561 (x=1, y=2, z=3), two biomes with desert in the last quart,
# and one block entity at cell 561.
TWO_STATES = (
    b"BXS1"
    + b"\x02\x00" + b"\x0d\x00minecraft:air" + b"\x0f\x00minecraft:stone"
    + b"\x00\x00" * 561 + b"\x01\x00" + b"\x00\x00" * (4096 - 562)
    + b"\x02\x00" + b"\x10\x00minecraft:plains" + b"\x10\x00minecraft:desert"
    + b"\x00\x00" * 63 + b"\x01\x00"
    + b"\x0f\x00\x00\x00" + b'{"561":{"x":1}}'
)
# One state and one biome: both index arrays are omitted.
ONE_STATE = (b"BXS1\x01\x00\x0d\x00minecraft:air\x01\x00\x10\x00minecraft:plains"
             b"\x02\x00\x00\x00{}")


def test_decodes_section_with_index_arrays():
    section = _section.decode(TWO_STATES)
    assert section.states == ["minecraft:air", "minecraft:stone"]
    assert section.state(2 * 256 + 3 * 16 + 1) == "minecraft:stone"
    assert section.state(560) == "minecraft:air"
    assert section.biomes == ["minecraft:plains", "minecraft:desert"]
    assert section.biome_indices[63] == 1 and section.biome_indices[0] == 0
    assert section.block_entities == {561: {"x": 1}}
    assert _section.section_hash(TWO_STATES) == "6ef83c3ebf7f1ded6256e0806eb39bc8"


def test_decodes_single_state_section_without_index_arrays():
    section = _section.decode(ONE_STATE)
    assert section.states == ["minecraft:air"]
    assert section.indices is None and section.biome_indices is None
    assert section.state(4095) == "minecraft:air"
    assert section.block_entities == {}
    assert _section.section_hash(ONE_STATE) == "19b8853fd5a7b060c12205e4471cc07b"
