"""Shape lookup in standalone Python and inside a run with a version-specific catalog."""
import pytest

from buildex import Block, catalog
from fake_plugin import CATALOG, _entry


@pytest.mark.parametrize("material, template, expected", [
    ("stone", "cobblestone_stairs", "stone_stairs"),
    ("minecraft:stone_slab[type=top]", "cobblestone_stairs", "stone_stairs"),
    ("stone_brick_wall", "oak_planks", "stone_bricks"),
    ("deepslate_tiles", "stone_slab", "deepslate_tile_slab"),
    ("bamboo_stairs", "bricks", "bamboo_planks"),
    ("quartz_block", "purpur_pillar[axis=z]", "quartz_pillar[axis=z]"),
    ("waxed_weathered_cut_copper_slab", "stone_stairs", "waxed_weathered_cut_copper_stairs"),
    ("pink_wool", "red_carpet", "pink_carpet"),
])
def test_template_selects_the_shape_across_materials(material, template, expected):
    assert catalog.variant_like(material, template) == Block.parse(expected)


def test_run_uses_registered_shapes_and_transfers_only_supported_properties(plugin, run):
    stairs = {"half": ["bottom", "top"], "facing": ["north", "east", "west", "south"],
              "waterlogged": ["false", "true"]}
    blocks = [*CATALOG, _entry("minecraft:stone_slab", {"type": ["bottom", "top"]}),
              _entry("minecraft:stone_stairs", stairs), _entry("minecraft:cobblestone"),
              _entry("minecraft:cobblestone_stairs", stairs), _entry("minecraft:red_wool"),
              _entry("minecraft:red_carpet"), _entry("minecraft:pale_moss_block"),
              _entry("minecraft:pale_moss_carpet", {"north": ["none", "low", "tall"]})]
    plugin.script("catalog", {"hash": "cd" * 16, "blocks": blocks})
    assert run("""
        from buildex import Block, catalog, get_block, place_block
        assert set(catalog.variants("cobblestone_stairs")) == {"block", "stairs"}
        assert catalog.variant("cobblestone", "wall") is None
        assert catalog.variant_like("glass", "oak_fence") is None
        assert catalog.variant_like("red_wool", "pale_moss_carpet[north=tall]") == Block("red_carpet")
        place_block(0, 0, 0, Block("cobblestone_stairs", half="top", facing="east", waterlogged=True))
        replacement = catalog.variant_like(Block("stone_slab"), get_block(0, 0, 0))
        place_block(1, 0, 0, replacement)
    """, "--origin", "0", "64", "0") == 0
    assert plugin.world[1, 64, 0] == "minecraft:stone_stairs[facing=east,half=top,waterlogged=true]"
    assert catalog.variant("cobblestone", "wall") == Block("cobblestone_wall")
