# buildex (Python)

The `buildex` Python package and the `buildex` command. Scripts import `buildex` and run with
`buildex run`; the command talks to the Buildex Paper plugin over a WebSocket.

## Install

```sh
uv sync                     # in this folder, for development
uv tool install ./python    # from the repository root, to put `buildex` on PATH
```

## Test

```sh
uv run pytest
```

The tests start an in-process fake plugin; no Minecraft server is needed.

## Run

```sh
buildex connect --world world                          # ws://127.0.0.1:25570/buildex
buildex connect --url ws://127.0.0.1:25571/buildex     # another port; keeps the saved world
buildex run tower.py --origin 120 64 -30 -- --height 12
buildex log                                            # checkpoints, newest first
buildex diff --checkpoint cp-12                        # one checkpoint's changes
buildex undo --count 2                                 # each takes --worktree NAME
buildex capture before --box 118 64 -32 130 95 -20
buildex assets extract                                 # once per Minecraft version
buildex picture before --views iso-ne,top
buildex schematic save gate.schem --box 120 64 -30 126 70 -30
buildex schematic place gate.schem --origin 200 64 -30
```

`picture` runs `buildex-render` from `BUILDEX_RENDER`, `PATH`, or this checkout's
`renderer/.build/`. `assets extract` copies the renderer's vanilla files out of the client jar
into `~/Library/Application Support/buildex/assets/<version>/`.

`connect` checks the connection and writes `.buildex/config.toml` in the current directory;
`run` reads it. Script coordinates are relative to `--origin`. Everything after `--` is the
script's `sys.argv[1:]`. The script's placements are committed as one checkpoint when it
finishes without an exception; when it raises, nothing is committed.
