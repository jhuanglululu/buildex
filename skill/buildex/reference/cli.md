# Buildex CLI: output and rules

`buildex COMMAND --help` lists every flag. This file holds what the help text does not: how to read each command's output, and what a command does beyond its flags. Worktree commands are in [worktrees.md](worktrees.md), schematic commands in [schematics.md](schematics.md).

## Every command

- An error from the plugin prints `error CODE: MESSAGE` on stderr and exits 1. A local error prints `error: MESSAGE` and exits 1. A bad command line prints usage and exits 2.
- `log`, `diff` and `worktree conflicts` are paged with `--page N` and `--limit N` (default 50). With more than one page they end with a line like `page 1/7  (4 of 25)`.
- Block states are printed without the `minecraft:` prefix.
- A box may give its two corners in any order.
- Coordinates can be written apart or with commas: `--eye -3 72 0`, `--eye -3,72,0`, `--box "0, 64, 0, 9, 70, 9"`.

## run

```
$ buildex run tower.py --origin 100 0 100 -- --height 3
main cp-1  placed 25  replaced 0  box 100 0 100 .. 102 3 102
palette  stone 24  oak_stairs 1
```

- The script's own prints come first.
- `placed`: cells whose block changed. `replaced`: of those, cells that were not air before. `box`: the bounds of the changed cells. `palette`: the eight most placed block ids, then `+N more`.
- `main  nothing changed`: every placement already matched the branch. `main  nothing placed`: the script placed nothing. Neither makes a checkpoint, so `log`, `undo` and `redo` are unaffected.
- `regions  3 saved  1 removed`: the regions the script saved, and those of its last run on the branch that are gone. The line is left out when there are none of either. A run that places nothing still saves its regions.
- `--preview` commits nothing: `main  preview  449 placements not committed`, then the regions line. The count is the cells the script placed, including those that already match.
- `--no-regions` commits, saves no region and removes those of the last run: `regions  0 saved  (--no-regions)  3 removed`.
- A script is known by its file name. Two scripts with the same file name replace each other's regions; a renamed script leaves its old ones behind (`region remove --tag script_<old name>`).
- When the script raises, the traceback goes to stderr followed by `the script raised; nothing was committed`, no region changes, and the exit status is 1. `sys.exit()` and `sys.exit(0)` count as finishing.
- A worktree named with `--worktree` must already exist.

## log and diff

```
$ buildex log
cp-8  merge  roof-a    origin 300 0 300  placed 8   replaced 1  2026-11-24 15:08
cp-3  run    tower.py  origin 100 0 100  placed 33  replaced 0  2026-11-24 15:08
```

- Newest first. The columns are id, kind (`run`, `schematic`, `merge`, `yield`), label (script or schematic file, merged worktree, or the branch yielded to), origin, counts and local time.
- Checkpoint ids are numbered across all branches of the world, so one branch's ids have gaps.
- After an undo the log ends with a line like `2 undone checkpoints can be redone`.
- The plugin keeps the newest 200 checkpoints per branch. Older ones, and undone ones, cannot be diffed.
- `diff` prints the checkpoint line, then `x y z  before -> after` per cell.

## undo and redo

```
$ buildex undo
main cp-1 undone  restored 24  overridden 1
100 1 100  was oak_stairs[facing=east]

$ buildex undo --keep
main cp-1 undone  restored 21  skipped 2
102 0 100  expected stone  found oak_stairs
```

- `restored` counts the cells written, overridden ones included. Cells that already hold their earlier block are not written and not listed.
- With `--count N` there is one line per checkpoint and then the totals. Asking for more checkpoints than the branch has undoes nothing.
- Redo returns each cell to the block it held just before the undo, and the checkpoint returns to the log with its old id.
- A new checkpoint on the branch (a run or schematic place that changed a cell, a merge, a yield) discards the undone ones. A run that changed nothing keeps them.
- Undoing a `merge` checkpoint on `main` un-merges the worktree. Undoing a `yield` checkpoint puts the dropped cells back.

## capture

```
$ buildex capture tower-taller --box 98 -1 98 104 7 104 --worktree taller
tower-taller  taller  7x9x7  2 sections (1 new)
```

