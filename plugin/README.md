# Buildex plugin

A Paper 26.3 plugin that serves the Buildex protocol: a WebSocket at `ws://127.0.0.1:25570/buildex` through which the Buildex client reads world sections, commits block edits to the world or to worktrees, and lists, undoes and redoes them. Edits go through FastAsyncWorldEdit, which must be installed on the server for commits (also to worktrees, whose blocks it checks), undo and redo.

## Build and test

Requires Java 25.

- `./gradlew build` builds `build/libs/buildex-0.1.0.jar`; copy it into the server's `plugins/` folder.
- `./gradlew test` runs the tests. They need no server.
- `./gradlew runFakeServer -Pport=25571` serves the protocol on `ws://127.0.0.1:25571/buildex` over an in-memory world (one world named `world`, y -64 to 319, stone below y 0 and air above) until stopped with Ctrl-C. It is for checking a client without Minecraft; nothing is saved, and each branch keeps 200 checkpoints. Besides the protocol it serves `fake_set` with `at` `[x, y, z]` and `state`, which changes one block without a checkpoint, as a player would, so overriding can be checked. `capture` works there with fixed lighting (air lets all light through, every other state is opaque like stone) and no entities; block-entity data in its sections is the written data after `"powered": false`.
- `./gradlew runServer` starts a development server in `run/` with FastAsyncWorldEdit and Axiom.

The build runs Error Prone and treats every warning as an error.

## Configuration

`plugins/Buildex/config.yml`:

- `bridge.port`: the WebSocket port, 1 to 65535. Default `25570`.
- `bridge.bind-address`: the IP address to listen on. Default `"127.0.0.1"`, which accepts this computer only, over plain WebSocket and without a token. Any other address, such as `"0.0.0.0"`, requires TLS and the token; the plugin does not start without them.
- `history.checkpoints-per-branch`: how many of the newest checkpoints each branch keeps for `log`, `diff` and `undo`, 1 to 100000. Default `200`. Older ones are deleted; lowering the value deletes the oldest at the next start.
- `bridge.token`: the secret a remote client sends as `Authorization: Bearer <token>`. Left empty, a remote listener writes a random token here at start. A token you set needs at least 32 printable ASCII characters without spaces, with at least 16 different ones.

A remote listener uses `plugins/Buildex/tls/cert.pem` (certificate chain, PEM) and `tls/key.pem` (unencrypted PKCS#8 key). When either is missing, a self-signed certificate is generated, and its SHA-256 fingerprint is logged at every start. Keep `config.yml` and `tls/key.pem` private.

Checkpoints are saved in `plugins/Buildex/history/<world>/`, outside the world save, and survive restarts, as do undone checkpoints until the next new checkpoint on their branch ends redo. A checkpoint file that cannot be read at start is renamed to `.damaged`, named in a warning, and left out of the log.

Worktrees are saved in `plugins/Buildex/worktrees/<world>/<name>/`, also outside the world save, so a restart never puts worktree blocks into the world. Each holds `worktree.json`, the overlay snapshot `overlay.bxo` and the journal `overlay.log` of changes since the snapshot; a change cut short by a crash is dropped at the next start. A worktree whose files cannot be read is named in a warning and left out, and its name cannot be reused until its folder is moved away.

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

The four kinds a commit can write also carry the fields `commit` takes, after the fields above, so a block read from a section commits again unchanged (a commit ignores the four fields above):

- Banners: `patterns` `[[pattern, color], ...]`, for example `[["minecraft:stripe_top", "red"]]`.
- Heads and skulls: `texture` (the profile's `textures` value, or null) and `player` (the profile name, or null).
- Shelves: `items`, three slots each null or `{id, count, components?}`, and `align_items_to_bottom`.
- Chiseled bookshelves: `items`, six slots, and `last_interacted_slot` (-1 to 5).

The written fields need FastAsyncWorldEdit; without it sections carry only the fields above.

A worktree cell that has an entry shows the data of its block placed outside the world from its state and written data. It has `clientSnbt` and `animation` as a newly placed block of that kind has them (chests closed, bells still), `powered` is always false, and a shelf's `shelfItems` come from the entry's items. A block written by a script carries no other data: a chest, sign or pot written to a worktree is empty there (no contents, no text, no sherds).

An item (shelf items, entity equipment, item frames and item displays) is `{textures, profile, sherds, itemModel, modelRemoved, glint, dyedColor, potionColor, fireworkColor, trimMaterial, customModelData: {floats, flags, strings, colors}, damage, maxDamage, count, broken, chargeType, bannerPatterns: [{pattern, color}], baseColor, blockState, componentTypes, trimPattern, mapContents: {mapId, colors, decorations: [{type, x, y, rotation, name, renderOnFrame}]}, kineticForwardMovement}`; `mapContents.colors` is the 128 × 128 map pixels in Base64.

## Entity records

The `entities` frame of a capture is a JSON array of entity records sorted by `id`, for every entity the old renderer drew (displays, armor stands, item frames, paintings, players, mannequins, boats, minecarts, end crystals, cushions) whose origin is inside the box, always from `main`. Players are left out in spectator mode, when invisible, when a plugin marks them with `vanished` metadata, and when riding a vehicle that is not drawn:

`{id, type, x, y, z, yaw, pitch, bodyYaw, pose, snbt, textures, equipment, displayBlock, displayOffset, frame: {item, invisible, rotation, facing, appearance}, riding, bedFacing, mainArm, equipmentAppearance, displayItem, displayAppearance, playerAppearance: {skinLayers, capeTexture}, animation}`

`equipment` maps a slot (`HEAD`, `CHEST`, `LEGS`, `FEET`, `HAND`, `OFF_HAND`) to an item id and `equipmentAppearance` the slot to an item record; `snbt` is the entity's SNBT (`{}` for players) with only the top-level keys the renderer reads: `color`, `ShowBottom`, `BeamTarget`, `DisplayState`, `block_state`, `item`, `item_display`, `transformation`, `billboard`, `brightness`, `text`, `line_width`, `text_opacity`, `alignment`, `shadow`, `default_background`, `background`, `variant`, `Item`, `ItemRotation`, `item_rotation`, `Invisible`, `Pose`, `ShowArms`, `NoBasePlate`, `Small` and `LeftHanded`. Below them the plugin data and item components listed for block-entity SNBT are removed at every depth, so an item keeps its id and looks but not its contents. SNBT that cannot be read is sent as `{}`. `animation` is a player's or mannequin's `{age, attackTime, attackArm, swinging, swingTime, swingDuration, swingAnimationType, usingItem, useTicks, useDuration, useAnimation, useHand, walkPosition, walkSpeed, swimAmount, fallFlyingTicks, crouching, swimming, fallFlying, velocity, crossbowChargeDuration}`. A capture waits up to two seconds per chunk for its entities to load.

