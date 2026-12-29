# buildex (Python)

The `buildex` Python package and the `buildex` command. Scripts import `buildex` and run with
`buildex run`; the command talks to the Buildex Paper plugin over a WebSocket.

## Install

```sh
uv sync                                # in this folder, for development
uv tool install --editable ./python    # from the repository root, to put `buildex` on PATH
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
buildex world create sky --void                        # or list; only on the simc server, before connect too
buildex run tower.py --origin 120 64 -30 -- --height 12
buildex log                                            # checkpoints, newest first
buildex diff --checkpoint cp-12                        # one checkpoint's changes
buildex undo --count 2                                 # each takes --worktree NAME
buildex run tower.py --origin 120 64 -30 --preview     # save the script's regions, commit nothing
buildex capture before --box 118 64 -32 130 95 -20
buildex assets extract                                 # once per Minecraft version
buildex picture before --views iso-ne,top
buildex picture before --views top --cut up=70         # without what is above y 70
buildex view put gate --eye 124 66 -20 --look-at 124 66 -30     # a camera with a name
buildex picture before --views gate
buildex slice before --y 65                            # one layer as text
buildex check before                                   # floating blocks, leaks, half doors ...
buildex walk before --from gate --to 124 70 -40        # can a player get there
buildex schematic save gate.schem --box 120 64 -30 126 70 -30
buildex schematic place gate.schem --origin 200 64 -30
buildex publish maps/arena                             # a map for a game server on simc; simc server only
buildex players                                        # eye positions and the block looked at
buildex region put courtyard --box 100 64 -50 140 64 -10
buildex capture yard --region courtyard                # --region NAME wherever --box goes
buildex region put door --box 124 65 -30 124 66 -30 --tag entrance --color yellow
buildex region list --json                             # for programs; also with --tag
buildex region hide --tag entrance                     # or show, remove; for the players online
buildex annotate put path --line 124 65 -30 124 65 -40 --color yellow
buildex annotate put door-label --at 124 67 -30 --text "door here"   # whole numbers: block centres
buildex annotate remove path 'door-*'                  # or --all; patterns work wherever things are removed
buildex tell "door marked" --tp 124.5 66.6 -32.5
buildex tell "the gate" --tp gate                      # a view
```

Scripts read named regions with `regions.get(name)` and `regions.list(tag=None)`, in the
script's frame; `run` fetches the list once when it starts. They keep boxes as regions, which
players see in the world, with `save_region(box, name=...)` and `save_layout(plan)`. After a
successful run these replace the regions the same script saved on the branch before. `--preview`
saves them without committing blocks; `--no-regions` commits, saves none and removes the earlier
ones. A `gate` saved on the worktree `other` is stored as `gate+other`; scripts on `other` and
`--region gate --worktree other` find it as `gate`. Merging leaves regions where they are.

`picture` runs `buildex-render` from `BUILDEX_RENDER`, `PATH`, or this checkout's
`renderer/.build/`; the checkout is found only from an editable install, as above. Before
rendering it downloads the player skins the captures need from `textures.minecraft.net` into
`.buildex/skins/` (`--no-skins` skips this). `--eye X Y Z --yaw DEG --pitch DEG` takes the angles
`buildex players` prints, in place of `--look-at`. `--out DIR` writes the pictures to `DIR`
instead of `.buildex/pictures/`. `--time TIME` lights the picture for a time of day (`noon` by
default, never the server's time), and `--show LIST` chooses what is drawn (blocks, sky, labels,
entity types, particle types and sets of them; `buildex picture --list` prints them all).
`assets extract` copies the renderer's vanilla files out of the client jar
into `~/Library/Application Support/buildex/assets/<version>/`, then has `buildex-render
face-colors` write `face-colors.json` there (also when the assets were already extracted and the
file is missing or of another format or version). Without a renderer that has the command, the
extraction still succeeds and prints one line saying so. `run` adds the file's colours to the
catalog of the server's Minecraft version, for `catalog.query(color=...)`.

`connect` checks the connection and writes `.buildex/config.toml` in the current directory;
`run` reads it. Script coordinates are relative to `--origin`. Everything after `--` is the
script's `sys.argv[1:]`. The script's placements are committed as one checkpoint when it
finishes without an exception; when it raises, nothing is committed.
