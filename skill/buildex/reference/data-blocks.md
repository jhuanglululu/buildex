# Blocks with data: Banner, Head, Shelf, Bookshelf, Sign

All five are `Block` subclasses and can be passed to `place_block` and stored in records.

Reading a block of one of these kinds returns its data, and placing it again places an exact copy (a sign's text as plain text). Every other block entity (chests, barrels, pots, spawners) reads as a plain block and is placed with no contents. Bad arguments raise `BlockError` naming the valid values.

## Banner

`Banner(color, patterns=(), wall=False, facing="north", rotation=0)`

- `color`: one of the 16 dye colors `white orange magenta light_blue yellow lime pink gray light_gray cyan purple blue brown green red black`.
- `patterns`: up to 16 `(pattern, color)` pairs, bottom layer first. Pattern names are checked against the server's list (`"stripe_top"` or `"minecraft:stripe_top"`).
- A standing banner (`wall=False`) uses `rotation` 0 to 15 (0 faces south, 4 west, 8 north, 12 east). A wall banner uses `facing`.
- Read back: `.color`, `.patterns` (list of tuples), `.wall`, `.data` (`{"patterns": [["minecraft:stripe_top", "white"], ...]}`).

```python
place_block(0, 2, 0, Banner("red", [("stripe_top", "white"), ("border", "black")],
                            wall=True, facing="south"))
```

## Head

`Head(kind="player", texture=None, player=None, wall=False, facing="north", rotation=0)`

- `kind`: `player`, `zombie`, `skeleton`, `wither_skeleton`, `creeper`, `dragon` or `piglin`.
- Player heads only: `texture` is the base64 `textures` profile value (at most 4096 characters); `player` is a player name (1 to 16 characters). Other kinds raise `BlockError` when given either.
- `wall=True` gives the wall variant with `facing`; otherwise `rotation` 0 to 15.
- Read back: `.kind`, `.texture`, `.player`, `.wall`.
- In pictures, a player head given a `texture` is drawn with that skin (`buildex picture` downloads it from textures.minecraft.net). The renderer draws skins only from texture data: a head whose data holds only a `player` name and no texture is drawn with the default skin.

```python
place_block(0, 1, 0, Head("player", player="Notch", rotation=8))
place_block(1, 1, 0, Head("creeper", wall=True, facing="east"))
```

## Shelf

`Shelf(wood="oak", items=(), align_items_to_bottom=False, **props)`

- `wood`: the wood type (`"spruce"`) or the full id (`"spruce_shelf"`). `props` are block properties such as `facing="east"`.
- `items`: up to 3 slots (slot 0, 1, 2). Each is an item id string, a dict `{"id": str, "count": 1..99, "components": {...}}`, or `None` for an empty slot.
- `components` may hold only these visual item components: `profile`, `dyed_color`, `enchantment_glint_override`, `item_model`, `banner_patterns`, `base_color`, `pot_decorations` (`{"back"|"left"|"right"|"front": item id or {"id", "count"}}`). Others raise `BlockError`.
- Read back: `.items` (three entries, `None` for empty).

```python
place_block(0, 1, 0, Shelf("spruce", facing="east", items=[
    "lantern", None,
    {"id": "leather_helmet", "components": {"dyed_color": 16711680}}]))
```

## Bookshelf

`Bookshelf(items=(), last_interacted_slot=-1, **props)`

- A chiseled bookshelf. `items`: up to 6 slots (0 to 2 the top row, 3 to 5 the bottom row), each a book id (`book`, `written_book`, `writable_book`, `enchanted_book`, `knowledge_book`) or `None`. Count is always 1. Other items raise `BlockError("Chiseled bookshelf slots require books")`.
- The `slot_N_occupied` properties are set from `items`.
- `last_interacted_slot`: -1 to 5.

```python
place_block(0, 1, 0, Bookshelf(items=["book", None, "enchanted_book"], facing="west"))
```

## Sign

`Sign(wood="oak", front=(), back=(), wall=False, hanging=False, facing="north", rotation=0, color="black", glowing=False, back_color=None, back_glowing=None, waxed=False)`

- The kind: a standing sign by default, with `rotation` 0 to 15 (0 faces south, 4 west, 8 north, 12 east; the front text faces that way). `wall=True` gives a wall sign with `facing`, the direction its front faces. `hanging=True` gives a hanging sign hung from the block above, with `rotation`; `hanging=True, wall=True` gives a wall hanging sign with `facing`.
- `wood`: the wood type, such as `"oak"`, `"spruce"`, `"cherry"`, `"bamboo"`, `"crimson"`. Checked against the server's blocks during a run: `BlockError: Unknown hanging sign wood 'stone'; valid: acacia, bamboo, ...`.
- `front`, `back`: the text of each side, a string (one line) or a list of up to 4 strings. Fewer lines are filled with empty lines at the bottom. Each line is at most 256 characters.
- Text is plain strings only. Dicts, JSON text components and other non-strings raise `BlockError`, and so do the formatting sign `§` and control characters such as a newline (use a separate line instead). A sign placed by a script never carries formatting or a click event, so it cannot run a command when clicked.
- `color`: the dye color of the front text, one of the 16 dye colors (see Banner); `glowing=True` makes it glow. `back_color` and `back_glowing` default to the front's. `waxed=True` stops players from editing it.
- How much text fits on one line depends on the letters: about 15 characters on a sign and about 10 on a hanging sign. The game and pictures cut off the part of a line that does not fit.
- Read back: `.wood`, `.front` and `.back` (tuples of 4 strings), `.wall`, `.hanging`, `.color`, `.glowing`, `.back_color`, `.back_glowing`, `.waxed`, `.data` (`{"front": {"lines": [...4], "color": "black", "glowing": False}, "back": {...}, "waxed": False}`).
- `get_block` on a sign in the world returns a `Sign`. Text that was formatted in game (colours, bold, click events) reads as its plain text, so placing that `Sign` elsewhere writes the plain text only. Placing it back where it was read changes nothing.

```python
place_block(0, 1, 0, Sign(front=["Welcome", "to the", "harbour"], back="Closed",
                          color="blue", glowing=True, rotation=8))
place_block(2, 2, 0, Sign("spruce", wall=True, facing="south", front=["", "Shop"]))
place_block(4, 3, 0, Sign("cherry", hanging=True, front="Tea"))
```
