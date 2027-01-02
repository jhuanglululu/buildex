# Buildex server

A Minecraft 26.4.1 server made only for Buildex, on [simc](../../simc). It speaks the same protocol as
the Paper plugin, so the `buildex` CLI works with it unchanged. It is an experiment beside the
plugin: flat or empty worlds up to vanilla's world border, creative and spectator mode, nothing that moves
or grows by itself.

It uses the simc checkout at `../../simc`. This version was tested with commit `eed77a6b`.

## Run

```sh
cargo run --release
buildex connect --url ws://127.0.0.1:25570/buildex --world world
```

| Argument | |
|---|---|
| `--port PORT` | Port for players, 25565 by default. |
| `--public` | Let other computers join. Without it only this one can. Needs `--allow`. |
| `--allow PLAYER` | Let only this player join, by name or UUID. Give it once for each. Whoever joins can change everything. |
| `--offline` | Don't check players with Mojang. Only without `--public`. |
| `--protocol-port PORT` | Port for the CLI, 25570 by default, as the plugin's. |
| `--data FOLDER` | Where the worlds are, `run` by default. |
| `--blocks FILE` | The [custom blocks](#custom-blocks), `blocks.json` in the data folder by default. |

Ctrl-C saves and stops. While it runs it saves every 10 seconds if something changed, so a crash
loses at most that much.

## Worlds

One server has several worlds. `world` is always there, and players join it.

```sh
buildex world create sky --void
buildex world list
buildex connect --world sky
```

A client can leave the world out of its `hello`, and can then only list and create worlds.

A world is flat, or `void`: air, but for a stone platform of 5 × 5 blocks around 0 0 0. In the game,
`/world NAME` goes to one. It takes you back to where you were in it, and to the worktree you viewed
there, until the server stops.

Worktrees, the history, regions and which of them you see, annotations, `//undo`, scratches,
selections, light and the time belong to a world. The clipboard and `//preview`
come along, so you can copy in one world and paste in another. Players see only those in the same
world, in the tab list too. `buildex players`, `tell` and captures are about the world that `connect`
picked.

A region that a script saves on a worktree is one of that worktree: `gate` saved on `other` is
`gate+other` in lists, commands and what is drawn, beside the `gate` of `main`. It goes away with the
worktree. A merge doesn't move it: run the script on `main` after, `--preview` is enough.

`world` is saved in the data folder itself, and the others in `worlds/NAME` in it. To remove one, stop
the server and delete its folder.

## In the game

| Command | |
|---|---|
| `/world`, `/world NAME` | List the worlds, or go to one. |
| `/world create NAME [void]` | Make one. |
| `/worktree view NAME`, `leave`, `list` | See a worktree and change it, by hand and with every command below. `main` stays as it is. `leave` takes you back to where you were. |
| `/region put NAME [#tag ...] [color]` | Save the box between your corners. A name with a colon, such as `arena:gate`, needs no quotes. |
| `/region list [#tag] [page]`, `here` | Regions, with buttons to show, hide and go there. |
| `/region show`, `hide` with a name, `#tag` or `all` | For you only. |
| `/region tag NAME +tag -tag`, `remove`, `tp` | |
| Wooden axe, `//sel cuboid` or `expand` | Select a box. In `cuboid`, the default, a left click sets pos1 and a right click pos2. In `expand`, a left click starts a box and right clicks make it larger. `//sel` alone selects nothing. |
| Wooden axe with a block in the off hand | Fill the box with that block as you select it. In `cuboid`, the second of the two corners fills it and selects nothing again; a box selected before is not used. In `expand`, each right click that makes the box larger fills all of it, and it stays selected. |
| `//pos1`, `//pos2` `[x y z]` | The same as a left and a right click, where you stand by default. |
| `//size` | Show inclusive dimensions, volume and coordinates. Click Size, Pos1, Pos2 or Both to copy space-separated numbers. |
| `//expand N [REVERSE] [DIRECTION]`, `//contract N [REVERSE] [DIRECTION]` | Grow or shrink along the direction you give or face. Contract east moves the west side east. Use `//expand vert` for the full height. |
| `//outset [-h or -v] N`, `//inset [-h or -v] N`, `//shift N [DIRECTION]` | Grow or shrink on all sides, horizontally or vertically. Shift moves just the selection. |
| `//enc [BLOCK]`, `//encapsulate [BLOCK]` | Fit the box to matching blocks inside it. Defaults to `#existing` (non-air). |
| `//sel region NAME`, `//sel changed` | Select a named region or the box of the current worktree's live changes. |
| `//set BLOCK`, `//replace FROM TO`, `//stack [COUNT] [DIRECTION]` | Legacy IDs work too. `//set 0` clears the box and `//set 35:14` fills it with red wool. `//replace oak_stairs[half=top] ^spruce_stairs` keeps compatible properties. Properties given on the target take precedence. |
| `//move [-s] [COUNT] [DIRECTION]` | Move blocks and leave air. With `-s` the selection follows. |
| `//copy`, `//cut`, `//paste` | Copy relative to your feet. `//paste -a` skips clipboard air. `//paste -s` pastes including air, then selects the destination box. Use one flag at a time. |
| `//copy -m MASK`, `//paste -m MASK` | Match source blocks, e.g. `stone,4,oak_stairs[half=top]`. A filtered copy leaves holes that never overwrite blocks. A filtered paste keeps the clipboard intact. Include `0` to match air. |
| `//diff` | Toggle a personal overlay in a worktree or scratch. Green means added, red removed and yellow changed. Up to 512 changes within 32 blocks are shown. |
| `//feedback MESSAGE` | Save a note on the current selection for the agent, including your name and branch. |
| `//rotate 90`, `//flip [DIRECTION]` | Turn the clipboard clockwise, or mirror it, by default along where you look. Stairs, doors, signs and the like turn too. |
| `//preview` | Show the clipboard where `//paste` would put it, wherever you go, or stop that. |
| `//undo [COUNT]`, `//redo [COUNT]` | Undo or redo building commands and axe fills on this branch. Each player keeps up to 50 steps per world and branch until the server stops. |
| `//scratch` | Enter the temporary worktree for this branch. Inside it, discard it and return to the source. Every command here works in it. |
| `//scratch apply` | Apply the scratch to its source as one undoable command, then return there. |
| `/tp X Y Z`, `/tp @s X Y Z` | Go there, without a line in the chat. `/tp ^ ^ ^20` is 20 blocks ahead, and you keep your speed. |
| `/time`, `/time set TIME`, `/time add TIME` | The time of day, for everybody in this world: `day`, `noon`, `night`, `midnight`, or a number of ticks. It stands still, at noon in a new world. |
| `/gm` | Switch between creative and spectator mode, which flies through blocks. The other players, captures and `buildex players` don't see a spectator. |
| `/memory` | How much memory the server and its largest parts use. |

WorldEdit CUI displays your selection when installed. It follows the axe, `//pos1`, `//pos2`
and `//sel`, including expanding boxes. Without CUI the server draws the selection for you.
The server draws clipboard previews separately, showing up to 8,000 exposed blocks or the
bounding box of a larger clipboard.

A block without support stays when something beside it changes, whoever placed it, until somebody
breaks it. Use Axiom’s No Updates to suppress neighbor updates and Force Place to bypass placement restrictions.

Light is vanilla's: a room without a lamp is dark, and so is the night. Each worktree has its own.
Pictures are lit by `buildex picture --time` instead. Large edits are written and lit on all cores.

## Axiom

The server supports Axiom's block editing tools, builder mode, local blueprints, flying speed,
teleports and time. It edits the worktree you see.

Use Axiom's Jump To Block key binding to teleport and No Clip to fly through blocks.

Axiom shortcuts, `//undo` and `buildex undo` each have their own history. For example, after
`//set` on a floor and painting a wall in Axiom, `//undo` restores the floor and Axiom's undo
restores the wall. An Axiom edit leaves command redo available. Undoing overlapping edits on
the same branch can overwrite later changes. Individual block clicks stay out of these histories.

Axiom sends an ordinary block write for undo and redo. For each player and world, the server
remembers up to 50 recent Axiom tool operations across all worktrees, grouping consecutive
buffers by operation UUID. It compares incoming block states with the before and after patches
at the undo and redo positions. A match on another branch requires **Confirm** in chat.
The button works once, from the view that received it, until the next Axiom operation.
Only the original branch receives the edit. If the worktree was removed or the affected blocks
changed, the server refuses the write. Changes to `main` remain visible through inherited cells.

Matching is approximate. A manual edit can resemble an undo, and an unrecognized write goes to
the current branch. The server cannot move the client's history cursor or recover these records
after a restart.

Axiom sees a [custom block](#custom-blocks) as what it looks like, so it copies only the look. A custom
block stays when an edit writes its look over it, and the undo above brings it back.

Biomes, entities, blueprints and annotations on the server, and ticking blocks aren't there. Its game
modes are creative and spectator mode.

## Scratches

Each source branch has one shared temporary worktree. Run `//scratch` to enter it and check
the name in chat or `buildex worktree list`. On `main` the default name is `scratch`. From
`wall` it is `scratch-wall`. A numeric suffix avoids existing names. A scratch copies its
source worktree's own cells at creation and inherits other blocks from `main`.

An agent can inspect the marks with, for example,
`buildex capture marks --worktree scratch-wall --box 0 60 0 31 80 31`.
Use `/worktree leave` to leave the view without closing the scratch. It survives a restart.

Use `buildex worktree diff scratch-wall` to count changes by block state, or add
`--blocks` for coordinates. Ordinary worktrees compare against live `main`. A scratch
compares against its source, excluding unchanged copies. The overlay and `//sel changed`
use the same comparison. These include hand edits and Axiom edits outside checkpoints.

`buildex feedback list` shows open notes for the connected world. Run
`buildex feedback resolve 7` to close note 7. Notes survive restarts and stay marked
as detached if their worktree closes. Published maps contain no feedback.

Inside the scratch, `//undo` affects its own commands. Running `//scratch` again discards
the worktree for everyone. Discard cannot be undone. With `//scratch apply`, only changed
blocks go to the source, including edits from other players or scripts. A conflicting source
edit stops the whole operation and leaves the scratch open. After applying, the player who
applied it can undo the result with one `//undo` on the source. Close the scratch before
removing its source. Scratch worktrees cannot be merged, synced or yielded directly.

## Custom blocks

The server can have blocks of its own, each of which looks like a vanilla one. It reads them from
`blocks.json` when it starts:

```json
{
  "better_ores:jade_ore": {"looks_like": "minecraft:emerald_ore"},
  "rpg:lamp": {
    "properties": {"lit": ["false", "true"]},
    "looks_like": {
      "lit=false": "minecraft:redstone_lamp[lit=false]",
      "lit=true": "minecraft:redstone_lamp[lit=true]"
    }
  }
}
```

The first value of a property is its default. A key of `looks_like` names some or all of the
properties, as in `facing=north,lit=true`, and the first key that fits a state counts. Every state
needs a look; one vanilla state in place of the keys is that of them all. The server doesn't start
with a mistake in the file and says which block has it.

In scripts, `//set`, `//replace` and saves a custom block goes by its name. Players, light and
pictures have what it looks like. It doesn't react to the blocks beside it, and a click does nothing
to it. By hand you can only break it. `//rotate` and `//flip` turn it if one of its states looks like
the turned block. It has no data, such as the text of a sign.

A world with a block that the file no longer has doesn't load. Put the block back there first and
replace it in the world.

## Memory

`memory.csv` in the data folder has a line for each operation that took 1 MiB of memory or 50 ms:
its time, what it kept, the most it had at once, and what the whole server had afterwards. Once a
minute, if they changed, it also has the sizes of the parts: the blocks and the history of `main` and
each worktree (including scratches), and what players can undo. In other worlds than `world` a name starts with
the world's: `sky/main`. The file of the run before is `memory.old.csv`.

## Publish

`buildex publish OUTPUT [--worktree NAME]` writes a map for another simc server while this one runs:
`OUTPUT/world.simc` has the blocks in the format of `simc::save`, by name, so a server with another
block type loads it, and `OUTPUT/regions.json` the regions that the branch shows: a worktree's own go
by their plain names there, in place of others of the same name. It has the same chunks as an export.
[The skill](../skill/buildex/reference/game-server.md) has the code that loads both.

## Export

```sh
cargo run --release --bin export -- OUTPUT [--data FOLDER] [--world NAME] [--worktree NAME] [--blocks FILE]
```

writes region files to the new folder `OUTPUT`, which is to be a vanilla world's
`dimensions/minecraft/overworld`. Stop the server first. It has the chunks that something was built in
and, in a world made by this server, the 512 × 512 blocks around the origin. Vanilla generates the rest.
Custom blocks become what they look like.

## Upgrade

A simc with a newer save format doesn't load the worlds from before, and the server says so when it
starts. Stop the server and copy them to a new data folder in the new format:

```sh
cargo run --release --bin upgrade -- OUTPUT [--data FOLDER]
```

`OUTPUT` has everything that is in the data folder, which stays as it is. Start the server with
`--data OUTPUT`, or swap the two folders. Publish maps again for servers that load them.

## What it leaves out

Import of worlds, entities other than players, terrain generation, flowing water, falling sand,
redstone that takes time, and editing signs by hand.

The file `src/axiom/block_entities_v1.dict` is from AxiomPaper, under the MIT license in
`src/axiom/LICENSE-AxiomPaper`.
