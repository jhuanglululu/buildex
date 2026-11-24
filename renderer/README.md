# buildex-render

A headless Metal renderer for Buildex captures. macOS 26 and Xcode 26 (Swift 6.2 or later) only.

- `BuildexRender`: the library. It reads capture manifests and the section store, meshes the sections and draws pictures. It does no networking.
- `buildex-render`: a thin command line over it, called by the Python CLI.

## Build and test

```
swift build                 # or: swift build -c release
swift test
```

## Command line

```
buildex-render --assets DIR --sections DIR --out DIR [--width N] [--height N]
               (--views NAME[,NAME...] | --eye X Y Z --look-at X Y Z [--fov DEGREES])
               MANIFEST...
```

- `--assets`: the extracted vanilla assets (see below).
- `--sections`: the section store, one file per hash at `<first 2 hex digits>/<hash>`.
- `--out`: where pictures are written; made if missing.
- `--width`, `--height`: picture size in pixels, 1024 × 768 by default.
- `--views`: any of `top north south east west iso-ne iso-nw iso-se iso-sw`. Each view is fitted to the manifest's box: the box's bounding sphere fits a 70° vertical field of view with a 10 percent margin. Side views are level and named for the side the camera stands on; iso views look 35° down from the named corner; `top` looks straight down with north at the top.
- `--eye`, `--look-at`: absolute world coordinates of a perspective camera, `--fov` degrees across the height (70 by default).

For each manifest and view it writes `<out>/<capture name>-<view>.png` (`<capture name>-pose.png` for an eye and look-at picture) and prints each path on its own line. The capture name is the manifest's `name`, or its file name without `.json`. Errors go to stderr; the exit status is 1 for a failed picture and 2 for a bad command line.

Pictures are lit at noon under clear sky. The manifest's box crops what is drawn; blocks outside it but inside the captured sections are still read for face culling, corner shading and fluid heights. Captures carry no light: for now every cell has full sky light and no block light, and emissive blocks glow from their own light emission.

`BUILDEX_RENDER_TIMING=1` prints how long each phase took and how many sections were decoded and meshed to stderr.

## Vanilla assets

The renderer reads Minecraft 26.3 models, block states, textures, colour maps, biome definitions and the other client data it draws from a folder extracted from the 26.3 client jar, in the jar's own layout, with a `manifest.json` that names the version:

```
DIR/manifest.json                     {"version": "26.3", ...}
DIR/assets/minecraft/blockstates/     models/  items/  atlases/  equipment/  font/  lang/
DIR/assets/minecraft/textures/        block/  colormap/  entity/  environment/  item/  misc/
                                      painting/  trims/  palettes/  map/  font/  gui/sprites/map/
DIR/data/minecraft/                   worldgen/biome/  banner_pattern/  decorated_pot_pattern/
                                      painting_variant/  trim_pattern/  trim_material/
                                      map_decoration_type/  tags/block/
```

Mojang's assets are not part of this repository. A capture of another Minecraft version than the assets is refused.

## Development scenes

`buildex-render dev-scene NAME... --sections DIR --out DIR` writes the manifest and section files of a scene built in code (`blocks`, `shapes`, `details`), so pictures can be taken without a server. Their render properties approximate the server's. It is a developer command, not part of the interface.
