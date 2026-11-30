# Schematics

Sponge `.schem` files at ordinary paths, relative to the shell's working directory. A path must end in `.schem`. Version 3 is written; versions 2 and 3 are read.

## What survives a file

Only banners, heads, shelves, chiseled bookshelves and signs keep their block-entity data. Chests and every other block entity come back as empty blocks. A sign keeps its text as plain text: a file saved by WorldEdit loads with the plain text of each line, without colours, formatting or click events, and a file saved by Buildex loads in WorldEdit.

## In a script

| Signature | Behaviour |
| --- | --- |
| `schematics.load(path) -> list[dict]` | Records for every cell, air included, with the minimum corner at `(0, 0, 0)`. Places nothing. |
| `schematics.save(path, records, overwrite=False)` | Writes the records, moved so the minimum corner is `(0, 0, 0)`. Cells no record names are air. An existing file raises `FileError` unless `overwrite=True`. |

```python
from buildex import schematics, place_blocks, shifted, rotated
tree = schematics.load("trees/oak.schem")
place_blocks(r for r in shifted(tree, 4, 0, 4) if r["state"] != "minecraft:air")   # skip air
place_blocks(shifted(rotated(schematics.load("gate.schem"), 1), 20, 0, 0))
```

## On the command line

```
buildex schematic save FILE (--box X1 Y1 Z1 X2 Y2 Z2 | --region NAME) [--overwrite] [--worktree NAME]
buildex schematic info FILE
buildex schematic place FILE --origin X Y Z [--skip-air] [--worktree NAME]
```

- `save` and `info` print the size and the count of non-air blocks: `tower.schem  3x5x3  33 blocks`. `info` adds the palette.
- `place` puts the file's minimum corner at `--origin` as one checkpoint of kind `schematic`, with the same output as `run`. The file's air cells are placed too, clearing what is there, unless `--skip-air` is given.

A schematic is at most 65535 per side and 2,000,000 blocks.
