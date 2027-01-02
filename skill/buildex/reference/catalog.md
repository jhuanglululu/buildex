# catalog

## Material and shape

Use `from buildex import catalog`. The three variant functions accept a name, a block state string or a `Block`. The `minecraft:` prefix is optional. They return blocks you can place. They never change the world themselves.

| Call | Result |
| --- | --- |
| `catalog.variants(material)` | A dictionary of available shapes and their default `Block` values. An unknown family gives `{}`. |
| `catalog.variant(material, shape)` | The default `Block` of that shape, or `None` if unavailable. |
| `catalog.variant_like(material, template)` | The first block's material with the second block's shape and compatible properties, or `None` if unavailable. |

```python
from buildex import Block, catalog

catalog.variants("cobblestone").keys()  # block, slab, stairs, wall
catalog.variant("stone_bricks", "stairs")  # stone_brick_stairs
catalog.variant("oak_stairs", "block")  # oak_planks
catalog.variant("stone", "wall")  # None

old = Block("cobblestone_stairs", facing="east", half="top")
catalog.variant_like("stone", old)       # east-facing top stone stairs
catalog.variant_like("stone_slab", old)  # same result
```

For a material change in an existing build, pass the current block as the **second** argument. Filter the source materials first to preserve unrelated details.

```python
from buildex import Box, catalog, get_block, place_block

wall = Box(0, 0, 0, 9, 4, 0)
replace = {b.id for b in catalog.variants("cobblestone").values()}
for x, y, z in wall:
    old = get_block(x, y, z)
    if old.id in replace:
        new = catalog.variant_like("stone_bricks", old)
        if new is not None:
            place_block(x, y, z, new)
```

- `block` means the family's full block, including planks. Other shape keys are `stairs`, `slab`, `wall`, `fence`, `fence_gate`, `door`, `trapdoor`, `button`, `pressure_plate`, `pane`, `bars`, `pillar` and `carpet`. Only available shapes appear. Cut copper and uncut copper are separate materials.
- `variant_like` copies properties that the target accepts, including facing, half, stair shape and waterlogging. Other properties use target defaults. Block entity data is excluded.
- During `buildex run`, the connected server determines which vanilla blocks and properties exist. Standalone Python uses vanilla 26.4.1 names and omits unspecified state defaults. Custom namespaces are excluded.

## Metadata and search

`get` and `query` return metadata from the server's block registry.

`catalog.get(name) -> dict`: one block's entry, or `BlockError("Unknown block id: ...")`.

```python
>>> catalog.get("stone")
{'id': 'minecraft:stone', 'default_state': 'minecraft:stone', 'properties': {},
 'tags': ['minecraft:base_stone_overworld'], 'sturdy': 'all', 'cover': 'all'}
```

`properties` maps each property to its allowed values. `sturdy` and `cover` are face data that `update()` uses. In a run with face colors (see below), an entry also has `faces`.

`catalog.query(name=None, *, tags=(), properties=None, color=None, face="all", limit=20) -> list[dict]`: entries whose id contains `name` (case-insensitive), that have every tag in `tags` (a string or a list; `"logs"`, `"minecraft:logs"` and `"#minecraft:logs"` are the same), and that allow every `{property: value}` in `properties`. Each result is an entry plus `"score"`; results are sorted by score, then id (without `color` every score is 0). `limit` is 1 to 4096.

```python
[e["id"] for e in catalog.query("stair", tags="wooden_stairs", limit=50)]
catalog.query(tags=["minecraft:logs"], properties={"axis": "y"})
```

`color` searches by the average color of a block face: an `(r, g, b)` triple of numbers 0 to 255, or `"#RRGGBB"`. `face` is `all` (every face of the block together, the default), `up`, `down`, `north`, `south`, `east` or `west`. Only blocks that have that face are returned, nearest first. `score` is the distance in the Oklab color space, which follows how different two colors look to a person: 0 is the same color, 1 is black against white.

```python
# Five blocks nearest a sandy beige, by their top face.
for e in catalog.query(color="#d8c89a", face="up", limit=5):
    print(e["id"], e["faces"]["up"]["color"], round(e["score"], 3))
```

Each matching entry has `faces`: `{face: {"color": [r, g, b], "variation": v}}`. The colors are measured from the vanilla textures of the block's default state, before biome tint and lighting, so tinted blocks (grass block tops, leaves, grass, vines, lily pads) have the grey of their texture, not the green seen in game. `variation` (0 for a flat color, about 0.04 for stone, more for patterned textures) is how much the texture's pixels differ from the average; it is not a recommendation. Blocks drawn from their block entity without a model face, and fluids, have no faces and are never returned. Results are candidates to look at: check the chosen blocks in a picture.

The colors come from `face-colors.json`, which `buildex assets extract` writes beside the vanilla assets with the renderer; `buildex run` reads it for the server's Minecraft version. Without it, `catalog.query(color=...)` raises `BuildexError("Color search is not available: there are no face colors for Minecraft 26.4.1 ... Run `buildex assets extract` with the renderer built ...")`; the owner runs that command once. Searching by name, tags and properties works without it.
