# catalog

The server's block registry. Results are metadata, never placements.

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
