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
selections, light and the time belong to a world. The clipboard, `//preview`, `//freeze` and `//force`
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
| `//set BLOCK`, `//replace FROM TO`, `//stack [COUNT] [DIRECTION]` | |
| `//move [COUNT] [DIRECTION]` | Move the blocks in the box, by default one block along where you look, and leave air. The selection stays where it is. |
| `//copy`, `//cut`, `//paste [-a]` | Around where you stand. `-a` pastes no air. |
| `//rotate 90`, `//flip [DIRECTION]` | Turn the clipboard clockwise, or mirror it, by default along where you look. Stairs, doors, signs and the like turn too. |
| `//preview` | Show the clipboard where `//paste` would put it, wherever you go, or stop that. |
| `//undo [COUNT]`, `//redo [COUNT]` | Your own edits on the branch you see, also after you left and came back. They are not in Buildex's log. |
| `//scratch` | Start marking things: the second time, every block that any player changed on this branch in between is put back. Every command here works in it. |
| `//scratch apply` | Close the scratch and keep its blocks on this branch. `//undo` still takes back the commands in it one by one. |
| `//freeze` | What you place or break by hand leaves the blocks beside it as they are, or stop that. The block itself still takes its shape: a fence joins what is there, but nothing joins it. Of a door or a bed, only the half you break goes. |
| `//force` | Place blocks by hand where they have no support, such as a torch on a slab, or stop that. There must still be room for them. |
| `/tp X Y Z`, `/tp @s X Y Z` | Go there, without a line in the chat. `/tp ^ ^ ^20` is 20 blocks ahead, and you keep your speed. |
| `/jump` | Go to the side you see of the block you look at, up to 256 blocks away: onto a floor, in front of a wall, under a ceiling. |
| `/time`, `/time set TIME`, `/time add TIME` | The time of day, for everybody in this world: `day`, `noon`, `night`, `midnight`, or a number of ticks. It stands still, at noon in a new world. |
| `/gm` | Switch between creative and spectator mode, which flies through blocks. The other players, captures and `buildex players` don't see a spectator. |
| `/memory` | How much memory the server and its largest parts use. |

Edits are made at once. The selection and the preview are display entities that only you see. A
preview draws up to 8,000 blocks, those that can be seen from outside; a larger clipboard shows its
box.

A block without support stays when something beside it changes, whoever placed it, until somebody
breaks it. One that loses its support breaks as in vanilla, but not with `//freeze`.

Light is vanilla's: a room without a lamp is dark, and so is the night. Each worktree has its own.
Pictures are lit by `buildex picture --time` instead. Large edits are written and lit on all cores.

## Axiom

The server supports Axiom's block editing tools, builder mode, local blueprints, flying speed,
teleports and time. It edits the worktree you see.

`//undo` and `//redo` share one history for Axiom tool edits and building commands. Each player has
up to 50 steps per world and branch until the server stops. Consecutive batches of one Axiom
operation count as one step. Individual clicks and Buildex checkpoints stay out of this history.

Axiom's own undo sends the previous blocks as another edit. The server compares those blocks
with your most recent Axiom operation on each branch in this world. A match on your current branch
can undo that operation even if you ran a command since. For example, after painting a wall and
using `//set` on the floor, `//undo` restores the floor first, while Axiom's undo restores the wall.
Use `//undo` in reverse order if the edits overlap. Restoring the wall can overwrite later changes
to the same blocks. Axiom's redo is recognized in the same way on your current branch.

If the server recognizes an undo from another branch or a repeated undo after `//undo` and it
would change blocks, it holds the edit for confirmation in chat (`/axiom apply`). An unrecognized
edit is an ordinary write. The comparison uses block states and does not check other worlds.

Axiom sees a [custom block](#custom-blocks) as what it looks like, so it copies only the look. A custom
block stays when an edit writes its look over it, and the undo above brings it back.

Biomes, entities, blueprints and annotations on the server, and ticking blocks aren't there. Its game
modes are creative and spectator mode.

## Scratches

What `//scratch` puts back can be brought back with `//undo`, by who cleared it. Blocks that an agent
wrote over since stay. An open scratch survives a restart, and a worktree with scratch blocks can't
be merged.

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
each worktree, scratches, and what players can undo. In other worlds than `world` a name starts with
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
