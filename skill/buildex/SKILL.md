---
name: buildex
description: Minecraft only. Build in a Minecraft world with Buildex. Use this skill whenever the task is to build, change, repair or inspect anything in the Minecraft world connected to Buildex; to write or run a Buildex Python script (`import buildex`, `buildex run`); to look at a build with `buildex capture` and `buildex picture`; to undo or redo edits; to use worktrees of the world for variants or parallel agents, resolve their conflicts and merge them; to save or place `.schem` schematics; or to talk to the player with regions, annotations, `buildex tell` and `buildex players`. In a Minecraft project with a Buildex world set up, use it even when the user only says "build a house", "make the tower taller" or "show me what it looks like". Not for other games, such as Playdate games (pdrust), nor for compiling software or git worktrees.
---

# Buildex

This skill is for Minecraft only.

You build by writing a Python script that imports `buildex`, running it with `buildex run`, and looking at pictures rendered from a capture of the world. A Paper plugin on the server holds the world, the edit history, worktrees, regions and annotations; the `buildex` command talks to it. The owner may run the simc server instead, which has the same commands and can have several worlds; `buildex connect` then prints a plugin version ending in `-simc`, and its few differences are at the end of [reference/cli.md](reference/cli.md).

## The command

- If `buildex --help` fails, use `uv run --project <buildex checkout>/python buildex` in its place.
- Run every command from the directory where `buildex connect` was run. Commands read `.buildex/config.toml` there and store captures and pictures in `.buildex/`.
- `buildex COMMAND --help` (also `buildex worktree merge --help` and so on) lists every flag with its rules. Read it instead of guessing a flag.
- Start with `buildex log`. It prints checkpoints or `main  no checkpoints` when the setup works. For any setup error (no world configured, cannot connect, missing assets or renderer) see [reference/errors.md](reference/errors.md). Never start the Minecraft server yourself; ask the owner.

## Conventions

- A box is two inclusive corners: `--box 0 64 0 9 70 9` is 10 × 7 × 10 blocks, and so is `Box(0, 0, 0, 9, 6, 9)`.
- Command-line coordinates are absolute world coordinates.
- Script coordinates are relative to the run's `--origin`. Write every script at its own `(0, 0, 0)` and choose the place with `--origin`; the script then builds the same thing anywhere and needs no world-coordinate arithmetic.
- `y` is up, north is `-z`, east is `+x`.
- A pose position is the eye position: `buildex players` reports eyes, and `tell --tp` and `picture --eye` take eyes. A standing player's eyes are 1.62 above their feet.
- Angles are Minecraft's: yaw 0 faces south (+z), 90 west, 180 north, -90 east; pitch is positive looking down, -90 to 90.
- `main` is the real world. A worktree is a named branch that exists only in the plugin.

## The working loop

1. **Find the site.** Ask the user, or use `buildex players` (where the player stands and the block they look at), `buildex region list --tag from_player` (boxes the player named), and pictures of the area. Decide the origin and the box the build will occupy.
2. **Picture the site first.** `buildex capture site-before --box ...`, then `buildex picture site-before --views iso-ne,top`. Open the PNG files with the Read tool. Note the ground height and what is already there.
3. **Write the script in a file.** You decide shape, proportions, materials and details; the API only does bookkeeping. Put tunable sizes behind `argparse` so you can rerun with new values. For a build of several parts, plan it with `buildex.layout`: the rooms, **every door, staircase and other connection between them**, and the furniture, all in one tree, before you place a block (see "Planning rooms and what connects them"). End the planning with `save_layout(plan)` and show the player the plan with `--preview` before you build (see "Showing a plan").
4. **Run it.** `buildex run house.py --origin X Y Z`. Read the output line: check that `box` (the bounds of changed cells) is where you meant, and that `replaced` (non-air blocks overwritten) is not unexpectedly large.
5. **Look at it.** A successful run only means the blocks were written. It says nothing about whether the build looks right. Capture and picture it (rules below) and look at every picture.
6. **Check it.** Three checks catch different mistakes: `solve()` a plan that cannot work (a door behind a shelf, stairs into the wrong room), the end of your script a block placed in an opening, and `buildex walk` what a player cannot reach in the finished build. Pictures hide much of what is wrong. On the same capture run `buildex check NAME`, and `buildex walk NAME` for every place a player should get to (see "Checks").
7. **Refine.** To change the design, `buildex undo`, edit the script, run again. A small addition can be a second script on top. Capture under a new name and compare with the earlier pictures.
8. **Report.** Tell the user what you built and where, and show the final pictures. `buildex tell "house done" --tp X Y Z` points the player at it.

