# Buildex plugin

A Paper 26.3 plugin that serves the Buildex protocol: a WebSocket at `ws://127.0.0.1:25570/buildex` through which the Buildex client reads world sections, commits block edits to the world or to worktrees, and lists, undoes and redoes them. Edits go through FastAsyncWorldEdit, which must be installed on the server for commits (also to worktrees, whose blocks it checks), undo and redo.

## Build and test

Requires Java 25.

- `./gradlew build` builds `build/libs/buildex-0.1.0.jar`; copy it into the server's `plugins/` folder.
- `./gradlew test` runs the tests. They need no server.
- `./gradlew runFakeServer -Pport=25571` serves the protocol on `ws://127.0.0.1:25571/buildex` over an in-memory world (one world named `world`, y -64 to 319, stone below y 0 and air above) until stopped with Ctrl-C. It is for checking a client without Minecraft; nothing is saved, and each branch keeps 200 checkpoints. Its catalog has air, oak stairs, stone and the oak sign, wall sign and hanging sign; sign data is checked there as on a server. Besides the protocol it serves `fake_set` with `at` `[x, y, z]` and `state`, which changes one block without a checkpoint, as a player would, so overriding can be checked. `capture` works there with fixed lighting (air lets all light through, every other state is opaque like stone) and no entities; block-entity data in its sections is the written data after `"powered": false`. Regions and annotations are kept in memory there, and nothing is drawn; `region_show` and `region_hide` change the rules of its fake players and print them. It also serves `fake_player` with `name`, `eye` `[x, y, z]` and optional `yaw` and `pitch`, which puts a standing player (feet 1.62 below the eyes) into the world, or with `name` and `remove: true` takes one out; `players` lists them without a `target`, and `tell` prints each line it delivers, treating a teleport target as blocked unless its feet and head blocks are air.
- `./gradlew runServer` starts a development server in `run/` with FastAsyncWorldEdit, PacketEvents and Axiom.

The build runs Error Prone and treats every warning as an error.

## Viewing a worktree in game

Viewing needs PacketEvents 2.14.0 or later (the first release for 26.3), installed as its own plugin in `plugins/`; Buildex does not bundle it. Without it the plugin runs as before and `/worktree view` answers that PacketEvents is needed.

`/worktree` needs the permission `buildex.worktree.view`, which ops have by default; without it the command is not offered and is refused. A viewer who loses it can still `/worktree leave`.

- `/worktree view <name>` shows the worktree `<name>` of your world in place of the world at the cells it changed, to you alone. Names complete with Tab. Viewing another worktree switches to it; `/worktree view main` is the same as `/worktree leave`.
- `/worktree leave` shows the world again.

The world is never changed for a view. Your client is sent the worktree's blocks when the view starts, again after every chunk it loads, and whenever the worktree changes (a commit, undo, redo or yield on it); every block packet the server sends you at those cells is rewritten to the worktree's block, and the world's block-entity data and block events there are dropped. A cell the worktree no longer has is sent back as the world's block. A merge changes the world, which then holds the worktree's blocks, so a viewer sees no change. The view ends when you leave, quit, change worlds, when the worktree is removed, and when the plugin stops; after a restart nobody is viewing.

While viewing:

- Nothing you do changes the world: placing, breaking and using blocks, buckets, signs, entities, hanging entities, vehicles, projectiles, and dropping and picking up items are cancelled, and so is stepping on pressure plates, farmland or tripwire. A cancelled action is answered with a chat line at most every 5 seconds.
- You move as your client shows the worktree: you can fly, and the server accepts moves into or through blocks only the world has (`PlayerFailMoveEvent` clipped into block and moved wrongly). Your game mode is not changed. Damage from the world's blocks where you are (suffocation, cactus, berry bushes, magma, fire, lava, campfires, powder snow, drowning) is cancelled.
- When the view ends, for any reason, you are put back at the exact place and facing where it started (switching worktrees keeps the first start), so nothing reached through the world's blocks is kept. Your flight is as it was then; after a game mode change while viewing, the new mode's default. When the start's world is no longer loaded, you go to your world's spawn.

The start (flight, game mode, place and facing) is kept in your player data while you view. Quitting while viewing puts you back before your position is saved, and the next join puts you back again; a crash or a stop without Buildex is put right at your next join.

## Players, regions, annotations and chat

The protocol's `players`, `region_*`, `annotation_*` and `tell` act on the connection's world.