- Capture names are 1 to 64 of `a-z`, `0-9`, `_`, `-`, starting with a letter or digit, and not `list` or `remove`.
- Entities in a capture come from `main`. A `main` capture holds every mob in the box. A worktree capture holds no mobs, and leaves out an entity when the worktree changed a block its bounding box touches or the block that holds it up.
- A capture taken before mobs were recorded holds none; capture again to see them.
- `capture remove`, `view remove`, `worktree remove` and `annotate remove` take several names, quoted glob patterns or `--all`.
- `capture list` shows each capture's branch, box and time. `capture remove` deletes captures and the stored sections no remaining capture uses.

## publish

```
$ buildex publish maps/arena --worktree red-base
red-base  1031 chunks  4 regions  maps/arena
```

- Writes `maps/arena/world.simc` and `maps/arena/regions.json` for a game server on simc, and replaces those of an earlier publish. The regions are those the branch shows. See [game-server.md](game-server.md).
- Only the simc server has it.

## view

- `view put NAME` replaces a view of that name. It takes `--eye X Y Z` with `--look-at` or `--yaw --pitch`, or `--from-player PLAYER` for where that player stands and looks at the moment. `--fov` counts for pictures only.
- Views are kept in `.buildex/views.json` of the project, in absolute world coordinates. They belong to no capture: a view works on every capture that holds what it looks at.
- The names of the built-in views and `pose` are taken.

## picture

- `--views` takes built-in views and your own mixed. Files are named `<capture>-<view>.png`.
- `--cut SIDE=N` leaves out every block past the coordinate N toward that side; several are separated by commas (`--cut up=68,west=110`). Built-in views are fitted to what is left. Light is worked out from the whole capture, so a room cut open looks as bright as it is with its roof on. The file name gets the cut: `house-top-up68.png`.
- `--eye` takes absolute world coordinates, decimals allowed. A pitch steeper than 89.9 is drawn at 89.9.
- `--time` and `--show` change only the picture; one capture can be drawn at several times and with several selections.
- `--show LIST` is ids and sets separated by commas, applied left to right starting from nothing; a leading `-` removes. Write a list that starts with `-` as `--show=-sky`. Ids: `blocks`, `sky`, `labels`, one per entity type (`zombie`, `item_frame`, `player`) and one per particle type (`flame`, `campfire_cosy_smoke`). Sets: `default` (every id but `player`), `entities`, `players`, `mobs`, `hostile`, `passive`, `particles`. A name that is neither is an error that lists close names.
- Without `blocks`, entities keep the light the blocks give them. Without `sky` the background is the horizon's colour. A label is drawn only when `labels` and its player's type are both selected. A rider whose vehicle is hidden stays at its seat.
- A particle type that is not selected is still worked out, so what it spawns is still drawn: `default,-dripping_water` keeps the splashes.
- Mobs are drawn standing still, turned as captured, with armour, held items, saddles and riders. Invisible mobs show only their equipment.
- Players, and mannequins whose custom name is always shown, get a name label above the head.
- Skins come from texture data only. A player, mannequin or player head whose profile has a name and no texture is drawn with the default skin, and so is any skin whose download failed (a warning is printed and the picture is still rendered).
- The renderer is found through `BUILDEX_RENDER`, then `buildex-render` on PATH, then `renderer/.build/release/` and `renderer/.build/debug/` of the checkout the package was loaded from.

## slice

- `--y N` is a floor plan with north at the top. `--z N` is seen from the south and `--x N` from the west, with the top at the top.
- Each kind of block gets one character, a letter of its name where one is free; the list under the layer says which. A dot is air. Properties are not shown: a door's halves and a stair's directions look the same.

## check

```
$ buildex check house-v2
half  12
  4 x rose_bush  without its upper half:  8 64 29,  12 64 29,  28 64 29,  32 64 29
  ...
unconnected  2
  2 x glass_pane  not joined to its neighbors as the game would:  11 65 34,  11 66 34
nothing found: floating leak falling unsupported sign
```