### Pictures

- A capture is a frozen copy of a box. Capture again after every change you want to see.
- Capture a tight box: the build, one block of ground below, a little margin. Views are fitted to the capture box including its air, so a loose box makes the build small.
- Take several views: `iso-ne,iso-sw` show all four sides between them, `top` shows the plan, and `north`/`south`/`east`/`west` are level views named for the side the camera stands on. For interiors use `--eye X Y Z --look-at X Y Z`.
- To see what the player sees, pass their eye, yaw and pitch from `buildex players`: `--eye X Y Z --yaw DEG --pitch DEG`. The capture box must hold both the player and what they look at.
- Keep every camera position you will use again as a view, and picture it by name, as many at once as you like. The same place is then pictured after each change, and `buildex tell --tp NAME` sends the player there:

```
buildex view put hall --eye 124 66 -30 --look-at 118 65 -24
buildex view put yard --from-player Alex
buildex picture house-v2 --views iso-ne,hall,yard
```

- To see the rooms of a house, cut it open. `--cut up=68` leaves out everything above y 68, so `--views top` shows the floor plan with its furniture (cut at the height of the walls' upper part). `--cut north=-26 --views north` is a section through every floor. Do this for each floor: `top` alone shows only the roof.
- `--time night` (or `sunrise`, `day`, `noon`, `sunset`, `midnight`, or ticks 0 to 23999) lights the picture for that time; use it to check lamps and windows after dark.
- `--show` chooses what is drawn. Players are left out unless you ask for them with `--show default,player`; `--show default,-particles` leaves out particles, `--show default,-mobs` mobs, `--show default,-labels` name labels, `--show blocks,sky` everything but the blocks and sky. `buildex picture --list` prints every id and set.
- Pictures are named `<capture>-<view>.png` and overwritten, so compare before and after with two capture names and the same views:

```
buildex capture house-v2 --box 118 63 -32 130 75 -20
buildex picture house-v1 house-v2 --views iso-ne,iso-sw,top
```

### Checks

They read a capture and change nothing. Decide yourself what to fix: a build may break a rule on purpose.

```
buildex check house-v2                                  # floating blocks, leaks, half doors, empty signs ...
buildex walk house-v2 --from gate --to hall attic       # views, or one eye position X Y Z
buildex walk house-v2 --from gate --to-tag room         # every region with the tag
buildex walk house-v2 --from gate                       # everywhere: where players get trapped or leave
buildex slice house-v2 --y 65                           # one layer as text, a character for each block
```

- `check` prints each kind of finding with its count and positions, and exits 1 when there is any. Capture a block of ground and a margin around the build: a block at the edge of the capture counts as held.
- `unconnected` findings are usually fixed by placing the blocks inside `with update():`. `unsupported` ones stay in the world until a neighbor changes and then pop off.
- `walk` tells you what pictures do not: a door behind a table, a stair without headroom, a ladder that ends under the roof. Run it for each room and each floor. When a place is not reached it names the nearest places the way ends at and the block in the way there. Without a goal it lists the places without a way back to the start, such as a pit nobody gets out of.
- `slice` settles exact positions, such as which cell a door is in or whether two walls line up. For the look of a floor use `picture --cut`.

## Writing scripts

Read [reference/scripting.md](reference/scripting.md) before writing your first script in a session.

```python
"""A walled room with a doorway and a stair ledge on the north wall. Usage: room.py [--width N]"""
import argparse
from buildex import Box, Block, fill, place_block, region, update

args = argparse.ArgumentParser()
args.add_argument("--width", type=int, default=5)
w = args.parse_args().width

room = Box(0, 0, 0, w - 1, 3, w - 1)
with region(room.expanded(0, 2, 0)):          # refuse placements outside the plan
    fill(room.floor(), "cobblestone")
    for wall in room.walls():
        fill(wall, "oak_planks")
    x, y, z = room.anchor("south-center")
    place_block(x, 1, z, "air")
    place_block(x, 2, z, "air")
    with update():                            # stair shapes follow their neighbours
        for x in range(w):
            place_block(x, 4, 0, Block("oak_stairs", facing="south"))
```

```
$ buildex run room.py --origin 120 64 -30 -- --width 7
```

- Placements are staged and committed as one checkpoint when the script ends without an exception. An exception commits nothing, so a failed run needs no undo.
- Arguments after `--` are the script's `sys.argv[1:]`. The script's folder is on `sys.path`, so helpers can live in modules next to it.
- `Block(...)` validates against the server's block list and fills default properties; a mistake raises `BlockError` naming the valid values.
- For a material swap, use `catalog.variant_like("stone", old_block)` to keep the old shape and compatible properties. Skip the placement if it returns `None`. Use `catalog.variants(material)` to see available shapes or `catalog.variant(material, "stairs")` for a default stair. See [reference/catalog.md](reference/catalog.md).
- Without `with update():`, blocks are placed exactly as written: fences do not connect and stairs do not form corners.
- `offset(x, y, z, turns=1)` moves and turns everything placed inside it, so a piece of furniture is written once and placed facing any side.
- `region(...)` keeps placements inside the planned box or volume; `mask(...)` avoids overwriting what should stay.
- A `Volume` is any set of positions, built from boxes with `|`, `&`, `-`, `^`: `room - room.expanded(-1)` is the shell, `wall - door` the wall without its doorway.
- For a build of several parts (floors, rooms, bays, a facade), plan the boxes with `buildex.layout` instead of computing coordinates by hand.

### Planning rooms and what connects them

A door belongs to two rooms and a staircase to two floors. Declare each as a floating part and say with rules where its ends are; `solve()` finds a place that the walls, the other rooms and the furniture leave free, or raises `LayoutError` saying what is in the way. Never compute the position of a door or a staircase by hand.

```python
"""Two rooms, a door between them and a wardrobe."""
from buildex import fill, get_block, layout, region, save_layout
from buildex.layout import inside, level

WALLS = {"sides": 1, "down": 1}
floor = layout.Part("floor", axis="x", dx=18, dy=5, dz=9)
hall = floor.add("hall", dx=7, pad=WALLS)
bedroom = floor.add("bedroom", pad=WALLS)                 # takes the rest
bedroom.add("wardrobe", dx=1, dy=3, dz=5)

door = floor.add_floating("door", axis="x", dy=2, dz=1)   # walked through along x
near = door.add("near", dx=1, empty=True)                 # must stay free on both sides
door.add("opening")                                       # as long as the walls are thick
far = door.add("far", dx=1, empty=True)
floor.require(inside(near, hall), inside(far, bedroom), level(door, hall.inner, "down"))

plan = floor.solve()
save_layout(plan, tags=["plan"])
opening = plan["door/opening"].box
with region(plan.volume):
    for room in (hall, bedroom):
        fill(plan[room].shell - opening, "oak_planks")    # walls and floor, with the doorway cut
    fill(plan["wardrobe"].box, "bookshelf")

blocked = [p for p in plan[door].box if not get_block(*p).is_air]
if blocked:
    raise RuntimeError(f"the doorway is blocked at {blocked}")    # nothing is committed
```

- When `solve()` raises, change the plan as the message says: move or shorten furniture, free a size, correct a rule. `overlap=True` only hides the problem.
- Rules also line things up: `level(lobby, hallway, "east")` gives the free lobby the width that puts its east wall under that of the hallway.
- A room of several boxes, such as an L-shaped corridor or a room with a bay, is one part with `group=True`; its walls follow the outline.
- [reference/layout.md](reference/layout.md) has functions to copy for doors and stairs, and the rules in full. Read it before you plan more than this.

### Showing a plan

Players see every saved region in the world as glowing edges with its name at the center. Use that to show where things will go; never fill a plan with glass, concrete or other placeholder blocks.

```python
from buildex import Box, save_layout, save_region

save_layout(plan, tags=["plan"])                         # every named part: house, house.hall, house.upper
save_region(Box(12, 0, 0, 20, 12, 8), name="tower", tags=["plan"], color="yellow")
```

| Command | Blocks | Regions |
| --- | --- | --- |
| `buildex run house.py --origin X Y Z --preview` | not committed | saved |
| `buildex run house.py --origin X Y Z` | committed | saved |
| `buildex run house.py --origin X Y Z --no-regions` | committed | none saved, and this script's earlier ones are removed |

- The script needs no `if`: write the plan, the saves and the placements once and choose with the flag. Preview until the plan is right, then run. Use `--no-regions` for the run that finishes the build, when the boxes would only be in the way.
- Each run replaces the regions the same script saved before on that branch. Regions that are not saved again disappear, so there is nothing to clean up between previews.
- Each branch has its own: what a script saves as `gate` with `--worktree other` is `gate+other` in lists and in the world, beside the `gate` of `main`, and goes when the worktree is removed. Merging does not move regions: run the script on `main` after the merge (`--preview` is enough) to have them there.
- Pictures never show regions. Check a plan yourself with `print(plan.dump())`, and ask the player what they see.

## Undo and redo

- `buildex undo [--count N]` undoes the newest checkpoints of a branch, last in first out, whoever made them. It cannot skip a newer checkpoint to reach an older one. Check `buildex log` first when others may have built on the same branch.
- Undo restores every cell of the checkpoint, including cells a player or the game changed since (listed as `overridden`). `--keep` leaves those alone (listed as `skipped`).
- `buildex redo` reverses an undo exactly, including the blocks the undo overrode, so undo is always safe to try. Undone checkpoints can be redone until the next new checkpoint on that branch.
- `buildex diff --checkpoint cp-N` lists a checkpoint's cell changes.

## Worktrees

A worktree stores only the cells it changed; every other cell shows the live `main` world. Nothing in it touches the real world until it is merged. Use one when:

- several agents build at the same time: one worktree each, so their runs and undos do not interfere;
- you want to compare variants (`roof-gable`, `roof-flat`) in pictures before choosing;
- the change is large or risky and the player should see it before it is real (`/worktree view NAME` in game).

```
buildex worktree create roof-gable
buildex run roof.py --origin 120 70 -30 --worktree roof-gable
buildex capture roof-gable --box 116 60 -36 132 80 -20 --worktree roof-gable
buildex picture roof-gable --views iso-ne,iso-sw
```

`run`, `log`, `diff`, `undo`, `redo`, `capture` and `schematic save`/`place` take `--worktree NAME`. An agent working inside a worktree reports to the main agent instead of merging on its own. Before merging or resolving conflicts, read [reference/worktrees.md](reference/worktrees.md).

## Talking to the player

- `buildex players`: each player's eye position, facing, and the block they look at. Use it for "build it where I'm looking".
- `buildex region put NAME --box ... [--tag TAG] [--color NAME] [--ttl SECONDS]` names a box that players see; players make regions in game with `/region put NAME` from a WorldEdit selection. Use it to ask "here?" before there is a script. Scripts read regions with `regions.get(NAME)`, and `--region NAME` replaces `--box` in `capture`, `schematic save` and `worktree yield`. Both take the region of the branch they work on. For a program of yours, `buildex region list --json` prints them all.
- Tags group regions: `region list`, `show`, `hide` and `remove` take `--tag TAG`. Buildex adds `from_player`, `from_agent` (the CLI), `from_script` with `script_<file name>`, and `from_run` by itself. Remove only regions you made; those tagged `from_player` belong to the player.
- Players also see `last_change` (on a worktree `last_change.NAME`), the box of the branch's newest checkpoint, so they can find what you just did. It follows runs and undos by itself.
- `buildex annotate put ID ...` draws a line or a floating text that only players see; it is never part of the world or of pictures:

```
buildex region put house-site --box 120 64 -30 128 70 -22 --color yellow --ttl 1800
buildex annotate put question --at 124 72 -26 --text "house here?" --color yellow
buildex annotate remove question 'path-*'               # or --all
```

- `buildex tell TEXT [--player NAME] [--tp VIEW | --tp X Y Z]` sends one chat line of at most 45 characters. `--tp` adds a `[tp]` button that puts the player's eyes at that position. `--tp VIEW` takes the position and direction of a view kept with `buildex view put`, so the player sees what the picture shows (their own field of view may be wider or narrower). In the air they need to be flying.

## What the tools cannot do

- Scripts write block-entity data only for banners, heads, shelves, chiseled bookshelves and signs. Chests, barrels, pots and every other block entity are placed empty, and copying them (`get_blocks`/`place_blocks`, schematics) empties the copy. Sign text is plain text only.
- No entities can be placed or edited: no mobs, item frames, armor stands or displays.
- Pictures draw mobs, players (only with `--show default,player`), mannequins, displays, armor stands, item frames, paintings, boats, minecarts, end crystals and cushions. Mobs stand still in a neutral pose with their armour, held items, saddles and riders; no walking, attacking or other animation is drawn. Dropped items, projectiles and falling blocks are not drawn.
- Entities in a capture come from `main`. A worktree capture holds no mobs, and leaves out an entity when the worktree changed a block its bounding box touches or the block that holds it up (behind an item frame or painting, under a standing entity).
- Pictures draw the particles blocks give off by themselves (torch flames, campfire smoke, falling leaves, portals, drips). The renderer generates them from the blocks, the same every time for the same capture. Rare ones are often absent: most leaf blocks show no falling leaf.
- The renderer computes its own light, for the time `--time` gives (noon by default) under a clear sky, whatever the server's time and weather are. Pictures are close to the game but not identical.
- `catalog.query(color=...)` uses texture colors before biome tint: grass tops and leaves count as grey. Judge the candidates in pictures.
- A capture box is at most 400 × 384 × 400. Undo history keeps the newest 200 checkpoints per branch.
- The CLI cannot start or stop the server, change game rules, or run Minecraft commands.

## Reference files

Each entry says what the file holds that you cannot get from `--help`, a docstring or the error message. Read a file when its row applies.

| File | Read it | It tells you |
| --- | --- | --- |
| [reference/scripting.md](reference/scripting.md) | before the first script | Signatures and rules of `place_block`, `Block`, `Box`, `Volume`, the contexts (`offset`, `region`, `mask`, `batch`, `mirror`, `symmetry`, `repeat`), `fill`, `directions`, `update`, the record helpers, `regions`, `save_region` and `save_layout`. |
| [reference/layout.md](reference/layout.md) | when planning a build with more than one room or floor, walls that line up, or L-shaped and jutting parts | How `buildex.layout` sizes and positions a tree of parts, floating parts and the rules that place them, functions for doors and stairs, and how to read boxes, shells and gaps from the solved plan. |
| [reference/terrain.md](reference/terrain.md) | when building land or any large shape computed cell by cell | `place_array` and `get_array` for whole boxes as numpy arrays, `noise` (value, perlin, simplex, voronoi, fBm), and a worked island. |
| [reference/data-blocks.md](reference/data-blocks.md) | when placing a banner, head, shelf, chiseled bookshelf or sign | The constructor arguments of `Banner`, `Head`, `Shelf`, `Bookshelf`, `Sign` and what each reads back. |
| [reference/catalog.md](reference/catalog.md) | when changing materials, finding shapes or choosing blocks by name, tag, property or color | Variant lookup, compatible states, metadata and color search. |
| [reference/schematics.md](reference/schematics.md) | when saving, loading or placing `.schem` files | `schematics.load`/`save` in scripts, `buildex schematic` on the command line, and what data survives a file. |
| [reference/worktrees.md](reference/worktrees.md) | before merging or when branches conflict | What counts as a conflict, the three ways to resolve one (yield, edit, sync), and how to read the conflict table. |
| [reference/cli.md](reference/cli.md) | when a command's output or side effect is unclear | How to read the output of `run`, `log`, `undo`, `check`, `walk`, `players` and others, and rules `--help` leaves out (what makes a checkpoint, name rules, region tags and visibility, annotation and `tell` limits, in-game commands), and how the simc server differs. |
| [reference/game-server.md](reference/game-server.md) | when developing a game server on simc that uses maps built here | How `buildex publish` hands a branch and its regions to another server, and the Rust code that loads them. |
| [reference/errors.md](reference/errors.md) | when setup fails, or an error message does not say what to do | Setup errors and who fixes them, `world_changed`, the exception classes, and limits. Most errors name the bad value and the valid choices; act on the message first. |