- `players` lists the players in the world, except spectators, invisible players and players a vanish plugin marked with the `vanished` metadata. `target` is the block the player looks at within 128 blocks, hit on its outline as the crosshair picks it and looking through fluids. The ray stops at the first chunk that is not loaded, so a lookup never loads chunks; a player looking into unloaded chunks has no `target`.
- Regions are named boxes with tags and a color, kept per world in `plugins/Buildex/regions/<world>/regions.json`. Players see them in the world; see below. What a script saves on a worktree is named `<name>+<worktree>` (`gate+wall`) and is a region of its own beside the `gate` of `main`; it goes when the worktree is removed, and a merge does not move it, so run the script on `main` after a merge. A world holds at most 1,024 regions with plain names, and 1,024 more for each worktree. The last changes (`last_change`, `last_change.<worktree>`) are not in that file: they are read from the history each time.
- Annotations are lines and labels, kept in memory per world, at most 128 per world, and are gone at their `expires`, at a restart and when the plugin stops. `from`, `to` and `at` are exact points and may have decimals; line ends and labels are drawn exactly there, not at block corners. A `label` is a text display centred on `at` with the bottom of its text there; a `line` is dust particles every half second from `from` to `to`. Only a `label` has `text`, which may contain new lines; `text` on a `line` is refused with `invalid_annotation`, and a caption for one is a separate `label`. The former kind `box` is refused with a message naming `region_put`. Labels are spawned only into loaded chunks, are never saved with the world (they carry the tag `buildex_annotation`, which captures leave out), come back when their chunk loads again, and are seen within the server's display tracking range (`entity-tracking-range.display` in `spigot.yml`, 128 blocks by default). Line particles reach players up to 512 blocks away.
- `tell` sends `[Buildex] TEXT` to the named player (any case) or to every player in the world, spectators and vanished players included. With `teleport`, a gold `[tp]` button follows; its hover shows the eye position, and clicking it moves the clicking player so their standing eyes are at `eye`, keeping their own yaw and pitch unless given. The feet block (eyes minus 1.62, the standing eye height) and the block above it must be passable and inside the world height; if not, the line is sent without the button and the result has `blocked: true`. A click checks again, with the clicking player's own eye height. The button works for 30 minutes. When it cannot teleport, the player sees `World is not loaded`, `Teleport target is blocked` or `Teleport failed` (another plugin cancelled the teleport).

### How regions are drawn

A region is thin glowing bars of its color's concrete along the twelve edges of its box, and its name in that color at the center of the box, readable through blocks. Names of large boxes are drawn larger, up to ten times for one 200 blocks long or more.

- Every player has their own list of show and hide rules, set with `/region show` and `/region hide` or by the CLI for everyone online. Without a rule everything is shown. The list is kept in the player's data (`buildex:region_rules`) and holds for every world. A region a player hides is not sent to their client at all.
- There is no size limit. Each edge is cut into pieces of 32 blocks from its lower end, and a player gets the pieces and names whose middle is within 128 blocks of them horizontally, the nearest 1,024 when there are more. Height does not count. So standing far inside a very large box shows none of its edges, and its name appears only within 128 blocks of its center.
- The displays follow the regions, rules and players every half second, at most 256 new ones at a time. They are spawned only into loaded chunks, are never saved with the world, and carry the tag `buildex_annotation`, so captures leave them out. They are also limited by `entity-tracking-range.display` in `spigot.yml` (128 by default) and by the view distance; with a smaller value they disappear sooner.

### `/region`

`/region` needs the permission `buildex.region`, which ops have by default. It works on the regions of your world, the same ones `region_list` returns. Paper also registers it as `/buildex:region`; when another plugin such as WorldGuard owns `/region`, use `/buildex:region`. The buttons in its replies always run `/buildex:region`. Names, tags and colors complete with Tab.

- `/region put <name> [#tag ...] [color]` stores your WorldEdit cuboid selection (`//pos1` and `//pos2`, or the wand) as the region `<name>` of the selection's world, replacing one of the same name; tags and color you do not give are kept from it. It needs FastAsyncWorldEdit. Names are 1 to 64 of `a-z`, `0-9`, `_`, `-`, `.` and `:`, starting with a letter or digit; tags are 1 to 32 without the dot. After `put`, `tag` and `remove`, a name with a colon goes in double quotes (`/region tag "house:hall" +upper`), which Tab adds; `show` and `hide` take it without. The color is one of the 16 dyes.
- `/region list [#tag] [page]` lists the regions, or those with the tag, 8 to a page, with `[<<] [<] (n/N) [>] [>>]` below. Hovering a name shows its corners, size, tags and description; clicking it puts `/buildex:region tag <name>` into the chat box. `[hide]` or `[show]` changes whether you see it, and `[tp]` takes you to its center, or to the first free place above that. The buttons are for players; `[tp]` works for 30 minutes.
- `/region show` and `/region hide` take a name, a `#tag` or `all`, and are for you alone. The last rule that matches a region decides, so a hidden tag also hides regions that get it later. `all` forgets your earlier rules, and always means every region, also when one is named `all`.
- `/region tag <name> [+tag ...] [-tag ...]` adds and removes tags; without any it says how many the region has, with the tags in the hover. Tags starting with `from_` or `script_` are set by Buildex.
- `/region here [page]` lists the regions your feet are in, hidden ones too.
- `/region remove <name>` removes a region. A last change can only be hidden.

