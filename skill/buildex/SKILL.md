---
name: buildex
description: Build in a Minecraft world with Buildex. Use this skill whenever the task is to build, change, repair or inspect anything in the Minecraft world connected to Buildex; to write or run a Buildex Python script (`import buildex`, `buildex run`); to look at a build with `buildex capture` and `buildex picture`; to undo or redo edits; to use worktrees for variants or parallel agents, resolve their conflicts and merge them; to save or place `.schem` schematics; or to talk to the player with regions, annotations, `buildex tell` and `buildex players`. Use it even when the user only says "build a house", "make the tower taller" or "show me what it looks like" and a Buildex world is set up.
---

# Buildex

Buildex lets you build in a Minecraft world. You write a Python script that imports `buildex`, run it with `buildex run`, and look at the result in pictures rendered from a capture of the world. A Paper plugin on the server holds the world, the edit history, worktrees, regions and annotations; the `buildex` command talks to it.

Read [reference/python-api.md](reference/python-api.md) before writing a script, and [reference/cli.md](reference/cli.md) for any command's exact flags and output.

## The command

`buildex` below is the `buildex` command. If `buildex --help` fails, use `uv run --project <buildex checkout>/python buildex` in its place.

Every command reads `.buildex/config.toml` in the current directory and stores captures and pictures in `.buildex/` there. Run all commands from the same directory, the one where `buildex connect` was run.

## Setup

Check, in order:

1. `buildex log` prints checkpoints or `main  no checkpoints`. If it says no world is configured, ask the owner for the world name and URL and run `buildex connect --world NAME` (add `--url ws://HOST:PORT/buildex` for a port other than 25570, and `--token` only for a remote server). If it cannot connect, the Minecraft server or plugin is not running; ask the owner to start it. Do not start a server yourself.
2. Pictures need the renderer and the vanilla assets. The first `buildex picture` tells you if either is missing:
   - `No complete Minecraft VERSION assets`: the owner runs `buildex assets extract` (it looks for the client jar of the server's version in the Minecraft launcher's and the Modrinth app's folders; otherwise `--jar PATH`).
   - `catalog.query(color=...)` needs the same renderer: `buildex assets extract` computes the face colors with it. When extraction printed `face colors not computed`, the owner builds the renderer and runs `buildex assets extract` again.
   - `Cannot find buildex-render`: the owner builds it with `swift build -c release` in the checkout's `renderer/` folder (macOS only). `buildex` finds that build when it runs from the checkout (`uv run --project <checkout>/python`) or from an editable install (`uv tool install --editable ./python` in the checkout). After a non-editable install, set `BUILDEX_RENDER=<checkout>/renderer/.build/release/buildex-render` or put `buildex-render` on PATH.

## Conventions

- A box is two inclusive corners: `--box 0 64 0 9 70 9` is 10 × 7 × 10 blocks. `Box(0, 0, 0, 9, 6, 9)` is the same size.
- Coordinates on the command line are absolute world coordinates.
- Coordinates in a script are relative to the run's `--origin`: the script's `(0, 0, 0)` is the origin. Write every script at its own `(0, 0, 0)` and choose the place with `--origin`. The same script then builds the same thing anywhere, can be rerun at a new spot, and needs no world-coordinate arithmetic.
- A pose position is the eye position: `buildex players` reports eyes, and `buildex tell --tp X Y Z` and `picture --eye X Y Z` take eye positions. A standing player's eyes are 1.62 above their feet.
- Angles are Minecraft's, as `buildex players` prints them: yaw 0 faces south (+z), 90 west (-x), 180 north, -90 east; pitch is positive looking down, from -90 to 90.
- `y` is up; north is `-z`, east is `+x`.
- `main` is the real world. A worktree is a named branch that exists only in the plugin.

## The working loop

1. **Find the site.** Ask the user, or use `buildex players` (where the player stands and the block they look at), `buildex region list` (boxes the player named), and `buildex capture` plus `buildex picture` of the area. Decide the origin and the box the build will occupy.
2. **Picture the site before building.** `buildex capture site-before --box ...` then `buildex picture site-before --views iso-ne,top`. Look at the pictures (open the PNG files with the Read tool). Note the ground height and what is already there.
3. **Write the script in a file.** You decide the shape, proportions, materials and details; the API only does bookkeeping (validation, offsets, boxes and volumes, layout plans, masks, copies, connection updates). Use `region(...)` to keep placements inside the planned box or volume and `mask(...)` to avoid overwriting what should stay. Put tunable sizes behind `argparse` so you can rerun with new values.
4. **Run it.** `buildex run house.py --origin X Y Z`. Read the output: `placed`, `replaced`, the `box` of changed cells and the `palette`. Check that the box is where you meant and that `replaced` is not unexpectedly large (it counts non-air blocks you overwrote).
5. **Look at it.** A successful run only means the blocks were written. It says nothing about whether the build looks right or matches what the user asked for. Capture a tight box around the build and picture it from several views (below), and look at every picture. To see it as the player sees it, render from their own view: `--eye <their eye> --yaw <their yaw> --pitch <their pitch>`, with the numbers from `buildex players`.
6. **Refine.** To change the design, `buildex undo`, edit the script, and run it again. For small additions, a second script on top is fine. Capture again under a new name and compare with the earlier pictures. Repeat until it looks right.
7. **Report.** Tell the user what you built and where, show the final pictures, and if useful point the player at it with `buildex tell "house done" --tp X Y Z` or an annotation.

## Writing scripts

```python
"""A walled room with a doorway and a stair ledge on the north wall. Usage: room.py [--width N]"""
import argparse
from buildex import Box, Block, place_blocks, place_block, region, update

args = argparse.ArgumentParser()
args.add_argument("--width", type=int, default=5)
w = args.parse_args().width

room = Box(0, 0, 0, w - 1, 3, w - 1)
with region(room.expanded(0, 2, 0)):
    place_blocks(Block("cobblestone").record(*p) for p in room.floor())
    for wall in room.walls():
        place_blocks(Block("oak_planks").record(*p) for p in wall)
    x, y, z = room.anchor("south-center")
    place_block(x, 1, z, "air")
    place_block(x, 2, z, "air")
    with update():
        for x in range(w):
            place_block(x, 4, 0, Block("oak_stairs", facing="south"))
```

```
$ buildex run room.py --origin 120 64 -30 -- --width 7
```

- Placements are staged and committed as one checkpoint when the script ends without an exception. An exception commits nothing, so a failed run needs no undo.
- Arguments after `--` are the script's `sys.argv[1:]`. The script's folder is on `sys.path`, so shared helpers can live in modules next to it.
- `Block("oak_stairs", facing="north")` validates against the server's block list and fills default properties; mistakes raise `BlockError` naming the valid values.
- Without `with update():`, blocks are placed exactly as written: fences do not connect, and stairs do not form corners.
- `Box` is one box; a `Volume` is any set of positions, built with `|`, `&`, `-` and `^` (`room - room.expanded(-1)` is the shell, `wall - door` the wall without its doorway). `region(volume)` guards an L-shaped footprint instead of its bounding box.
- For a build of several parts (floors, rooms, bays, a facade), plan the boxes with `buildex.layout`: describe a tree of parts, state the relations it must keep with `require` (the stair under the stair hall, two floors level), and `solve()` returns a `Box` for every part or raises `LayoutError` listing what does not fit, with sizes or moves that would. It computes boxes only; whether the build looks right is still decided by looking at pictures.
- If a block the script read changes before the commit (`error world_changed`), nothing is written; run it again.
- A run in which every placement already matches the world prints `nothing changed` and makes no checkpoint. A run that places nothing prints `nothing placed`, also without a checkpoint.

## Undo and redo

- `buildex undo [--count N] [--worktree NAME]` undoes the newest checkpoints of a branch, last in first out, whoever made them. It cannot skip a newer checkpoint to reach an older one. Check `buildex log` first when other agents may have built on the same branch; parallel agents should each use their own worktree.
- By default undo restores every cell of the checkpoint, including cells changed since by a player or by the game (grass spreading, water flowing). It lists those as `overridden` with the block it replaced. `--keep` leaves changed cells alone and lists them as `skipped`.
- `buildex redo [--count N]` reverses an undo exactly, including the blocks the undo overrode, so plain undo is always safe to try. Undone checkpoints can be redone until the next new checkpoint on that branch.
- `buildex log` lists checkpoints; `buildex diff --checkpoint cp-N` lists a checkpoint's cell changes.

## Worktrees

A worktree is a separate branch of the world that exists only in the plugin. It stores only the cells it changed; every other cell shows the live `main` world. Nothing in a worktree touches the real world until it is merged.

Use a worktree when:

- several agents build at the same time: give each its own worktree, so their runs, undos and redos do not interfere;
- you want to try variants side by side (`roof-gable`, `roof-flat`) and compare pictures before choosing one;
- the change is large or risky and the player should see it before it is real.

Work in a worktree by adding `--worktree NAME` to `run`, `log`, `diff`, `undo`, `redo`, `capture` and `schematic save`/`place`:

```
buildex worktree create roof-gable
buildex run roof.py --origin 120 70 -30 --worktree roof-gable
buildex capture roof-gable --box 116 60 -36 132 80 -20 --worktree roof-gable
buildex picture roof-gable --views iso-ne,iso-sw
```

The player can see a worktree in game with `/worktree view NAME` and return with `/worktree leave`.

### Conflicts and merging

The main agent resolves conflicts; an agent working inside a worktree reports to it instead of merging on its own.

- A conflict with `main` is a cell the worktree wrote where `main` has since changed to something other than the worktree's block. A conflict between two worktrees is a cell both wrote with different blocks.
- `buildex worktree conflicts A B` lists them; either side may be `main`. Check before merging, and between worktrees that may overlap.
- `buildex worktree merge NAME` writes the worktree to `main` as one checkpoint. If any conflict with `main` exists it writes nothing and lists them.
- Resolve each conflict in one of three ways, then merge:
  - **yield**: `buildex worktree yield NAME OTHER [--box ...]` drops NAME's changes at the cells that conflict with OTHER (`main` or another worktree), so OTHER's block stays. One checkpoint on NAME, which can be undone.
  - **edit**: run a script on the worktree that fixes those cells.
  - **sync**: `buildex worktree sync NAME` accepts current `main` as the base at every conflicting cell, so the merge will write the worktree's blocks over the newer `main` blocks. It cannot be undone.
- To combine two worktrees, check `buildex worktree conflicts A B`, make one yield to the other where they overlap (or edit), then merge each.
- Undoing a merge checkpoint on `main` un-merges it. A merged worktree is kept until `buildex worktree remove NAME` (or `--merged` for every merged one); an unmerged one with cells needs `--force`.

## Looking at work

- Pictures are rendered from a capture: a frozen copy of a box. Capture again after every change you want to see; an old capture never updates.
- Capture a tight box: the build plus one block of ground below and a little margin. Views are fitted to the capture box including its empty air, so a loose box makes the build small in the picture.
- Take several views. `iso-ne,iso-sw` show all four sides between them, `top` shows the plan, and `north`/`south`/`east`/`west` are level views of one side, named for the side the camera stands on. For interiors, use `--eye X Y Z --look-at X Y Z`. Look at each picture before deciding the build is done.
- To see what a player sees, take their eye, yaw and pitch from `buildex players` and render `buildex picture NAME --eye X Y Z --yaw DEG --pitch DEG`. Capture a box that holds both the player and what they look at.
- `picture` downloads the skins of players in the capture from textures.minecraft.net into `.buildex/skins/` before rendering. A failed download prints a warning and that player is drawn with the default skin. `--no-skins` skips the downloads.
- Compare before and after with two capture names (`house-v1`, `house-v2`) and the same views. Pictures are named `<capture>-<view>.png` and overwritten, so a reused capture name loses the earlier picture.
- For a worktree, add `--worktree NAME` to `capture`.

```
buildex capture house-v2 --box 118 63 -32 130 75 -20
buildex picture house-v1 house-v2 --views iso-ne,iso-sw,top
```

## Talking to the player

- `buildex players`: who is in the world, their eye position, facing, and the block they look at. Use it to find where the player wants something ("build it where I'm looking").
- `buildex region put NAME --box ...` names a box; players make regions in game with `/region put NAME` from a WorldEdit selection. `buildex region list` shows them; scripts read them with `regions.get(NAME)` in script coordinates; and `--region NAME` replaces `--box` in `capture`, `schematic save`, `worktree yield` and `annotate put`.
- `buildex annotate put ID (--box ... | --region NAME | --line X1 Y1 Z1 X2 Y2 Z2 | --at X Y Z --text TEXT) [--color NAME] [--ttl SECONDS]` draws a marker in the world that only players see; it is never part of the world or of pictures. Use it to show a planned footprint or ask "here?".
  - Only a label (`--at`) has text. A box or line has no caption; to name one, put a separate label next to it:

    ```
    buildex annotate put plan --box 120 64 -30 128 70 -22 --color yellow
    buildex annotate put plan-label --at 124 71 -26 --text "house here?" --color yellow
    ```

  - `--box` and `--region` cover whole blocks. `--line` points are used exactly as written, so a line can run along a block edge: `--line 0 65 0 5 65 0` runs along the top north edge of the blocks at y 64, z 0, x 0 to 4 (from the north-west top corner of the block at 0 64 0 to x 5). In `--at`, a whole number means the centre of that block (`--at 3 64 -12` is the point 3.5 64.5 -11.5) and a number with a decimal point is exact (`--at 3.0 65.25 -12.0`).
- `buildex tell TEXT [--player NAME] [--tp X Y Z]` sends one chat line of at most 45 characters. `--tp` adds a `[tp]` button that puts the player's eyes at that position.

## What the tools cannot do

- Scripts can write block-entity data only for banners, heads, shelves, chiseled bookshelves and signs. Chests, barrels, pots and every other block entity are placed empty: no contents, no sherds. Copying blocks with `get_blocks`/`place_blocks` or a schematic empties them in the copy.
- Sign text is plain text only: `Sign(...)` takes strings, and a sign read from the world reads as its plain text, without colours, formatting or click events.
- A chest written by a script is empty, on `main` and in a worktree (also in captures and `/worktree view` of the worktree), because scripts cannot write that data. Banners, heads, shelves, chiseled bookshelves and signs written in a worktree show with their data.
- `catalog.query(color=...)` finds blocks by the average color of their textures, before biome tint: grass tops and leaves count as grey. Use it to find candidates, then judge the colors in pictures. It needs `face-colors.json`, written by `buildex assets extract` with the renderer built; without it the query raises an error that says so.
- No entities can be placed or edited: no mobs, item frames, armor stands or displays.
- Pictures draw only these entities: displays, armor stands, item frames, paintings, players, mannequins, boats, minecarts, end crystals and cushions. No mobs. Players get a name label above the head, and so do mannequins whose custom name is always shown (in captures taken with a current plugin). Skins are downloaded as described above; a player, mannequin or player head whose profile has only a name and no texture keeps the default skin, and so does any skin that failed to download or was skipped with `--no-skins`. Entities in any capture come from `main`, also in a worktree capture.
- The renderer computes its own light, at noon under a clear sky: sky light comes from above the captured sections, and no light enters or leaves through their sides or bottom. Pictures are close to the game but not identical.
- A capture box is at most 400 × 384 × 400.
- `tell` sends at most 45 characters per line.
- Undo history keeps the newest 200 checkpoints per branch by default.
- The CLI cannot start or stop the server, change game rules, or run Minecraft commands.

## Reference files

- [reference/python-api.md](reference/python-api.md): every public name in `buildex` with signatures, the contexts (`offset`, `region`, `mask`, `batch`, `mirror`, `symmetry`, `repeat`, `update`), `Box` helpers, `Volume` set operations, `layout` plans, `Banner`/`Head`/`Shelf`/`Bookshelf`/`Sign`, `catalog`, `regions`, `schematics`, errors and limits.
- [reference/cli.md](reference/cli.md): every command with flags and real output, including `schematic`, `capture list/remove`, `assets extract`, and the in-game commands.
