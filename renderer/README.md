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
               [--skins DIR] [--time TIME] [--show LIST]
               (--views NAME[,NAME...] | --eye X Y Z --look-at X Y Z [--fov DEGREES])
               MANIFEST...
buildex-render --list
buildex-render skins --sections DIR MANIFEST...
buildex-render face-colors --assets DIR --out FILE
```

- `--assets`: the extracted vanilla assets (see below).
- `--sections`: the section store, one file per hash at `<first 2 hex digits>/<hash>`.
- `--out`: where pictures are written; made if missing.
- `--width`, `--height`: picture size in pixels, 1024 × 768 by default.
- `--skins`: a folder of downloaded skins (see Skins below). Without it every player, mannequin and player head has the default skin.
- `--time`: the time of day the picture is lit for: `sunrise`, `day`, `noon`, `sunset`, `night` or `midnight` (the ticks `/time set` gives them), or ticks 0 to 23999; `noon` by default. It moves the sun and moon, colours the sky, shows the stars and sets how much sky light the blocks receive. The moon is always full.
- `--show`: what the picture draws, `default` by default. See Selection below.
- `--list`: prints every id `--show` takes, one per line, then every set with the ids it holds, and exits. It needs no other option.
- `--views`: any of `top north south east west iso-ne iso-nw iso-se iso-sw`. Each view is fitted to the manifest's box: the camera, with a 70° vertical field of view, stands as close as it can with all eight corners of the box inside the picture, leaving 8 percent of the half-width and half-height free, and the box centred between its extremes. Air in the box counts, so a box with empty space above the build frames that space too. Side views are level and named for the side the camera stands on; iso views look 35° down from the named corner; `top` looks straight down with north at the top.
- `--eye`, `--look-at`: absolute world coordinates of a perspective camera, `--fov` degrees across the height (70 by default).

For each manifest and view it writes `<out>/<capture name>-<view>.png` (`<capture name>-pose.png` for an eye and look-at picture) and prints each path on its own line. The capture name is the manifest's `name`, or its file name without `.json`. Errors go to stderr; the exit status is 1 for a failed picture and 2 for a bad command line.

Pictures are lit for `--time` under clear sky; below the horizon the background is the horizon's colour. The manifest's box crops what is drawn; blocks outside it but inside the captured sections are still read for face culling, corner shading, fluid heights and light.

Captures carry no light, so it is worked out from the blocks, close to the game's but not the same:

- Each state takes light by its `light_dampening` and gives it by its `light_emission` from the manifest. A state the manifest does not list, and a cell no section covers, take and give none.
- Sky light is 15 above the captured sections. It goes straight down undimmed through cells that dampen nothing; every other step, in any direction, loses the dampening of the cell entered, at least 1. Block light starts at each emitting block and spreads the same way.
- No light comes in or goes out through the sides and bottom of the captured sections: the world beyond is taken to continue as their edge is. A house on open ground is lit from above as it stands and never from below.
- A face that looks out of the capture (past the box, or into a missing section) shows a cut through the world and is lit as open sky, so cut ground is not dark.

A player whose entity record has a `name` gets a name label above its head, as the game's name tag: white text on a dark translucent plate, turned to face the camera and hidden by blocks in front of it. Up close it is the game's size; further away it is drawn larger, with an em of text never under 14 pixels or a 48th of the picture's height, so names stay readable in the named views. A mannequin is labelled only when its record has a `name`; records without one (older captures) get no label.

`BUILDEX_RENDER_TIMING=1` prints how long each phase took and how many sections were decoded and meshed to stderr.

## Selection

`--show` takes ids and sets separated by commas. They are applied left to right, starting from nothing: a name adds its id, or every id of its set; a name with a leading `-` removes them. Spaces around a name are ignored.

```
--show default                    everything (the default)
--show default,-labels            everything but name labels
--show blocks,sky                 no entities
--show default,-entities,players  blocks, sky, labels, players and mannequins
--show default,-sky               a flat background in place of the sky
```

The ids:

- `blocks`: the blocks of the capture, with their block entities and beacon beams.
- `sky`: the sky, sun, moon and stars. Without it the background is one flat colour: the sky's colour at the horizon for `--time`.
- `labels`: the name labels above players and mannequins. A label is drawn only when its player or mannequin is drawn too.
- one id per entity type the renderer draws, the game's entity id without `minecraft:`: `player`, `mannequin`, `armor_stand`, `item_frame`, `glow_item_frame`, `painting`, `block_display`, `item_display`, `text_display`, `end_crystal`, `cushion`, every boat, chest boat, raft and chest raft (`oak_boat`, `bamboo_chest_raft` and so on), every minecart (`minecart`, `chest_minecart`, `hopper_minecart` and so on), and every mob type that has a model (see Mobs below). An entity whose type is not an id is not drawn.

The sets: `default` holds every id, `entities` every entity type, `players` `player` and `mannequin`, `mobs` every mob type with a model, `hostile` those of them the game counts as monsters (its `monster` mob category) and `passive` the other mobs. A set can be empty while no mob of its kind has a model. `--list` prints them all.

A name that is neither an id nor a set is an error (exit status 2) that names the ids and sets close to it, unless a later entry removes it: `default,-zombie` is accepted.

The selection changes what is drawn, not what is worked out. Without `blocks`, entities keep the light the blocks give them, and the picture is framed by the manifest's box as before. Each entity is drawn at its captured position, so a player riding a boat that is not drawn stays where it sat, in its riding pose.

The library takes the selection per picture (`CapturePictures.picture(_:camera:width:height:time:show:)`). Pictures of one capture with different selections share its section meshes: only its entities are meshed again when the blocks or entity types selected change.

## Mobs

A mob is drawn from a model of its type, standing still at its captured position: the body turned to `bodyYaw`, the head turned by `yaw` less `bodyYaw` and pitched by `pitch` where the game's model turns the head, and within the limits the model sets (a horse's head turns at most 20° either way, a camel's 30°). Walking, eating, sitting and every other animation are not drawn; `pose` is ignored for mobs.

The models are the game's own: the parts, cubes, pivots, rotations and texture coordinates of Minecraft 26.3's model layers, printed from the client jar by `Tools/MobLayerDump.java` into `Sources/BuildexRender/MobLayers.swift`. The textures come from the assets folder. The choices the game makes when it draws a mob are ported from its renderers:

- A baby (`baby` true) is drawn with the game's baby model and baby texture, which in 26.3 are separate models, not the adult made smaller.
- The texture follows the look data in `snbt`: the `variant` of cows, pigs and chickens (warm and cold cows, cold pigs and cold chickens also have their own models), a mooshroom's `Type`, a sheep's `Color` and `Sheared`, a horse's `Variant` (coat colour and markings), a rabbit's `RabbitType`, a llama's `Variant`, a goat's `HasLeftHorn` and `HasRightHorn`, and `ChestedHorse` for the chests of donkeys, mules and llamas. A value the game does not have is drawn as the type's default.
- Sheep wool is dyed with the sheep's colour; an adult of any colour but white also has the dyed undercoat, which is all a sheared one shows. Adult mooshrooms carry three mushrooms of their colour.
- Equipment in the `SADDLE` and `BODY` slots is drawn from the game's equipment assets: saddles on pigs, horses, donkeys, mules and camels, horse armour (leather armour in its dye colour), and llama carpets. A trader llama without a carpet wears its own blanket. Babies show no saddle, armour or carpet. The reins of a saddle are drawn only while something rides the mob (`passengers` not empty).
- An invisible mob (`invisible` true) is not drawn, but its saddle, armour and carpet are, as in the game.
- A rider is drawn at its captured position, which is its seat, in its riding pose; a player riding a horse sits on the saddle. Hiding the vehicle with `--show` leaves the rider where it sat.
- A mob type of Minecraft 26.3 that has no model yet is not an id, is left out of the picture, and is named among the unsupported things (`<type>: no model yet`). The types without a model are listed in `MobModels.notYetModelled`.

The mobs with models: cow, mooshroom, pig, sheep, chicken, horse, donkey, mule, goat, rabbit, llama, trader llama and camel.

Differences from the game: rabbits named Toast and sheep named jeb_ look like any other (the record has no mob names); horse markings under armour lose their partly transparent pixels (each pixel is drawn or not); every mob is drawn at the size of its type (the record has no scale attribute).

### Monsters and golems

The layers of these mobs are in `Sources/BuildexRender/MonsterMobLayers.swift` (printed with `--extension`), their drawing in `MonsterMobs.swift`.

- Eyes and other glowing layers (spider, cave spider and phantom eyes, the breeze's eyes) are drawn full bright, so they show in the dark. As in the game, an invisible mob still shows its eyes, and an invisible breeze its wind.
- A creeper with `powered` true wears its swirling charge layer. The game adds that layer to the colour below it; here it is blended over it at half opacity.
- A phantom is 1 + 0.15 × `size` times as large and its whole body is pitched by `pitch`. Its wings and tail are drawn level, where the flapping passes the middle.
- The guardian's and elder guardian's whole body turns with the head, with the spikes out and the eye in the middle, as a guardian that is not moving.
- The breeze is drawn at the start of its idle animation; its body and wind are translucent.
- Slimes, magma cubes and sulfur cubes are `Size` + 1 times as large (1 to 127, as the game allows), not squished. A slime has its translucent outer cube; a magma cube is drawn full bright, as the game lights it at full block light. A sulfur cube has its translucent outer and inner cubes (the small ones on a baby); a block or head in its `BODY` slot is drawn inside it in place of the inner cube.
- A shulker has the colour of `Color` (16, the default, is the plain purple one), sits with its base on the face `AttachFace` names, opens its lid by `Peek` (0 to 100) and turns its head by the look. Silverfish and endermites are drawn straight.
- Blazes and magma cubes are drawn full bright, as the game lights them at full block light. Ghast and happy ghast tentacles are drawn in the middle of their swing, a blaze's rods where they start circling.
- A happy ghast wears the harness of its `BODY` slot (its body drawn slightly smaller inside it), with the goggles over its eyes while ridden and up on its forehead otherwise. A ghastling (baby) has its own model; the game's harness model for it is small enough to stay inside the body.
- Hoglins and zoglins hold their head tilted down and turn it by the yaw only. A strider is cold (`cold`) in the purple texture, turns its whole body by the look unless ridden, and wears its saddle as an adult.
- An iron golem shows cracks by `Health` out of 100: light below 75, medium below 50, heavy below 25. A snow golem wears its carved pumpkin unless `Pumpkin` is false; its upper body and arms turn by a quarter of the head's yaw.
- A copper golem has the texture and full-bright eyes of its `weather_state`, holds the items of its `HAND` and `OFF_HAND` slots with its arms raised, carries the block of its `SADDLE` slot on its antenna and wears the head or item of its `HEAD` slot.
- A warden has its glowing spots full bright and its pulsating spots at a quarter strength; its tendrils and heart are unlit. A wither is drawn twice as large and full bright, with its middle head turned by the look; at or below 150 of its 300 `Health` it wears its swirling armour, half blended; while it charges after being made (`Invul`) it is blue and smaller. The ender dragon is drawn flying straight and level at the start of a wing beat, with full-bright eyes; its head points away from its yaw, as in the game.

The monsters and golems with models: creeper, spider, cave spider, phantom, guardian, elder guardian, creaking, breeze, silverfish, endermite, slime, magma cube, sulfur cube, shulker, blaze, ghast, happy ghast, hoglin, zoglin, strider, iron golem, snow golem, copper golem, warden, wither and ender dragon.

Differences from the game: a creaking's eyes glow only while it is active (it has a target), which the record does not say, so they are drawn unlit; flat parts with transparent pixels (the creaking's side branches, the warden's tendrils) can show a thin line along an edge, where the picture's multisampling reads the texture just outside the part; an invisible sulfur cube hides the block or head inside it, which the game still shows; a block in a sulfur cube is in its default state (the record has no block state for items); a ghast is never drawn with its shooting face and a happy ghast never with the ropes it shows while holding leads (the record says neither); an iron golem never holds out a poppy, and a copper golem is always in its idle state, not carrying items between chests (the record does not say); a warden never sways, sniffs or roars, and its tendrils and heart never glow; the side heads of a wither always face ahead, as with no target; the wither's armour and the charged creeper's are blended over the body instead of added to it, and do not move; the ender dragon never banks, turns its neck, perches, dies or shows its crystal beam (the record has no flight history).

## Skins

The renderer does no networking. `buildex-render skins --sections DIR MANIFEST...` prints, one per line, sorted and each once, the texture URL of every skin and cape the captures' pictures need, exactly as written in the textures properties (the base64 JSON whose `textures` holds `SKIN` and `CAPE` with a `url`). It looks in the profiles and textures of players and mannequins, the cape of a player's appearance, player head blocks, head items on shelves, worn or held by an entity, in item frames and item displays, and any other textures property in an entity's SNBT; only blocks and entities inside each manifest's box count. Only `http(s)://textures.minecraft.net/texture/<hex>` URLs are taken. It reads the manifests, their sections and entities, and needs no assets. With nothing needed it prints nothing and exits 0.