## Configuration

`plugins/Buildex/config.yml`:

- `bridge.port`: the WebSocket port, 1 to 65535. Default `25570`.
- `bridge.bind-address`: the IP address to listen on. Default `"127.0.0.1"`, which accepts this computer only, over plain WebSocket and without a token. Any other address, such as `"0.0.0.0"`, requires TLS and the token; the plugin does not start without them.
- `history.checkpoints-per-branch`: how many of the newest checkpoints each branch keeps for `log`, `diff` and `undo`, 1 to 100000. Default `200`. Older ones are deleted; lowering the value deletes the oldest at the next start.
- `bridge.token`: the secret a remote client sends as `Authorization: Bearer <token>`. Left empty, a remote listener writes a random token here at start. A token you set needs at least 32 printable ASCII characters without spaces, with at least 16 different ones.

A remote listener uses `plugins/Buildex/tls/cert.pem` (certificate chain, PEM) and `tls/key.pem` (unencrypted PKCS#8 key). When either is missing, a self-signed certificate is generated, and its SHA-256 fingerprint is logged at every start. Keep `config.yml` and `tls/key.pem` private.

Checkpoints are saved in `plugins/Buildex/history/<world>/`, outside the world save, and survive restarts, as do undone checkpoints until the next new checkpoint on their branch ends redo. A checkpoint file that cannot be read at start is renamed to `.damaged`, named in a warning, and left out of the log.

Worktrees are saved in `plugins/Buildex/worktrees/<world>/<name>/`, also outside the world save, so a restart never puts worktree blocks into the world. Each holds `worktree.json`, the overlay snapshot `overlay.bxo` and the journal `overlay.log` of changes since the snapshot; a change cut short by a crash is dropped at the next start. A worktree whose files cannot be read is named in a warning and left out, and its name cannot be reused until its folder is moved away.

Regions are saved in `plugins/Buildex/regions/<world>/regions.json`, written to a temporary file and renamed over the old one. A file from before protocol 2 is read as it is, without tags, colors or a source; a region in it named `last_change` is named in a warning and left out. A region that a script saved on a worktree under a plain name, as earlier versions stored it, is read as `<name>+<worktree>`. An expired region leaves the file at the next change. A file that cannot be read is renamed to `regions.json.damaged`, named in a warning, and the world starts with no regions.

## Block-entity data in sections

A section's data JSON maps a cell index to one object per block entity, the same for `get_sections` and `capture`. Its fields keep the old plugin's names. Fields whose value would be null are left out, except a head's `texture` and `player`.

Every block entity has:

- `clientSnbt`: the SNBT of the update tag Paper sends a vanilla client for the block, for example `{patterns:[{color:"red",pattern:"minecraft:stripe_top"}]}` for a banner or `{}` for a chest. Values that count down every tick are removed: a spawner's `Delay`, an end gateway's `Age`, and the `display_item` in a vault's `shared_data`. Plugin data (`BukkitValues`, `PublicBukkitValues`) and the item components that hold other items, book pages, block-entity or entity data, or custom data (`minecraft:container`, `minecraft:bundle_contents`, `minecraft:charged_projectiles`, `minecraft:container_loot`, `minecraft:writable_book_content`, `minecraft:written_book_content`, `minecraft:custom_data`, `minecraft:block_entity_data`, `minecraft:entity_data`, `minecraft:bucket_entity_data`) are removed at every depth, so a shelf's items keep their ids and looks but not their contents. So are a command block's `Command` and `LastOutput` and the mob data of spawners and trial spawners (`SpawnData`, `SpawnPotentials`, `spawn_data`). SNBT that cannot be read is sent as `{}`.
- `powered`: whether the block is indirectly powered by redstone.

Some kinds also have:

- Chests (also trapped and copper chests) and ender chests: `animation` `{"kind": "chest", "openTarget": bool}`, true while a player has it open.
- Shulker boxes: `animation` `{"kind": "shulker", "openTarget": bool}`, true while opening or open.
- Bells: `animation` `{"kind": "bell", "shaking": bool, "direction": "NORTH"}`; `direction` is the side last rung, left out when never rung.
- Shelves: `shelfItems` `{"0": item, "1": item, "2": item}` with only the slots that hold an item; an item is the record below.

The old `animation` fields `openProgress`, `openingState` and `ticks` change every tick and are never sent.

The five kinds a commit can write also carry the fields `commit` takes, after the fields above, so a block read from a section commits again unchanged (a commit ignores the four fields above):

- Banners: `patterns` `[[pattern, color], ...]`, for example `[["minecraft:stripe_top", "red"]]`.
- Heads and skulls: `texture` (the profile's `textures` value, or null) and `player` (the profile name, or null).
- Shelves: `items`, three slots each null or `{id, count, components?}`, and `align_items_to_bottom`.
- Chiseled bookshelves: `items`, six slots, and `last_interacted_slot` (-1 to 5).
- Signs and hanging signs, standing and on walls: `front` and `back`, each `{"lines": [four strings], "color": dye name, "glowing": bool}`, and `waxed`.

A commit takes sign data only in exactly that shape: no other keys, four lines that are plain strings of at most 256 characters with no control characters and no `§`, and one of the 16 dye names. Each line is written as a plain text component (a string tag) with no style, click or hover event, as `front_text` and `back_text` `{messages, color, has_glowing_text}` and `is_waxed`. Reading a sign from the world flattens each line to plain text: the text of the component and of its `extra` parts, a translated part as its fallback or else its key, a key bind as its key, other kinds of part as nothing; styles, click and hover events are dropped, then `§` with the character after it and control characters are removed and the line is cut to 256 characters. The filtered text players with chat filtering see (`filtered_messages`) is not read, and a written sign has none. A sign committed back as it was read is not a change, so it keeps whatever formatting the world gave it.

The written fields need FastAsyncWorldEdit; without it sections carry only the fields above.

A worktree cell that has an entry shows the data of its block placed outside the world from its state and written data. It has `clientSnbt` and `animation` as a newly placed block of that kind has them (chests closed, bells still), `powered` is always false, a shelf's `shelfItems` come from the entry's items, and a sign's `clientSnbt` holds its written text. A block written by a script carries no other data: a chest or pot written to a worktree is empty there (no contents, no sherds).

An item (shelf items, entity equipment, item frames and item displays) is `{textures, profile, sherds, itemModel, modelRemoved, glint, dyedColor, potionColor, fireworkColor, trimMaterial, customModelData: {floats, flags, strings, colors}, damage, maxDamage, count, broken, chargeType, bannerPatterns: [{pattern, color}], baseColor, blockState, componentTypes, trimPattern, mapContents: {mapId, colors, decorations: [{type, x, y, rotation, name, renderOnFrame}]}, kineticForwardMovement}`; `mapContents.colors` is the 128 × 128 map pixels in Base64.

## Entity records

The `entities` frame of a capture is a JSON array of entity records sorted by `id`, for every entity the old renderer drew (displays, armor stands, item frames, paintings, players, mannequins, boats, minecarts, end crystals, cushions) whose origin is inside the box, always from `main`. Players are left out in spectator mode, when invisible, when a plugin marks them with `vanished` metadata, and when riding a vehicle that is not drawn:

`{id, type, name?, x, y, z, yaw, pitch, bodyYaw, pose, snbt, textures, equipment, displayBlock, displayOffset, frame: {item, invisible, rotation, facing, appearance}, riding, bedFacing, mainArm, equipmentAppearance, displayItem, displayAppearance, playerAppearance: {skinLayers, capeTexture}, animation}`

`name` is the label the game draws above the entity: a player's name, or a mannequin's custom name as plain text (at most 256 characters) when it is set and always shown; other entities have none. It is not part of `snbt`. `equipment` maps a slot (`HEAD`, `CHEST`, `LEGS`, `FEET`, `HAND`, `OFF_HAND`) to an item id and `equipmentAppearance` the slot to an item record; `snbt` is the entity's SNBT (`{}` for players) with only the top-level keys the renderer reads: `color`, `ShowBottom`, `BeamTarget`, `DisplayState`, `block_state`, `item`, `item_display`, `transformation`, `billboard`, `brightness`, `text`, `line_width`, `text_opacity`, `alignment`, `shadow`, `default_background`, `background`, `variant`, `Item`, `ItemRotation`, `item_rotation`, `Invisible`, `Pose`, `ShowArms`, `NoBasePlate`, `Small` and `LeftHanded`. Below them the plugin data and item components listed for block-entity SNBT are removed at every depth, so an item keeps its id and looks but not its contents. SNBT that cannot be read is sent as `{}`. `animation` is a player's or mannequin's `{age, attackTime, attackArm, swinging, swingTime, swingDuration, swingAnimationType, usingItem, useTicks, useDuration, useAnimation, useHand, walkPosition, walkSpeed, swimAmount, fallFlyingTicks, crouching, swimming, fallFlying, velocity, crossbowChargeDuration}`. A capture waits up to two seconds per chunk for its entities to load.