| Rule | Finds |
| --- | --- |
| `floating` | Groups of blocks joined face to face that touch neither the bottom nor an edge of the capture. Joined only along an edge or corner counts as loose. |
| `leak` | Water and lava beside or above a place they would flow into, plants and torches they would wash away included. Waterlogged blocks are not looked at. |
| `falling` | Sand, gravel, concrete powder and anvils over air, a fluid or a plant. |
| `unsupported` | Plants on ground they do not grow on; torches, carpets, rails, lanterns, ladders, signs, banners, buttons and vines without the block they need. |
| `half` | Doors, beds and tall plants without their other part. |
| `unconnected` | Fences, panes, bars, walls, gates and stair corners whose state differs from the one the game gives them. |
| `sign` | Signs with no text, or none on one side; of a wall sign only the front counts, while every hanging sign shows both. Lines wider than the sign, of which the game draws only the first part: 90 pixels fit on a sign, 60 on a hanging sign. |

- `buildex check house garden` checks several captures, each under its name.
- Most letters are 6 pixels wide, Chinese ones 9, and bold adds one (half of one to Chinese), so 15 letters or 10 Chinese ones fit on a sign, and 10 or 6 on a hanging sign. Translations count as text but not toward the width.
- `--only floating,leak` uses some rules. `--limit N` prints more positions for each kind (4 by default).
- The first check in a project may ask the server for its block list; after that no server is needed.

## walk

```
$ buildex walk town --from gate --to-tag shop
gate -> bakery  reached  84 steps  2 jumps
  jump up to 14 66 3  onto stone
  jump up to 15 67 3  onto stone
gate -> smithy  not reached; 5120 places can be
  ends at 12 66 4: north oak_fence at 12 66 3
$ buildex walk town --from gate
gate  5164 places can be reached
edge of the capture  north at 3 65 -40,  east at 60 64 7
no way back  47 places in 6 groups
  31 places  box 20 58 4 .. 26 59 9:  22 58 4
  ...
  ... (--limit 6)
```

- A player on foot goes up 0.6 blocks without a jump and 1.25 with one, falls at most 3, needs 1.8 blocks of room, climbs ladders and vines, and opens every door, gate and trapdoor that is not iron. It does not leap over gaps, swim or crouch. Lava, fire and water over the head stop it.
- `reached  84 steps  2 jumps` is the way with the fewest jumps, with a line for each jump. A stair or a slab there makes it walkable.
- `ends at 12 66 4: north oak_fence at 12 66 3, up spruce_stairs at 12 69 4` names what is in the way on each side of a place, and over a ladder. `a drop` is one of more than 3 blocks.
- A place in the air means the ground below it. When nobody can stand there, the nearest height to stand at in the same column counts, up to 2 blocks away, and a line says which: `5.5 71.62 2.5  taken as 5 71 2, the nearest height to stand at`. `A player cannot stand at ...` means there is none that near; it names the nearest there is.
- `--to-tag TAG...` goes to every region with any of the tags, as the branch of the capture shows them. A region is reached when the player's feet can be inside its box or, when nobody can stand in it (a button, a sign), when the player can be directly beside it. `outside the capture` counts as not reached. Only this option asks the server.
- Without `--to` and `--to-tag`, `walk` goes everywhere. Here a fall of more than 3 and less than 23 blocks is a way down too, because that is how players get trapped, so it can reach more places than `--to` does. `no way back` are the places from which no way leads to the start: groups that hang together, the largest first, each with its box and the place in it that was reached first. The exit status is 1 when there are any.
- A way back that swims, leaps over a gap or leads around outside the capture is not seen. Reaching the edge of the capture is no error; it tells you where a player could leave the build, or where the capture is too small.
- `The capture ... does not say what players collide with`: it was taken by an older plugin or server. Capture again; if the message stays, the owner updates the plugin.

## players

```
$ buildex players
Alex   eye 101.5 5.6 96.3  yaw -12.5  pitch 20.0  looking at 101 4 101 stone up
Steve  eye 0.5 1.6 0.5     yaw 0.0    pitch 0.0
```

- `looking at X Y Z BLOCK FACE` appears when the player looks at a block within 128 blocks, through loaded chunks only: the block's position, its id and the face looked at.
- Spectators, invisible players and vanished players are left out.
- `picture --eye ... --yaw ... --pitch ...` takes these numbers as printed.

## region

