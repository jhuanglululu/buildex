"""Vanilla building materials grouped by the shapes in the active registry."""
from functools import cache

from . import _core

_SHAPES = ("stairs", "slab", "wall", "fence", "fence_gate", "door", "trapdoor", "button",
           "pressure_plate", "pane", "bars", "pillar", "carpet")


def _base(stem, names):
    # Bamboo has both bamboo_block (stalks) and bamboo_planks (the stair material).
    if stem + "_planks" in names:
        return stem + "_planks"
    if stem.endswith(("brick", "tile")) and stem + "s" in names:
        return stem + "s"
    if stem + "_wool" in names:
        return stem + "_wool"
    if stem in names:
        return stem
    if stem + "_block" in names:
        return stem + "_block"
    return None


def index(names):
    """Map each member to its shape and a shared shape-to-name dictionary."""
    families = {}
    for name in names:
        for shape in _SHAPES:
            stem = name.removesuffix("_" + shape)
            if stem == name:
                continue
            base = _base(stem, names)
            if base is not None:
                families.setdefault(base, {"block": base})[shape] = name
            break
    return {name: (shape, family) for family in families.values() for shape, name in family.items()}


@cache
def offline():
    """Vanilla 26.4.1 names for standalone Python. Runs always use the server's registry."""
    names = set()

    def add(materials, *shapes):
        for name in materials.split():
            names.add(name)
            stem = name.removesuffix("_planks").removesuffix("_block")
            if stem.endswith(("bricks", "tiles")):
                stem = stem[:-1]
            names.update(f"{stem}_{shape}" for shape in shapes)

    add("""cobblestone mossy_cobblestone snow_bricks bricks stone_bricks mossy_stone_bricks
           mud_bricks resin_bricks nether_bricks red_nether_bricks sandstone red_sandstone
           prismarine packed_ice_bricks granite diorite andesite end_stone_bricks blackstone
           polished_blackstone polished_blackstone_bricks tuff polished_tuff tuff_bricks
           sulfur polished_sulfur sulfur_bricks cinnabar polished_cinnabar cinnabar_bricks
           calcite polished_calcite polished_calcite_bricks cobbled_deepslate polished_deepslate
           deepslate_tiles deepslate_bricks""", "stairs", "slab", "wall")
    add("""stone quartz_block smooth_quartz smooth_sandstone smooth_red_sandstone purpur_block
           polished_granite polished_diorite polished_andesite prismarine_bricks dark_prismarine
           bamboo_mosaic""", "stairs", "slab")
    add("smooth_stone cut_sandstone cut_red_sandstone", "slab")
    add("stone polished_blackstone", "button", "pressure_plate")
    add("nether_bricks", "fence")
    add("quartz_block purpur_block calcite", "pillar")
    add("glass", "pane")
    add("moss_block pale_moss_block", "carpet")
    woods = "oak spruce birch jungle acacia dark_oak cherry pale_oak mangrove poplar bamboo crimson warped"
    for wood in woods.split():
        add(wood + "_planks", "stairs", "slab", "fence", "fence_gate", "door", "trapdoor",
            "button", "pressure_plate")
    for color in _core.DYE_COLORS:
        add(color + "_stained_glass", "pane")
        add(color + "_concrete " + color + "_wool", "stairs", "slab")
        names.add(color + "_carpet")
    add("iron_block", "bars", "door", "trapdoor")
    for wax in ("", "waxed_"):
        for age in ("", "exposed_", "weathered_", "oxidized_"):
            add(wax + age + "cut_copper", "stairs", "slab")
            add(wax + age + ("copper" if age else "copper_block"), "bars", "door", "trapdoor")
    return index(names)