Something else downloads each URL into a folder as `<hex>.png`, `<hex>` being the URL's last part, and passes the folder as `--skins`. A file that is there, at most 1 MiB, a PNG 64 pixels wide and 32 or 64 high, is used; a file that is missing or unreadable leaves that skin as the default one (with `BUILDEX_RENDER_TIMING=1` it is reported among the unsupported things). A skin's `metadata.model` of `slim` gives slim arms. A profile with only a name or id and no textures property is not looked up: it keeps the default skin.

## Face colors

`buildex-render face-colors --assets DIR --out FILE` writes the average colour of every block's faces, for colour search in the Python catalog, and prints the file's path and the number of blocks. It needs no GPU.

```
{"version": 1, "minecraft_version": "26.3",
 "blocks": {"minecraft:stone": {"all": {"color": [126, 126, 126], "variation": 0.0423}, "up": {...}, ...}}}
```

- Every block with a block state file in the assets is a candidate. It is measured in its default state. The assets do not name the default state, so each property takes the value vanilla's default state has for most blocks: `axis` y, `facing` north, the lower or bottom half, slab `type` bottom, `shape` straight, booleans false, sides `none`, numbers their smallest; walls have `up` true, mushroom blocks every side true, campfires `lit` true, a hopper faces down, an observer south, and end rods, lightning rods, amethyst buds and clusters and shulker boxes up.
- Each face of the model is sampled over its texture's UV rectangle, in the texture's own colours: the first frame of an animated texture, before biome tint and before lighting. Tinted textures (grass, leaves, vines, water and the like) count with their grey pixels as the file holds them, so a grass block's top is grey. Pixels weigh by their alpha, so transparent pixels count for nothing and a half-transparent pixel counts half with its colour undarkened; faces weigh by their area, and random variants by their weight.
- A face counts for `up`, `down`, `north`, `south`, `east` or `west`, the side its normal points to most, and for `all`. A side the model has no face for is left out.
- `color` is the weighted mean `[r, g, b]`, 0 to 255; `variation` is the root mean square of the three channels' standard deviations divided by 255 (0 for a flat colour), to four decimals.
- Blocks with no faces (air, fluids, and blocks drawn from their block entity whose model has no elements) and blocks whose model does not load are left out.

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

`buildex-render dev-scene NAME... --sections DIR --out DIR` writes the manifest and section files of a scene built in code (`blocks`, `shapes`, `details`; `room`, `shade` and `lamp` for light; `terrain`, 10 × 8 × 10 sections of hills, sea and a lit tunnel, for timing; `players`, named players, mannequins and heads with made-up skin URLs, for skins and labels; `farm`, every farm animal with a model in its variants, babies, equipment and riders; `monsters`, every monster and golem with a model in its variants), so pictures can be taken without a server. Their render properties approximate the server's. It is a developer command, not part of the interface.
