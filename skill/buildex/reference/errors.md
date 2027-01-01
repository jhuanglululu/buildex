# Setup and errors

Most Buildex errors name the bad value and the valid choices (`oak_stairs has no facing=up; valid: east, north, south, west`). Act on the message. This file covers the errors where the message does not say who fixes it or what to do next.

## Setup errors

| Message | What to do |
| --- | --- |
| `No world is configured in .buildex/config.toml` | Ask the owner for the world name and URL, then run `buildex connect --world NAME`. On the simc server, `buildex world list` shows the names. Add `--url ws://HOST:PORT/buildex` for a port other than 25570, and `--token` only for a remote server (together with `--url`). Also check you are in the directory where `connect` was run. |
| Cannot connect | The Minecraft server or the plugin is not running. Ask the owner to start it. Do not start a server yourself. |
| `world_not_found` | The message lists the server's worlds; run `buildex connect --world` with one of them. |
| `No complete Minecraft VERSION assets` | The owner runs `buildex assets extract`. It looks for the client jar of the server's version in the Minecraft launcher's and the Modrinth app's folders; otherwise pass `--jar PATH`. Needed once per Minecraft version. |
| `Cannot find buildex-render` | The owner builds the renderer with `swift build -c release` in the checkout's `renderer/` folder (macOS only). `buildex` finds that build when it runs from the checkout (`uv run --project <checkout>/python`) or from an editable install (`uv tool install --editable ./python`). After a non-editable install, set `BUILDEX_RENDER=<checkout>/renderer/.build/release/buildex-render` or put `buildex-render` on PATH. |
| `Color search is not available`, or `face colors not computed` from `assets extract` | `catalog.query(color=...)` needs `face-colors.json`, which `buildex assets extract` computes with the renderer. The owner builds the renderer and runs `buildex assets extract` again. Search by name, tags and properties works without it. |

## Errors during work

| Message | What to do |
| --- | --- |
| `error world_changed` | A block the script read changed before the commit (a player or another agent edited it). Nothing was written. Run the script again. |
| `error outside_world` | A position is above, below or beyond the world. Nothing was written. Choose another `--origin` or a smaller build. |
| `the script raised; nothing was committed` | Fix the script and run it again. There is nothing to undo. |
| `RegionError: The region 'tower' belongs to ...` | A player, the CLI or another script made the region of that name. Nothing was committed. Save under another name. |
| `the commit succeeded, so the blocks are placed, but the regions were not saved` | The error after it says why. Do not undo. Fix the cause and run the script with `--preview`, which saves only the regions. |
| `conflict with main: N cells` ... `nothing applied` | See [worktrees.md](worktrees.md). |
| `error scratch_open` | Only on the simc server. A player marked things in the worktree with `//scratch`. Nothing was merged. Ask the player to view the worktree and run `//scratch` once more, or `//scratch apply` to keep the marks as part of the worktree, then merge. |
| `checkpoint_not_found` | The checkpoint is undone, older than the newest 200 of its branch, or on another branch. Check `buildex log --worktree NAME`. |
| `No world is connected. Run this script with buildex run` | The script was started with `python` directly. Scripts work only under `buildex run`. |
| `ValueError: Block y outside world height` | The position shown is in script coordinates. Clamp with `world_height()`. |
| `TypeError` about coordinates | Coordinates must be integers. Convert floats with `int()` or `round()`. |
| `KeyError: ... was copied, so it has N solved nodes` | A layout part inside a row's `item`, or added in two places, has several solved nodes. Look it up under a node that holds one copy: `plan[bays].children[2][window]` or `plan["bay2/window"]`. |
| `LayoutError` | The message lists the problems with sizes or moves that would fit. `.problems` is the list. Change the description and solve again; nothing is rounded for you. |
| `LayoutError: ... places satisfy its rules, and each overlaps X` | A door, staircase or other floating part is blocked by `X`. Move or shorten `X`. When the part should go through `X`, name `X` in an `inside` rule of one of its ends. Do not use `overlap=True`. |
| `LayoutError: ... satisfies these rules together` | The listed rules contradict each other. Often a `level` rule names a room whose floor slab was forgotten: use `room.inner`. Or the part is too long for the rooms: a staircase needs its full length in one line. |
| `LayoutError: ... stopped after N steps` | There may be a plan. Decide more with `level`, `centered`, offsets or sizes. |
| `LayoutError: ... more than one plan` | Only with `solve(unique=True)`. Add a rule, or choose from the error's `.plans`. |

## Exception classes

All derive from `BuildexError`, importable from `buildex`.

| Error | Raised for |
| --- | --- |
| `BlockError` (also `ValueError`) | An unknown block id, property, value, banner pattern, dye color or head kind; invalid block data. |
| `RegionError` | A placement outside a `region`; an unknown name in `regions.get`; a name, tag or color `save_region` or `save_layout` cannot use. |
| `MaskError` | A placement rejected by a `mask(..., violation="error")`. |
| `LimitError` | A limit below was passed. |
| `FileError` (also `ValueError`) | A schematic path without `.schem`, an unreadable or invalid file, an existing file without `overwrite=True`, a missing parent folder. |
| `LayoutError` (also `ValueError`) | Problems found by `solve()`, or a bad layout argument. |
| `PluginError` | The plugin answered with an error. `.code` is its snake_case code, `.message` its sentence. |

## Limits

- A run: 2,000,000 unique placed positions and 2,000,000 unique read positions. `update()` raises when one placement causes more than 4096 rewrites.
- Coordinates: the world height from the server (`world_height()`); `|x|` and `|z|` at most 29,999,984.
- A capture box: 400 × 384 × 400. A schematic: 65535 per side and 2,000,000 blocks.
- `tell`: 45 characters. An annotation label: 256 characters. A world: 128 annotations. Regions: 1,024 under plain names and 1,024 for each worktree.
- History: the newest 200 checkpoints per branch.
