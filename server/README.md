# Buildex server

A Minecraft 26.3 server made only for Buildex, on [simc](../../simc). It speaks the same protocol as
the Paper plugin, so the `buildex` CLI works with it unchanged. It is an experiment beside the
plugin: one flat world of 512 × 512 blocks, creative mode, nothing that moves or grows by itself.

It needs the simc repository next to this one, at `../../simc`.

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
| `--data FOLDER` | Where the world is, `run` by default. |

Ctrl-C saves and stops. While it runs it saves every 10 seconds if something changed, so a crash
loses at most that much.

## In the game

| Command | |
|---|---|
| `/worktree view NAME`, `leave`, `list` | See a worktree, read-only. `leave` takes you back to where you were. |
| `/region put NAME [#tag ...] [color]` | Save the box between your corners. |
| `/region list [#tag] [page]`, `here` | Regions, with buttons to show, hide and go there. |
| `/region show`, `hide` with a name, `#tag` or `all` | For you only. |
| `/region tag NAME +tag -tag`, `remove`, `tp` | |
| `//pos1`, `//pos2` `[x y z]` | Set the corners, where you stand by default. |
| `//set BLOCK`, `//replace FROM TO`, `//stack [COUNT] [DIRECTION]` | |
| `//copy`, `//paste` | Around where you stand. |
| `//apply`, `//cancel` | Make or forget the edit that is shown. |
| `//preview` | Turn showing edits first off or on. |
| `//undo`, `//redo` | Your own edits. They are not in Buildex's log. |

An edit is first shown to you alone. A paste of up to 50,000 blocks moves with you until you apply it.

## Export

```sh
cargo run --release --bin export -- OUTPUT [--data FOLDER] [--worktree NAME]
```

writes region files to the new folder `OUTPUT`, which is to be a vanilla world's
`dimensions/minecraft/overworld`. Stop the server first.

## What it leaves out

Import of worlds, entities other than players, terrain generation, flowing water, falling sand,
redstone that takes time, and editing signs by hand.
