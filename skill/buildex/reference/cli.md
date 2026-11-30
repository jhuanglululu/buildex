# Buildex CLI reference

Every command, its flags, and real output. `buildex` here means the `buildex` command on PATH, or `uv run --project <buildex checkout>/python buildex` when it is not installed.

Rules that hold for every command:

- Every command reads `.buildex/config.toml` in the current directory, written by `buildex connect`. Captures and pictures are also stored under `.buildex/` in the current directory. Run every command from the same directory.
- Coordinates on the command line are absolute world coordinates. A box is two inclusive corners `X1 Y1 Z1 X2 Y2 Z2`, in any order.
- `--worktree NAME` selects the branch; the default is `main`, the real world.
- `--region NAME` can replace `--box` in `capture`, `schematic save`, `worktree yield` and `annotate put`. It uses the box of the named region (`buildex region list`). `region put` itself takes only `--box`.
- An error from the plugin prints `error CODE: MESSAGE` on stderr and exits 1. A local error prints `error: MESSAGE` and exits 1. A bad command line prints usage and exits 2.
- List commands (`log`, `diff`, `worktree conflicts`) take `--page N` (from 1, default 1) and `--limit N` (default 50). When there is more than one page they end with a line like `page 1/7  (4 of 25)`.
- Block states are printed without the `minecraft:` prefix.

## Contents