```
$ buildex region put gate --box 120 64 -30 128 70 -22 --tag entrance --ttl 600
gate  box 120 64 -30 .. 128 70 -22  cyan  tags entrance,from_agent  expires 14:31
$ buildex region list --tag plan
house       box 120 64 -30 .. 128 71 -24  red  tags plan,from_script,script_house
house.hall  box 120 64 -30 .. 128 67 -24  red  tags plan,from_script,script_house
$ buildex region show --tag plan
shown to Alex, Steve
```

- Regions are stored by the plugin and kept across restarts, unless `--ttl` gives them an end. Names are 1 to 64 of `a-z`, `0-9`, `_`, `-`, `.`, `:`, starting with a letter or digit. `last_change` and names starting with `last_change.` are reserved.
- What a script saves as `gate` on the worktree `other` is stored as `gate+other`. On `other`, `gate` means that one; elsewhere it means the `gate` of `main`. This goes for `--region` with `--worktree other` (or `worktree yield other ...`) and for `regions` in scripts. Written in full, `gate+other` works everywhere. `region tag`, `show`, `hide` and `remove` belong to no branch and take only full names. What you `put` belongs to every branch.
- Removing a worktree removes the regions scripts saved on it. Merging moves none: run the script on `main` afterwards, where `--preview` is enough.
- `region list --json` prints an array of `{name, box, tags, color, description}`, with `expires` where there is an end and `script` and `branch` where a script saved it. It is `[]` when there are none, and `--tag` works with it.
- At most 1,024 regions are stored under plain names, and 1,024 more for each worktree.
- `region put` with an existing name replaces its box, keeps the tags, color and description you do not give, and makes the region yours (`from_agent`). Without `--ttl` it becomes permanent. It takes only `--box`.
- Tags are 1 to 32 of `a-z`, `0-9`, `_`, `-`, `:`, starting with a letter or digit, at most 16 per region. A tag covers all branches. Tags starting with `from_` or `script_` are set by Buildex: they work in `--tag` and cannot be added or removed. Several tags mean regions with any of them.
- Without `--color`, the first tag you gave picks the color, the same one every time for a tag.
- Every region is visible to every player until hidden. `show` and `hide` act on the players online in the world at that moment, and each player can change it in game. For each region the last rule that matches it wins, so a hidden tag also hides regions that get the tag later.
- `tag`, `show`, `hide` and `remove` take several names, and quoted glob patterns such as `'house.*'`, which pick the regions there are at that moment.
- `remove` with an unknown name, or a pattern that matches nothing, removes nothing. `--all` includes the player's regions. `last_change` cannot be removed, only hidden; `--all` and patterns pass over it.
- `last_change` is the box of the newest checkpoint: `buildex capture after --region last_change` captures the bounds of what changed, without a margin.

## annotate

```
$ buildex annotate put path --line 101 0 99 101 0 90 --color yellow
path  line 101 0 99 .. 101 0 90  yellow  expires 03:38
$ buildex annotate put door-label --at 101 2 99 --text "door here" --color yellow
door-label  at 101.5 2.5 99.5  yellow  "door here"  expires 03:38
```

- Annotations expire after `--ttl` (default 30 minutes) and all are gone when the server restarts. A world holds at most 128.
- An annotation is a line (drawn with dust particles) or a text label. A box is a region: use `region put`.
- `--line` points are used exactly as written, so a line can run along a block edge: `--line 0 65 0 5 65 0` runs along the top north edge of the blocks at y 64, z 0, x 0 to 4.
- In `--at`, a whole number is the centre of that block (`--at 3 64 -12` is the point 3.5 64.5 -11.5) and a number with a decimal point is exact.
- Putting an existing ID replaces that annotation.
- `annotate remove` takes several IDs and quoted glob patterns (`'path-*'`), or `--all`. If one is unknown, nothing is removed.

## tell

- The line is sent as `[Buildex] TEXT` to one player (name in any case) or to every player in the world.
- With `--tp`, the feet block (1.62 below the eyes) and the block above it must be passable. Otherwise the line is sent without the button and the output says so, with the nearest height in the same column where the player can stand: send it again with that height.
- `--tp NAME` uses a view kept with `buildex view put`, with its direction.
- The player keeps their own facing unless `--yaw`/`--pitch` are given. The button works for 30 minutes.

## In game

For the player, not for the CLI:

- `/worktree view NAME` shows a worktree in place of the world, to that player only, without changing the world. `/worktree leave` ends it and returns them to where they started. It needs the permission `buildex.worktree.view` (operators by default) and the PacketEvents plugin.
- `/region put NAME [#tag ...] [color]` stores the player's WorldEdit selection as a region. `/region show` and `/region hide` take a name, `#tag` or `all` and act for that player only. `/region list [#tag] [page]`, `/region here` (the regions they stand in), `/region tag NAME [+tag] [-tag]` and `/region remove NAME` do the rest. On Paper, a name with a colon goes in double quotes after `put`, `tag` and `remove`; Tab adds them. It needs `buildex.region` (operators by default). When another plugin owns `/region`, it is `/buildex:region`.

## The simc server

An experimental server that takes every command in this skill. `buildex connect` shows it by a plugin version ending in `-simc`. What differs from the Paper plugin:

- The world `world` is flat grass with its surface block at y -61, so a build stands on y -60. The ground goes on in x and z up to the world border.
- There can be more worlds. `buildex world list` shows them, `buildex world create NAME [--void]` makes one, and `buildex connect --world NAME` picks the one that every other command in this directory is about. `world list` and `world create` work before any `connect`; for a server that is not the saved or the default one, they take `--url` and `--token` as `connect` does. `--void` is air but for a 5 × 5 stone platform at y 0 around 0 0. Each world has its own worktrees, history, regions, annotations and time. `players`, `tell` and captures only reach players in the connected world; a player goes there with `/world NAME`.
- Nothing moves or grows by itself: water does not flow, sand does not fall. There are no mobs or other entities, so captures and pictures show only blocks and players.
- It can have custom blocks, such as `rpg:lamp[lit=true]`, that a `blocks.json` of the owner lists. Scripts use them by name like any block. In the world and in pictures each is drawn as the vanilla block it looks like, it reacts to nothing, and it has no block data. A name that the file doesn't list is refused, so ask the owner to add it and restart the server.
- The player can also edit with the client mod Axiom, on the worktree they see.
- Players can mark a selection with `//feedback MESSAGE`. Read open notes with `buildex feedback list`. Each line gives the ID, branch, world coordinates, player and message. Check the worktree before acting. A closed worktree's notes remain visible even if its name is reused. After addressing a note, close it with `buildex feedback resolve ID`. Feedback stays in the editor save.
- `buildex worktree diff scratch-wall` compares a scratch to its live source or an ordinary worktree to main, including hand edits. The output includes the changed box, total and counts by before/after state. Use `--blocks [--page N] [--limit N]` for coordinates, or Python `worktree_diff("scratch-wall")` for block data. Players can use `//diff` to highlight changes nearby and `//sel changed` to select the full changed box.
- The player edits with built-in commands like WorldEdit's (`//set`, `//replace`, `//stack`, `//move`, `//copy`, `//cut`, `//paste`, `//rotate`, `//flip`). As on Paper, these edits are not in `buildex log`.
- The player can change a worktree while viewing it, by hand and with those commands. Such a block is part of the worktree and is merged with it, but it is in no checkpoint. `undo` and `redo --worktree NAME` therefore list `overridden` cells there, or `skipped` ones with `--keep`, as on `main`. Capture the worktree again before you build on what you remember of it.
- On simc, Axiom undo, the player's `//undo` and Buildex checkpoints are independent. A recognized Axiom undo or redo from another worktree asks the player to confirm it on the original branch.
- `//scratch` opens a shared temporary worktree for the current branch. Find its actual name and source with `buildex worktree list`. To inspect marks, use that name, for example `buildex capture marks --worktree scratch-wall --box 0 60 0 31 80 31`. Keep changes to the build on the requested source branch unless the player asks to edit the scratch. Inside it, `//scratch` discards the scratch for everyone. `//scratch apply` applies its changes as one command on the source if there are no conflicts.
- Players can use Axiom No Updates and Force Place to leave unusual blocks, such as a fence that joins on one side only or a torch on a slab. Preserve those choices.
- `/gm` switches the player between creative and spectator mode. A spectator is left out of `players`, captures and pictures.
- `/region put` takes the box the player selected with a wooden axe or `//pos1` and `//pos2`. No in-game command needs a permission, and `/worktree list` and `/region tp NAME` exist too.