- [connect](#connect)
- [run](#run)
- [log](#log), [diff](#diff), [undo](#undo), [redo](#redo)
- [worktree](#worktree): create, list, conflicts, yield, sync, merge, remove
- [capture](#capture), [picture](#picture), [assets extract](#assets-extract)
- [schematic](#schematic): save, info, place
- [players](#players), [region](#region), [annotate](#annotate), [tell](#tell)
- [In game](#in-game)

## connect

```
buildex connect [--url URL] [--world NAME] [--token TOKEN]
```

Checks the connection and writes `url`, `world` and `token` to `.buildex/config.toml`. Options not given keep their saved values. `--world` is required the first time. The default URL is `ws://127.0.0.1:25570/buildex`. `--token` is needed only for a plugin that listens on a non-loopback address, and must be given together with `--url` on the same command.

```
$ buildex connect --url ws://127.0.0.1:25570/buildex --world world
connected world  y -64..319  plugin 0.1.0  minecraft 26.3  ws://127.0.0.1:25570/buildex
```

Without a saved world, every other command fails with:

```
error: No world is configured in .buildex/config.toml. Run `buildex connect --world NAME` first.
```

An unknown world: `error world_not_found: World "nope" not found; this server has world.`

## run

```
buildex run SCRIPT --origin X Y Z [--worktree NAME] [-- SCRIPT_ARGS...]
```

Runs the Python file SCRIPT. `--origin` is the absolute world position of the script's `(0, 0, 0)`. Arguments after `--` become the script's `sys.argv[1:]`. The placements are committed as one checkpoint only when the script finishes without an exception (`sys.exit()` and `sys.exit(0)` count as finishing). The worktree must already exist (`buildex worktree create`).

The script's own prints come first. Then one of these:

```
$ buildex run tower.py --origin 100 0 100 -- --height 3
main cp-1  placed 25  replaced 0  box 100 0 100 .. 102 3 102
palette  stone 24  oak_stairs 1
```

- `placed`: cells whose block changed. `replaced`: of those, cells that were not air before. `box`: the bounds of the changed cells. `palette`: the eight most placed block ids with counts, then `+N more`.

```
main  nothing changed
```

Every placement already matched the branch. No checkpoint is made, so `log`, `undo` and `redo` are unaffected.

```
main  nothing placed
```

The script placed nothing. No checkpoint.

When the script raises, the traceback (starting at the script's frame) goes to stderr, followed by `the script raised; nothing was committed`, and the exit status is 1:

```
buildex.errors.BlockError: oak_stairs has no facing=up; valid: east, north, south, west
the script raised; nothing was committed
```

When a block the script read changed before the commit (a player or another agent edited it), nothing is committed:

```
error world_changed: The world changed at [200, 0, 200] since the script read it; nothing was changed, run the script again.
```

A missing file: `error: script not found: /abs/path/missing.py` (exit 2). A missing worktree:

```
error worktree_not_found: Worktree "ghost" not found in world world; existing worktrees: wt. The world itself is the branch "main".
```

With no worktrees the message reads `...; the world has no worktrees. The world itself is the branch "main".`

## log

```
buildex log [--page N] [--limit N] [--worktree NAME]
```

The branch's checkpoints, newest first: id, kind (`run`, `schematic`, `merge`, `yield`), label (script or schematic file name, merged worktree, or the branch yielded to), origin, placed, replaced, local time.

```
$ buildex log
cp-8  merge  roof-a    origin 300 0 300  placed 8   replaced 1  2026-11-24 15:08
cp-3  run    tower.py  origin 100 0 100  placed 33  replaced 0  2026-11-24 15:08
```

After undoing everything:

```
main  no checkpoints
2 undone checkpoints can be redone
```

Checkpoint ids `cp-N` are numbered across all branches of the world, so a branch's ids have gaps. The plugin keeps the newest 200 checkpoints per branch by default; older ones cannot be undone or diffed.

## diff

```
buildex diff [--checkpoint ID] [--page N] [--limit N] [--worktree NAME]
```

The changes of one checkpoint (the newest when `--checkpoint` is not given): the checkpoint line, then `x y z  before -> after` per cell.

```
$ buildex diff --checkpoint cp-1 --limit 4
cp-1  run  tower.py  origin 100 0 100  placed 25  replaced 0  2026-11-24 15:07
100 0 100  air -> stone
101 0 100  air -> stone
102 0 100  air -> stone
100 1 100  air -> stone
page 1/7  (4 of 25)
```

Undone checkpoints are not in the log and cannot be diffed:

```
error checkpoint_not_found: Checkpoint cp-9 is not in the log of main; it is undone, was dropped as too old, or was never on this branch.
```

## undo

```
buildex undo [--count N] [--keep] [--worktree NAME]
```

Undoes the branch's newest N checkpoints (default 1), whoever made them. Every cell goes back to its block from before the checkpoint, including cells that changed since (a player's edit, or the game's own updates such as grass spreading). Those are listed as `overridden` with the block that was there (`was ...`). Cells that already hold their earlier block are not written and not listed. `restored` counts the cells written, overridden ones included.

```
$ buildex undo
main cp-1 undone  restored 24  overridden 1
100 1 100  was oak_stairs[facing=east]
```

With `--keep`, changed cells are left as they are and listed as `skipped`:

```
$ buildex undo --keep
main cp-1 undone  restored 21  skipped 2
102 0 100  expected stone  found oak_stairs
100 1 100  expected stone  found oak_stairs[facing=east]
```

With more than one checkpoint, one line per checkpoint and then the totals:

```
$ buildex undo --count 2 --worktree taller
taller cp-12 undone
taller cp-9 undone
restored 50  overridden 0
```

Asking for more checkpoints than the branch has undoes nothing:

```
error not_enough_checkpoints: The branch main has 0 checkpoints; undo at most that many.
```

Undoing a `merge` checkpoint on `main` un-merges the worktree. Undoing a `yield` checkpoint on a worktree puts its dropped cells back. On a worktree nothing else edits the overlay, so `overridden` and `skipped` are always 0 there.

## redo

```
buildex redo [--count N] [--keep] [--worktree NAME]
```

Redoes the most recently undone checkpoints. Each cell returns to the block it held just before the undo, including blocks the undo overrode, so undo followed by redo leaves the world as it was. Cells changed since the undo are overridden and listed, or with `--keep` left alone and listed as skipped. The checkpoint returns to the log with its old id.

```
$ buildex redo
main cp-1 redone  restored 24  overridden 0
```

Undone checkpoints can be redone until the next new checkpoint on that branch (a run or schematic place that changed a cell, a merge, or a yield; a run that changed nothing makes no checkpoint and keeps them). After that:

```
error nothing_to_redo: The branch main has no undone checkpoints to redo.
```

## worktree

A worktree is a named branch stored only in the plugin. It records, for each cell it changed, its block and the `main` block at the time it first wrote the cell (the base). Cells it has not written show the live `main` world. Names are 1 to 32 of `a-z`, `0-9`, `_`, `-`, starting with a letter or digit; `main` is reserved.

### worktree create

```
$ buildex worktree create roof-a
roof-a created
```

```
error worktree_exists: Worktree "wt" already exists in world world; choose another name.
error invalid_worktree_name: Worktree name "Bad" is not valid; use 1 to 32 of a-z, 0-9, _ and -, starting with a letter or digit.
```

### worktree list

```
$ buildex worktree list
roof-a  2 checkpoints  8 cells  box 300 0 300 .. 302 0 302  merged at main cp-8
roof-b  1 checkpoint   9 cells  box 301 0 301 .. 303 0 303
```

`no worktrees` when there are none. `merged at main cp-N` is cleared when that merge is undone and when the worktree gets a new checkpoint.

### worktree conflicts

```
buildex worktree conflicts [--page N] [--limit N] A B
```

Lists the cells in conflict between two branches; either may be `main`.

- Between a worktree and `main`: a cell the worktree wrote where `main` now differs from both the recorded base and the worktree's block. The table has `base main WORKTREE` columns, whichever order A and B are given in.
- Between two worktrees: a cell both wrote with different blocks.

```
$ buildex worktree conflicts main roof-a
2 cells in box 300 0 300 .. 302 0 302
x    y  z    base  main                      roof-a
300  0  300  air   oak_stairs[facing=south]  stone
302  0  302  air   oak_stairs[facing=west]   stone

$ buildex worktree conflicts roof-a roof-b
4 cells in box 301 0 301 .. 302 0 302
x    y  z    roof-a  roof-b
301  0  301  stone   oak_stairs[facing=north,half=bottom,shape=straight,waterlogged=false]
...

$ buildex worktree conflicts roof-a main
roof-a main  no conflicts
```

### worktree yield

```
buildex worktree yield NAME OTHER [--box X1 Y1 Z1 X2 Y2 Z2 | --region NAME]
```

NAME drops its own change at every cell that conflicts with OTHER (a worktree or `main`), so OTHER's block wins there. With `--box` or `--region`, only conflicts inside that box. One checkpoint of kind `yield` on NAME, which `undo --worktree NAME` reverses. With nothing to drop there is no checkpoint.

```
$ buildex worktree yield roof-a main --box 300 0 300 300 0 300
roof-a cp-6  dropped 1 cell

$ buildex worktree yield roof-b roof-a
roof-b cp-7  dropped 4 cells

$ buildex worktree yield roof-a main
roof-a  dropped 0 cells
```

### worktree sync

```
buildex worktree sync NAME
```

For every cell in conflict with `main`, takes the current `main` block as the new base. The worktree keeps its own blocks, and those conflicts end, so a merge will write the worktree's blocks over what `main` holds now. Not a checkpoint; it cannot be undone.

```
$ buildex worktree sync roof-a
roof-a synced 1 cell
```

### worktree merge

```
buildex worktree merge NAME
```

Writes the worktree's blocks to `main` as one checkpoint of kind `merge` on `main`. Cells where `main` already holds the worktree's block are not written or counted. The worktree is kept and marked merged.

```
$ buildex worktree merge roof-a
main cp-8  merged roof-a  placed 8
```

With any conflict against `main`, nothing is applied, the conflicts go to stderr, and the exit status is 1:

```
conflict with main: 2 cells
x    y  z    base  main                      roof-a
300  0  300  air   oak_stairs[facing=south]  stone
302  0  302  air   oak_stairs[facing=west]   stone
nothing applied
```

When `main` already holds every block: `error nothing_to_merge: Main already holds every block of worktree "roof-a"; there is nothing to merge.`

### worktree remove

```
buildex worktree remove (NAME... | --merged | --all) [--force]
```

Deletes worktrees and their history. A NAME may be a glob pattern such as `'roof-*'`; quote it, or the shell expands it first. `--merged` picks every worktree that is merged or has no cells, which are the ones that need no `--force`; `--all` picks every worktree. A worktree with cells that was never merged (or whose merge was undone) needs `--force`. Every target is checked before any is removed: an unknown name, a pattern that matches nothing, or an unmerged worktree without `--force` removes nothing, and the error lists all of them.

```
$ buildex worktree remove roof-a roof-b
error worktree_unmerged: roof-b (9 cells) is not merged into main; merge it, or remove with --force to discard its changes.
nothing removed
$ buildex worktree remove 'roof-*' --force
roof-a removed
roof-b removed
$ buildex worktree remove --merged
wall-c removed
```

`no worktrees` (or `no merged worktrees` with `--merged`) when `--merged` or `--all` finds none. An unknown name: `error worktree_not_found: No worktree is named 'zz' or matches 'tower-*'; worktrees: roof-a, roof-b.`

## capture

```
buildex capture NAME (--box X1 Y1 Z1 X2 Y2 Z2 | --region NAME) [--worktree NAME]
buildex capture list
buildex capture remove (NAME... | --all)
```

Saves a frozen copy of a box of a branch under NAME in `.buildex/`, replacing any capture of that name. Only 16×16×16 sections not already stored are downloaded. Names are 1 to 64 of `a-z`, `0-9`, `_`, `-`, starting with a letter or digit, and not `list` or `remove`. A capture box is at most 400 × 384 × 400. Entities in a capture always come from `main`, also for a worktree capture.

```
$ buildex capture tower-before --box 98 -1 98 104 5 104
tower-before  main  7x7x7  2 sections (2 new)

$ buildex capture tower-taller --box 98 -1 98 104 7 104 --worktree taller
tower-taller  taller  7x9x7  2 sections (1 new)

$ buildex capture list
tower-taller  taller  box 98 -1 98 .. 104 7 104  2 sections  2026-11-24 15:08
tower-before  main    box 98 -1 98 .. 104 5 104  2 sections  2026-11-24 15:08

$ buildex capture remove tower-taller
tower-taller removed
1 section freed

$ buildex capture remove 'tower-*'
tower-before removed
2 sections freed
```

`remove` takes names, quoted glob patterns such as `'tower-*'`, or `--all`, and then deletes the sections no remaining capture lists. An unknown name or a pattern that matches nothing removes nothing: `error: No capture is named 'zz'; captures: tower-before.` followed by `nothing removed`.

`no captures` when there are none. A box that is too large: `error limit_exceeded: params.box is 501 × 11 × 11 blocks; a capture box is at most 400 × 384 × 400.`

## picture

```
buildex picture CAPTURE... (--views LIST | --eye X Y Z (--look-at X Y Z | --yaw DEG --pitch DEG) [--fov N]) [--width N] [--height N] [--out DIR] [--no-skins]
```

Renders one or more captures and prints the path of each picture, relative to the current directory. Pictures are PNG files in `.buildex/pictures/` (or `--out DIR`), named `<capture>-<view>.png`, or `<capture>-pose.png` for `--eye`. A later picture with the same capture and view replaces the file.

- `--views`: comma-separated, from `top north south east west iso-ne iso-nw iso-se iso-sw`. Side views are level and named for the side the camera stands on (`north` looks south at the north face). `iso-*` views look 35° down from the named corner. `top` looks straight down with north at the top of the picture. Each view is fitted to the capture's box, including the air in it.
- `--eye X Y Z --look-at X Y Z`: a perspective camera at absolute world coordinates (decimals allowed). `--fov` is the vertical field of view in degrees, default 70.
- `--eye X Y Z --yaw DEG --pitch DEG`: the same camera pointed by Minecraft angles, as `buildex players` prints them: yaw 0 looks south (+z), 90 west (-x), 180 north, -90 east; positive pitch looks down. `--pitch` must be from -90 to 90; a pitch steeper than 89.9 is drawn at 89.9. Passing a player's eye, yaw and pitch gives a picture of what that player sees.
- `--no-skins`: do not download skins. Without it, `picture` first asks the renderer which skins the captures need (players, mannequins, player heads, head items) and downloads the missing ones from `https://textures.minecraft.net/texture/<hash>` into `.buildex/skins/`. A failed download prints `warning: Skin HASH not downloaded (...); that player gets the default skin.` and the picture is still rendered. A profile with only a name and no texture keeps the default skin.
- `--width`, `--height`: pixels, default 1024 × 768.
- `--out DIR`: write the pictures to `DIR` (relative to the current directory, created if missing) instead of `.buildex/pictures/`.

```
$ buildex picture tower-before tower-taller --views iso-ne,north
.buildex/pictures/tower-before-iso-ne.png
.buildex/pictures/tower-before-north.png
.buildex/pictures/tower-taller-iso-ne.png
.buildex/pictures/tower-taller-north.png

$ buildex picture tower-before --eye 110.5 6 95.5 --look-at 101 2 101 --fov 60
.buildex/pictures/tower-before-pose.png

$ buildex players
Alex  eye 101.5 5.6 92.5  yaw 0.0  pitch 20.0
$ buildex picture tower-before --eye 101.5 5.62 92.5 --yaw 0 --pitch 20
.buildex/pictures/tower-before-pose.png
```

Players, and mannequins whose custom name is always shown, get a name label above the head.

Open the PNG files with the Read tool to look at them.

Errors:

```
buildex: error: --eye needs either --look-at X Y Z or --yaw DEG --pitch DEG
buildex: error: --yaw and --pitch go together
buildex: error: --look-at, --yaw, --pitch and --fov go with --eye
error: --pitch must be between -90 and 90, got 95
error: Unknown view 'front'; views: top north south east west iso-ne iso-nw iso-se iso-sw (comma separated)
error: No capture is named 'nope'; captures: tower-before, tower-taller.
error: No complete Minecraft 26.3 assets at PATH. Run `buildex assets extract`.
error: Cannot find buildex-render. Looked at: ...
```

The last two are setup problems for the owner (see the setup section of the skill).

The renderer is found through the environment variable `BUILDEX_RENDER`, then `buildex-render` on PATH, then `renderer/.build/release/` and `renderer/.build/debug/` of the checkout the `buildex` package was loaded from.

## assets extract

```
buildex assets extract [--jar PATH] [--version VERSION] [--force]
```

Copies the vanilla files the renderer reads out of a Minecraft client jar into `~/Library/Application Support/buildex/assets/VERSION/`. Needed once per Minecraft version. Without `--jar`, it looks for the jar of the connected server's version (or `--version`) at `~/Library/Application Support/minecraft/versions/VERSION/VERSION.jar`, then in the Modrinth app's `~/Library/Application Support/ModrinthApp/meta/versions/` and `~/Library/Application Support/com.modrinth.theseus/meta/versions/` (folders named `VERSION` or `VERSION-*`, jar `<folder>.jar`), then `~/.gradle/caches/fabric-loom/VERSION/minecraft-client.jar`. A jar whose own `version.json` names another version is skipped. `--force` extracts again even when the folder is complete. Output: `assets 26.3 extracted  N files  PATH`, or `assets 26.3 already extracted  N files  PATH  (--force extracts again)`.

After extracting, and also when the assets were already extracted but `face-colors.json` is missing or for another version, it runs `buildex-render face-colors` (found as for `picture`) to write `PATH/face-colors.json`, the face colors `catalog.query(color=...)` searches. A second line reports it:

```
face colors 26.3 computed  PATH/face-colors.json
face colors not computed: buildex-render was not found; color search (catalog.query(color=...)) needs the renderer built. Build it with `swift build -c release` in renderer/, or set BUILDEX_RENDER to its path.
face colors not computed: RENDERER is too old to compute them; color search (catalog.query(color=...)) needs the renderer built again. Build it with ...
```

The extraction succeeds (exit 0) in every case; only color search waits for the file. When the file is already there and current, nothing is printed about it.

## schematic

Sponge `.schem` files at ordinary paths, relative to the current directory. The path must end in `.schem`.

### schematic save

```
buildex schematic save FILE (--box X1 Y1 Z1 X2 Y2 Z2 | --region NAME) [--overwrite] [--worktree NAME]
```

Writes a box of a branch as a Sponge version 3 file. Refuses an existing file without `--overwrite`. The count is of non-air blocks.

```
$ buildex schematic save tower.schem --box 100 0 100 102 4 102
tower.schem  3x5x3  33 blocks
$ buildex schematic save tower.schem --box 100 0 100 102 4 102
error: tower.schem already exists. Pass --overwrite to replace it.
```

### schematic info

```
$ buildex schematic info tower.schem
tower.schem  3x5x3  33 blocks
palette  stone 32  oak_stairs 1
```

### schematic place

```
buildex schematic place FILE --origin X Y Z [--skip-air] [--worktree NAME]
```

Places a Sponge version 2 or 3 file with its minimum corner at `--origin`, as one checkpoint of kind `schematic`. The file's air cells are placed too (clearing what is there) unless `--skip-air` is given. The output has the same form as `run`; when every cell already matches, it prints `main  nothing changed` and makes no checkpoint.

```
$ buildex schematic place tower.schem --origin 120 0 100
main cp-10  placed 33  replaced 0  box 120 0 100 .. 122 4 102
palette  stone 32  oak_stairs 1
```

Only banners, heads, shelves, chiseled bookshelves and signs keep their block-entity data through a schematic. A sign keeps its text as plain text: `schematic save` writes it as vanilla sign data that WorldEdit loads, and `schematic place` of a file saved by WorldEdit places its signs with the plain text of each line, without colours, formatting or click events. Chests and other block entities are placed as empty blocks.

## players

```
$ buildex players
Alex   eye 101.5 5.6 96.3  yaw -12.5  pitch 20.0
Steve  eye 0.5 1.6 0.5     yaw 0.0    pitch 0.0
```

The players in the connected world with their eye position (rounded to 0.1), yaw and pitch in Minecraft degrees. When a player looks at a block within 128 blocks, the line ends with `looking at X Y Z BLOCK FACE`, for example `looking at 101 4 101 stone up`: the block's position, its id without properties, and the face looked at. The lookup goes only through loaded chunks: a player looking into unloaded chunks has no `looking at`. Spectators, invisible players and vanished players are left out. `no players` when there are none. Yaw 0 faces south (+z), 90 west, 180 north, -90 east; pitch is positive looking down, 90 straight down. `buildex picture --eye ... --yaw ... --pitch ...` takes these numbers as printed.

## region

Named boxes of a world, stored by the plugin and kept across restarts. Names are 1 to 32 of `a-z`, `0-9`, `_`, `-`, starting with a letter or digit. Players can also make them in game with `/region put NAME`.

```
buildex region put NAME --box X1 Y1 Z1 X2 Y2 Z2 [--description TEXT]
buildex region list
buildex region remove NAME
```

```
$ buildex region put yard --box 150 0 150 140 3 160 --description "test yard"
yard  box 140 0 150 .. 150 3 160
$ buildex region list
plot  box 160 0 160 .. 165 2 165
yard  box 140 0 150 .. 150 3 160  test yard
$ buildex region remove plot
plot removed
```

`put` with an existing name replaces it. `no regions` when there are none. Removing an unknown name: `error region_not_found: Region "zz" not found in world world; the world has no regions.` Using an unknown name with `--region`: `error: No region named 'plot'. Known regions: yard.`

## annotate

Markers drawn in the world for players to see. They are never part of the world, of captures or of pictures. Each expires after its time to live and all are gone when the server restarts. At most 128 per world.

```
buildex annotate put ID (--box X1 Y1 Z1 X2 Y2 Z2 | --region NAME | --line X1 Y1 Z1 X2 Y2 Z2 | --at X Y Z) [--text TEXT] [--color NAME] [--ttl SECONDS]
buildex annotate list
buildex annotate remove ID
```

- `--box` / `--region`: the twelve edges drawn as thin glowing bars, covering whole blocks. A box that needs more than 96 displays is refused with `limit_exceeded`.
- `--line`: dust particles from the first point to the second. The six numbers are used exactly as written, whole or decimal, so a line can run along any face or edge of a block: `--line 0 65 0 5 65 0` runs along the top north edge of the blocks at y 64, z 0, x 0 to 4 (from the north-west top corner of the block at 0 64 0 to x 5).
- `--at`: a text label at a point; needs `--text`. A coordinate written as a whole number (`3`, `-12`) is the centre of that block on that axis and is sent as `3.5`, `-11.5`; one written with a decimal point (`3.0`, `65.25`) is sent exactly.
- In `--line` and `--at`, other number forms such as `1e3` are refused.
- `--text`: only with `--at`, at most 256 characters. Boxes and lines have no caption; to name one, put a separate label annotation next to it (see the example below). `--color`: one of the 16 dye colors `white orange magenta light_blue yellow lime pink gray light_gray cyan purple blue brown green red black`, default `orange`. `--ttl`: 1 to 86400 seconds, default 1800.
- IDs are 1 to 64 of `A-Z`, `a-z`, `0-9`, `_`, `-`. Putting an existing ID replaces that annotation.

```
$ buildex annotate put door --box 101 0 99 101 1 99 --color yellow
door  box 101 0 99 .. 101 1 99  yellow  expires 03:38
$ buildex annotate put door-label --at 101 2 99 --text "door here" --color yellow
door-label  at 101.5 2.5 99.5  yellow  "door here"  expires 03:38
$ buildex annotate put path --line 100 0 90 100 0 99 --ttl 600
path  line 100 0 90 .. 100 0 99  orange  expires 03:18
$ buildex annotate put edge --line 0 65 0 5 65 0
edge  line 0 65 0 .. 5 65 0  orange  expires 03:38
$ buildex annotate put note --at 101 5 101 --text "roof" --color light_blue
note  at 101.5 5.5 101.5  light_blue  "roof"  expires 03:39
$ buildex annotate put exact --at 101.0 5.25 101 --text "x"
exact  at 101 5.25 101.5  orange  "x"  expires 03:39
$ buildex annotate list
door        box 101 0 99 .. 101 1 99    yellow                   expires 03:38
door-label  at 101.5 2.5 99.5           yellow      "door here"  expires 03:38
edge        line 0 65 0 .. 5 65 0       orange                   expires 03:38
exact       at 101 5.25 101.5           orange      "x"          expires 03:39
note        at 101.5 5.5 101.5          light_blue  "roof"       expires 03:39
path        line 100 0 90 .. 100 0 99   orange                   expires 03:18
$ buildex annotate remove path
path removed
```

`no annotations` when there are none. Errors:

```
buildex: error: only a label has text: --text goes with --at X Y Z; to name a box or line, add a separate label with --at
error: An annotation placed with --at is a label and needs --text.
error: Unknown color 'teal'. Colors: white, orange, magenta, ...
error annotation_not_found: Annotation "zz" not found in world world (it may have expired); the world has no annotations.
```

## tell

```
buildex tell TEXT [--player NAME] [--tp X Y Z [--yaw DEG] [--pitch DEG]]
```

Sends `[Buildex] TEXT` as one chat line to one player (name in any case) or to every player in the world. TEXT is at most 45 characters with no control characters. With `--tp`, the line has a `[tp]` button that moves the clicking player so their eyes are at X Y Z (decimals allowed), keeping their own facing unless `--yaw`/`--pitch` are given. The feet block (1.62 below the eyes) and the block above it must be passable; otherwise the line is sent without the button. The button works for 30 minutes.

```
$ buildex tell "tower is done, have a look" --tp 101.5 6.62 95.5 --yaw 0 --pitch 30
told 2 players
$ buildex tell "inside stone" --player alex --tp 0.5 -5 0.5
told Alex  (teleport target blocked; sent without the button)
```

Errors: `error: The text is 52 characters; tell sends at most 45.`, `error no_players: No players are in world world.`, `error player_not_found: No player named nobody is in world world.`

## In game

For the player, not for the CLI:

- `/worktree view NAME` shows a worktree in place of the world, to that player only, without changing the world. The player can fly and pass through blocks only the world has; nothing they do changes the world. `/worktree leave` (or `/worktree view main`) ends it and returns them to where they started. Needs the permission `buildex.worktree.view` (operators by default) and the PacketEvents plugin.
- `/region put NAME` stores the player's WorldEdit selection as a region; `/region list [page]`; `/region remove NAME`. Needs `buildex.region` (operators by default). When another plugin owns `/region`, it is `/buildex:region`.
