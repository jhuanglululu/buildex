import Foundation

/// Small scenes built in code and written as a capture manifest plus its section files, so
/// pictures can be taken without a server. For development only: the render properties of
/// their states are approximations of the server's, not read from it.
public enum DevelopmentScenes {
  public static let names = [
    "blocks", "shapes", "details", "room", "shade", "lamp", "terrain", "players", "particles",
    "farm", "humanoids", "animals", "monsters",
  ]

  struct Scene {
    var box: [Int]
    var blocks: [SIMD3<Int>: String] = [:]
    /// The state of cells `blocks` does not name; nil leaves them air.
    var generated: ((SIMD3<Int>) -> String?)? = nil
    var data: [SIMD3<Int>: [String: Any]] = [:]
    var entities: [[String: Any]] = []
  }

  /// Writes scene `name` as `<captures>/<name>.json` and its sections (and entities) into the
  /// store `sections`. Returns the manifest's path.
  @discardableResult
  public static func write(_ name: String, sections: URL, captures: URL) throws -> URL {
    guard let scene = scene(name) else {
      throw CapturePictures.Failure(
        reason: "There is no scene \"\(name)\"; the scenes are \(names.joined(separator: ", ")).")
    }
    let box = scene.box
    var listed: [CaptureManifest.Section] = []
    var states = Set(["minecraft:air"])
    for sy in (box[1] >> 4)...(box[4] >> 4) {
      for sz in (box[2] >> 4)...(box[5] >> 4) {
        for sx in (box[0] >> 4)...(box[3] >> 4) {
          var names = ["minecraft:air"]
          var index = ["minecraft:air": UInt16(0)]
          var cells = [UInt16](repeating: 0, count: 4096)
          var entities: [Int: BlockEntityData] = [:]
          for cell in 0..<4096 {
            let p = SIMD3(sx * 16 + (cell & 15), sy * 16 + (cell >> 8), sz * 16 + ((cell >> 4) & 15))
            guard let state = scene.blocks[p] ?? scene.generated?(p) else { continue }
            if index[state] == nil {
              index[state] = UInt16(names.count)
              names.append(state)
            }
            cells[cell] = index[state]!
            states.insert(state)
            if let data = scene.data[p] { entities[cell] = BlockEntityData(fields: data) }
          }
          // Names in order of first occurrence in cell order, as the plugin writes them.
          var order: [UInt16] = []
          var local = [Int](repeating: -1, count: names.count)
          for value in cells where local[Int(value)] < 0 {
            local[Int(value)] = order.count
            order.append(value)
          }
          let file = SectionFile(
            states: order.map { names[Int($0)] },
            cells: order.count == 1 ? nil : cells.map { UInt16(local[Int($0)]) },
            biomes: ["minecraft:plains"], quarts: nil, blockEntities: entities)
          let hash = try store(try file.encoded(), in: sections)
          listed.append(CaptureManifest.Section(at: [sx, sy, sz], hash: hash))
        }
      }
    }
    var entitiesHash: String? = nil
    if !scene.entities.isEmpty {
      let json = try JSONSerialization.data(
        withJSONObject: scene.entities, options: [.sortedKeys])
      entitiesHash = try store([UInt8](json), in: sections)
    }
    let manifest = CaptureManifest(
      name: name, world: "world", branch: "main", box: box,
      capturedAt: "2026-11-24T00:00:00Z", minecraftVersion: "26.4.1", sections: listed,
      states: Dictionary(uniqueKeysWithValues: states.map { ($0, properties($0)) }),
      entities: entitiesHash)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
    let url = captures.appendingPathComponent(name + ".json")
    try encoder.encode(manifest).write(to: url)
    return url
  }

  /// Stores bytes under their hash; returns the hash.
  static func store(_ bytes: [UInt8], in sections: URL) throws -> String {
    let hash = SectionFile.hash(bytes)
    let folder = sections.appendingPathComponent(String(hash.prefix(2)))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(bytes).write(to: folder.appendingPathComponent(hash))
    return hash
  }

  /// Render properties close to the server's for the states the scenes use.
  static func properties(_ state: String) -> CaptureManifest.StateProperties {
    let type = String(state.split(separator: "[").first ?? "")
    let name = type.replacingOccurrences(of: "minecraft:", with: "")
    let cubes = [
      "stone", "grass_block", "dirt", "oak_planks", "bricks", "cobblestone", "gold_block",
      "diamond_block", "oak_log", "glowstone", "stone_bricks", "sandstone", "white_wool",
      "sand", "gravel", "deepslate", "coal_ore",
      // Of the particles scene.
      "netherrack", "soul_soil", "soul_sand", "obsidian", "crying_obsidian", "furnace",
      "blast_furnace", "smoker", "bookshelf", "redstone_ore", "mycelium", "respawn_anchor",
      "wet_sponge", "hay_block", "magma_block", "red_sand", "white_concrete_powder",
      "suspicious_sand", "dripstone_block", "beehive", "redstone_block", "potent_sulfur",
    ]
    let emission =
      [
        "glowstone": 15, "torch": 14, "wall_torch": 14, "lantern": 15,
        // Of the particles scene.
        "soul_torch": 10, "soul_wall_torch": 10, "copper_torch": 14, "copper_wall_torch": 14,
        "redstone_torch": 7, "redstone_wall_torch": 7, "campfire": 15, "soul_campfire": 10,
        "furnace": 13, "blast_furnace": 13, "smoker": 13, "fire": 15, "soul_fire": 10,
        "lava": 15, "nether_portal": 11, "end_rod": 14, "redstone_ore": 9, "crying_obsidian": 10,
        "respawn_anchor": 15, "brewing_stand": 1, "sculk_sensor": 1,
        "calibrated_sculk_sensor": 1, "candle": 6, "white_candle": 9, "red_candle": 12,
        "lime_candle": 3, "candle_cake": 3, "end_gateway": 15, "end_portal": 15,
        "magma_block": 3, "ender_chest": 7, "enchanting_table": 7, "firefly_bush": 2,
        "vault": 12, "trial_spawner": 8,
      ][name] ?? 0
    if ["spawner", "trial_spawner", "vault"].contains(name) {
      return .init(
        shadeBrightness: 1, collisionFull: true, solidRender: false, lightDampening: 0,
        lightEmission: emission, emissiveRendering: false, dynamicShape: false)
    }
    if cubes.contains(name) || state.contains("type=double") {
      return .init(
        shadeBrightness: 0.2, collisionFull: true, solidRender: true, lightDampening: 15,
        lightEmission: emission, emissiveRendering: false, dynamicShape: false)
    }
    if name == "glass" {
      return .init(
        shadeBrightness: 1, collisionFull: true, solidRender: false, lightDampening: 0,
        lightEmission: 0, emissiveRendering: false, dynamicShape: false)
    }
    if name.hasSuffix("_leaves") {
      return .init(
        shadeBrightness: 0.2, collisionFull: true, solidRender: false, lightDampening: 1,
        lightEmission: 0, emissiveRendering: false, dynamicShape: false)
    }
    return .init(
      shadeBrightness: 1, collisionFull: false, solidRender: false,
      lightDampening: name == "water" ? 1 : 0, lightEmission: emission,
      emissiveRendering: false, dynamicShape: false)
  }

  static func scene(_ name: String) -> Scene? {
    switch name {
    case "blocks": return blocks()
    case "shapes": return shapes()
    case "details": return details()
    case "room": return room()
    case "shade": return shade()
    case "lamp": return lamp()
    case "terrain": return terrain()
    case "players": return players()
    case "particles": return particles()
    case "farm": return farmScene()
    case "humanoids": return humanoidsScene()
    case "animals": return animalsScene()
    case "monsters": return monstersScene()
    default: return nil
    }
  }

  static func floor(_ scene: inout Scene, _ state: String, y: Int, size: Int) {
    for x in 0..<size {
      for z in 0..<size { scene.blocks[SIMD3(x, y, z)] = state }
    }
  }

  // Plain cubes: a grass floor and columns of eight block types, the middle ones taller.
  static func blocks() -> Scene {
    var scene = Scene(box: [0, 64, 0, 11, 71, 11])
    floor(&scene, "minecraft:grass_block[snowy=false]", y: 64, size: 12)
    let types = [
      "minecraft:stone", "minecraft:cobblestone", "minecraft:oak_planks", "minecraft:bricks",
      "minecraft:gold_block", "minecraft:oak_log[axis=y]", "minecraft:glowstone",
      "minecraft:diamond_block",
    ]
    for (i, state) in types.enumerated() {
      let x = 2 + (i % 4) * 2
      let z = i < 4 ? 3 : 7
      let height = i % 4 == 1 || i % 4 == 2 ? 3 : 1
      for y in 65..<(65 + height) { scene.blocks[SIMD3(x, y, z)] = state }
    }
    return scene
  }

  // Shapes that are not cubes: stairs, slabs, a fence and a pane joined to their neighbours,
  // glass, leaves, a torch and a pool of water.
  static func shapes() -> Scene {
    var scene = Scene(box: [0, 64, 0, 11, 69, 11])
    floor(&scene, "minecraft:stone", y: 64, size: 12)
    for (i, facing) in ["north", "east", "south", "west"].enumerated() {
      scene.blocks[SIMD3(1 + i * 2, 65, 1)] =
        "minecraft:oak_stairs[facing=\(facing),half=bottom,shape=straight,waterlogged=false]"
    }
    for (i, type) in ["bottom", "top", "double"].enumerated() {
      scene.blocks[SIMD3(1 + i * 2, 65, 3)] = "minecraft:stone_slab[type=\(type),waterlogged=false]"
    }
    for x in 1...5 {
      let west = x > 1
      let east = x < 5
      scene.blocks[SIMD3(x, 65, 5)] =
        "minecraft:oak_fence[east=\(east),north=false,south=false,waterlogged=false,west=\(west)]"
      scene.blocks[SIMD3(x, 65, 7)] =
        "minecraft:glass_pane[east=\(east),north=false,south=false,waterlogged=false,west=\(west)]"
    }
    scene.blocks[SIMD3(1, 65, 9)] = "minecraft:glass"
    scene.blocks[SIMD3(3, 65, 9)] = "minecraft:oak_leaves[distance=1,persistent=true,waterlogged=false]"
    scene.blocks[SIMD3(5, 65, 9)] = "minecraft:torch"
    // A basin of stone bricks round three by three water sources.
    for x in 7...11 {
      for z in 3...7 {
        let rim = x == 7 || x == 11 || z == 3 || z == 7
        scene.blocks[SIMD3(x, 65, z)] = rim ? "minecraft:stone_bricks" : "minecraft:water[level=0]"
      }
    }
    return scene
  }

  // Block entities and an entity: a single and a double chest, a banner with a pattern, a
  // player head, and an armor stand wearing a helmet.
  static func details() -> Scene {
    var scene = Scene(box: [0, 64, 0, 7, 68, 7])
    floor(&scene, "minecraft:stone", y: 64, size: 8)
    let chest = SIMD3(1, 65, 1)
    scene.blocks[chest] = "minecraft:chest[facing=south,type=single,waterlogged=false]"
    scene.data[chest] = ["clientSnbt": "{}"]
    for (x, type) in [(3, "right"), (4, "left")] {
      let p = SIMD3(x, 65, 1)
      scene.blocks[p] = "minecraft:chest[facing=south,type=\(type),waterlogged=false]"
      scene.data[p] = ["clientSnbt": "{}"]
    }
    let banner = SIMD3(6, 65, 3)
    scene.blocks[banner] = "minecraft:red_banner[rotation=0]"
    scene.data[banner] = [
      "clientSnbt":
        #"{patterns:[{pattern:"minecraft:stripe_bottom",color:"white"},{pattern:"minecraft:cross",color:"yellow"}]}"#
    ]
    let head = SIMD3(1, 65, 4)
    scene.blocks[head] = "minecraft:player_head[powered=false,rotation=0]"
    scene.data[head] = ["clientSnbt": "{}"]
    scene.entities = [
      [
        "id": "5f0c0d36-94a4-4a8e-9c84-6a3c7a1f0001", "type": "minecraft:armor_stand",
        "x": 3.5, "y": 65.0, "z": 5.5, "yaw": 0, "pitch": 0, "bodyYaw": 0, "pose": "STANDING",
        "snbt": "{}", "textures": [] as [String],
        "equipment": ["HEAD": "minecraft:diamond_helmet", "CHEST": "minecraft:iron_chestplate"],
      ]
    ]
    return scene
  }

  /// A hollow box of `wall` from `low` to `high` (inclusive), its inside left air.
  static func shell(_ scene: inout Scene, _ wall: String, _ low: SIMD3<Int>, _ high: SIMD3<Int>) {
    for x in low.x...high.x {
      for y in low.y...high.y {
        for z in low.z...high.z
        where x == low.x || x == high.x || y == low.y || y == high.y || z == low.z || z == high.z {
          scene.blocks[SIMD3(x, y, z)] = wall
        }
      }
    }
  }

  // A closed stone-brick room on grass, 26 by 26 inside and four high, with a doorway in the
  // middle of its south wall and a torch on the floor in its north-west corner. The far corners
  // are out of reach of both.
  static func room() -> Scene {
    var scene = Scene(box: [0, 64, 0, 31, 72, 31])
    floor(&scene, "minecraft:grass_block[snowy=false]", y: 64, size: 32)
    shell(&scene, "minecraft:stone_bricks", SIMD3(2, 64, 2), SIMD3(29, 69, 29))
    for x in 3...28 {
      for z in 3...28 { scene.blocks[SIMD3(x, 64, z)] = "minecraft:oak_planks" }
    }
    scene.blocks[SIMD3(15, 65, 29)] = "minecraft:air"
    scene.blocks[SIMD3(15, 66, 29)] = "minecraft:air"
    scene.blocks[SIMD3(4, 65, 4)] = "minecraft:torch"
    return scene
  }

  // Shade: four roofs, each 13 by 13 and three blocks above a sand floor on posts: stone (takes
  // all light), glass (none), leaves and water (as their dampening says).
  static func shade() -> Scene {
    var scene = Scene(box: [0, 64, 0, 31, 69, 31])
    floor(&scene, "minecraft:sand", y: 64, size: 32)
    let roofs = [
      "minecraft:stone", "minecraft:glass",
      "minecraft:oak_leaves[distance=1,persistent=true,waterlogged=false]",
      "minecraft:water[level=0]",
    ]
    for (i, roof) in roofs.enumerated() {
      let x0 = 1 + (i % 2) * 16
      let z0 = 1 + (i / 2) * 16
      for x in x0..<(x0 + 13) {
        for z in z0..<(z0 + 13) { scene.blocks[SIMD3(x, 68, z)] = roof }
      }
      for (x, z) in [(x0, z0), (x0 + 12, z0), (x0, z0 + 12), (x0 + 12, z0 + 12)] {
        for y in 65...67 { scene.blocks[SIMD3(x, y, z)] = "minecraft:oak_log[axis=y]" }
      }
    }
    return scene
  }

  // A sealed room with no opening, lit only by a glowstone block and a lantern.
  static func lamp() -> Scene {
    var scene = Scene(box: [0, 64, 0, 15, 72, 15])
    floor(&scene, "minecraft:grass_block[snowy=false]", y: 64, size: 16)
    shell(&scene, "minecraft:stone_bricks", SIMD3(2, 64, 2), SIMD3(13, 70, 13))
    for x in 3...12 {
      for z in 3...12 { scene.blocks[SIMD3(x, 64, z)] = "minecraft:white_wool" }
    }
    scene.blocks[SIMD3(4, 65, 4)] = "minecraft:glowstone"
    scene.blocks[SIMD3(11, 65, 10)] = "minecraft:lantern[hanging=false,waterlogged=false]"
    return scene
  }

  // Terrain-like ground over 10 × 8 × 10 sections: rolling hills of grass, dirt and stone, sea
  // water below y 62, a tunnel through the stone lit by glowstone, and a few trees.
  static func terrain() -> Scene {
    var scene = Scene(box: [0, 0, 0, 159, 127, 159])
    func surface(_ x: Int, _ z: Int) -> Int {
      let a = sin(Double(x) / 13) * 9 + cos(Double(z) / 17) * 7
      let b = sin(Double(x + z) / 29) * 12
      return 64 + Int((a + b).rounded())
    }
    var trees: [SIMD2<Int>] = []
    for x in stride(from: 6, to: 154, by: 23) {
      for z in stride(from: 9, to: 151, by: 19) where surface(x, z) > 64 {
        trees.append(SIMD2(x, z))
      }
    }
    for tree in trees {
      let top = surface(tree.x, tree.y)
      for y in (top + 1)...(top + 5) {
        scene.blocks[SIMD3(tree.x, y, tree.y)] = "minecraft:oak_log[axis=y]"
      }
      for dx in -2...2 {
        for dz in -2...2 {
          for y in (top + 4)...(top + 6) where abs(dx) + abs(dz) < 4 && (dx != 0 || dz != 0 || y > top + 5) {
            scene.blocks[SIMD3(tree.x + dx, y, tree.y + dz)] =
              "minecraft:oak_leaves[distance=1,persistent=true,waterlogged=false]"
          }
        }
      }
    }
    scene.generated = { p in
      let top = surface(p.x, p.z)
      // A tunnel along x at z 78 to 80, y 40 to 42, with glowstone in its floor.
      if (78...80).contains(p.z), (40...42).contains(p.y) { return nil }
      if (78...80).contains(p.z), p.y == 39, p.x % 12 == 0 { return "minecraft:glowstone" }
      if p.y == 0 { return "minecraft:deepslate[axis=y]" }
      if p.y < top - 3 { return p.y % 9 == 0 && (p.x + p.z) % 7 == 0 ? "minecraft:coal_ore" : "minecraft:stone" }
      if p.y < top { return top <= 62 ? "minecraft:sand" : "minecraft:dirt" }
      if p.y == top { return top <= 62 ? "minecraft:sand" : "minecraft:grass_block[snowy=false]" }
      if p.y <= 61 { return "minecraft:water[level=0]" }
      return nil
    }
    return scene
  }

  // Every block that emits particles by itself, in rows on a stone floor: torches and redstone,
  // candles, campfires and furnaces, fire, lava and portals, blocks over open air (falling
  // blocks, leaves, drips), blocks under a ceiling (spore blossom, dripstone, fluid drips), and
  // the rest on the ground. Bubble columns stand in glass tanks.
  static func particles() -> Scene {
    var scene = Scene(box: [0, 64, 0, 39, 75, 27])
    floor(&scene, "minecraft:stone", y: 64, size: 40)
    func put(_ x: Int, _ y: Int, _ z: Int, _ state: String, data: Bool = false) {
      scene.blocks[SIMD3(x, y, z)] = "minecraft:" + state
      if data { scene.data[SIMD3(x, y, z)] = ["clientSnbt": "{}"] }
    }
    // Torches and redstone, z 2; wall torches hang on a stone block to their north.
    let row1 = [
      "torch", "wall_torch[facing=south]", "soul_torch", "soul_wall_torch[facing=south]",
      "copper_torch", "copper_wall_torch[facing=south]", "redstone_torch[lit=true]",
      "redstone_wall_torch[facing=south,lit=true]",
      "lever[face=floor,facing=north,powered=true]",
      "repeater[delay=4,facing=north,locked=false,powered=true]",
    ]
    for (i, state) in row1.enumerated() {
      let x = 1 + i * 3
      put(x, 65, 2, state)
      if state.contains("wall") { put(x, 65, 1, "stone") }
    }
    scene.blocks[SIMD3(31, 65, 2)] = "minecraft:spawner"
    scene.data[SIMD3(31, 65, 2)] = ["clientSnbt": #"{SpawnData:{entity:{id:"minecraft:zombie"}}}"#]
    put(34, 65, 2, "trial_spawner[ominous=false,trial_spawner_state=active]", data: true)
    put(37, 65, 2, "vault[facing=south,ominous=false,vault_state=active]", data: true)
    // Candles, campfires (the third a signal fire on hay), furnaces and a brewing stand, z 7.
    for count in 1...4 {
      let color = ["", "white_", "red_", "lime_"][count - 1]
      put(count, 65, 7, "\(color)candle[candles=\(count),lit=true,waterlogged=false]")
    }
    put(6, 65, 7, "candle_cake[lit=true]")
    put(9, 65, 7, "campfire[facing=south,lit=true,signal_fire=false,waterlogged=false]", data: true)
    put(
      12, 65, 7, "soul_campfire[facing=south,lit=true,signal_fire=false,waterlogged=false]",
      data: true)
    put(15, 64, 7, "hay_block[axis=y]")
    put(15, 65, 7, "campfire[facing=south,lit=true,signal_fire=true,waterlogged=false]", data: true)
    put(18, 65, 7, "furnace[facing=south,lit=true]")
    put(21, 65, 7, "blast_furnace[facing=south,lit=true]")
    put(24, 65, 7, "smoker[facing=south,lit=true]")
    put(
      27, 65, 7, "brewing_stand[has_bottle_0=false,has_bottle_1=false,has_bottle_2=false]",
      data: true)
    // Bubble columns in glass tanks: up over soul sand, down over magma.
    for (x, below, drag) in [(31, "soul_sand", false), (35, "magma_block", true)] {
      put(x, 64, 7, below)
      for y in 65...67 {
        put(x, y, 7, "bubble_column[drag=\(drag)]")
        for (dx, dz) in [(-1, 0), (1, 0), (0, -1), (0, 1)] { put(x + dx, y, 7 + dz, "glass") }
      }
    }
    // Fire, lava, a nether portal, an end rod, an enchanting table with its shelves, powered
    // wire and lit redstone ore, end gateway and end portal, z 13.
    put(1, 64, 13, "netherrack")
    put(1, 65, 13, "fire[age=0,east=false,north=false,south=false,up=false,west=false]")
    put(4, 64, 13, "soul_soil")
    put(4, 65, 13, "soul_fire")
    put(7, 64, 13, "lava[level=0]")
    put(8, 64, 13, "lava[level=0]")
    for x in 11...14 {
      for y in 65...69 {
        let frame = x == 11 || x == 14 || y == 65 || y == 69
        put(x, y, 13, frame ? "obsidian" : "nether_portal[axis=x]")
      }
    }
    put(17, 65, 13, "end_rod[facing=up]")
    put(22, 65, 13, "enchanting_table", data: true)
    for x in 20...24 {
      for y in 65...66 { put(x, y, 11, "bookshelf") }
    }
    put(26, 65, 13, "redstone_block")
    for x in 27...30 {
      let east = x < 30 ? "side" : "none"
      put(x, 65, 13, "redstone_wire[east=\(east),north=none,power=\(42 - x),south=none,west=side]")
    }
    put(33, 65, 13, "redstone_ore[lit=true]")
    put(36, 66, 13, "end_gateway", data: true)
    put(38, 64, 13, "end_portal", data: true)
    // Blocks over open air, z 19, y 67.
    let floating = [
      "sand", "red_sand", "gravel", "white_concrete_powder", "suspicious_sand[dusted=0]",
      "anvil[facing=north]", "dragon_egg", "crying_obsidian", "wet_sponge",
      "beehive[facing=south,honey_level=5]",
      "oak_leaves[distance=1,persistent=true,waterlogged=false]",
      "birch_leaves[distance=1,persistent=true,waterlogged=false]",
      "cherry_leaves[distance=1,persistent=true,waterlogged=false]",
      "pale_oak_leaves[distance=1,persistent=true,waterlogged=false]",
      "azalea_leaves[distance=1,persistent=true,waterlogged=false]",
      "red_poplar_leaves[distance=1,persistent=true,waterlogged=false]",
      "orange_poplar_leaves[distance=1,persistent=true,waterlogged=false]",
      "yellow_poplar_leaves[distance=1,persistent=true,waterlogged=false]",
    ]
    for (i, state) in floating.enumerated() {
      put(1 + i * 2, 67, 19, state, data: state.hasPrefix("beehive"))
    }
    // Under a stone ceiling at y 70, z 24: a spore blossom, stalactites under water, under
    // lava and under nothing, an icicle, and water and lava on the ceiling.
    for x in 0...18 { put(x, 70, 24, "stone") }
    put(2, 69, 24, "spore_blossom")
    for (x, above) in [(5, "water[level=0]"), (8, "lava[level=0]"), (11, "air")] {
      put(x, 69, 24, "pointed_dripstone[thickness=tip,vertical_direction=down,waterlogged=false]")
      if above != "air" { put(x, 71, 24, above) }
    }
    put(12, 69, 24, "icicle[attached=true,thickness=tip,vertical_direction=down,waterlogged=false]")
    put(14, 71, 24, "water[level=0]")
    put(17, 71, 24, "lava[level=0]")
    // On the ground, z 24.
    for x in 20...22 {
      for z in 23...25 { put(x, 64, z, "mycelium[snowy=false]") }
    }
    put(24, 65, 24, "respawn_anchor[charges=4]")
    put(
      26, 65, 24, "sculk_sensor[power=15,sculk_sensor_phase=active,waterlogged=false]", data: true)
    put(
      28, 65, 24,
      "calibrated_sculk_sensor[facing=north,power=15,sculk_sensor_phase=active,waterlogged=false]",
      data: true)
    put(30, 65, 24, "ender_chest[facing=south,waterlogged=false]", data: true)
    put(32, 65, 24, "wither_rose")
    put(34, 65, 24, "dried_ghast[facing=south,hydration=0,waterlogged=false]")
    put(36, 65, 24, "firefly_bush")
    put(38, 64, 24, "potent_sulfur[potent_sulfur_state=wet]")
    put(38, 65, 24, "water[level=0]")
    return scene
  }

  /// The made-up texture hashes of the `players` scene: `<hex>.png` in a skins folder is the
  /// skin of the URL ending in `<hex>`.
  public static let playerSkins = [
    "alex": String(repeating: "a1", count: 32), "steve": String(repeating: "b2", count: 32),
    "cape": String(repeating: "c3", count: 32), "head": String(repeating: "d4", count: 32),
    "helmet": String(repeating: "e5", count: 32), "mannequin": String(repeating: "f6", count: 32),
  ]

  /// A textures property (base64 of its JSON) naming the skin `hex`, slim or wide, and a cape.
  static func texturesProperty(skin hex: String, slim: Bool = false, cape: String? = nil)
    -> String
  {
    var textures: [String: Any] = [:]
    var skin: [String: Any] = ["url": "http://textures.minecraft.net/texture/" + hex]
    if slim { skin["metadata"] = ["model": "slim"] }
    textures["SKIN"] = skin
    if let cape { textures["CAPE"] = ["url": "http://textures.minecraft.net/texture/" + cape] }
    let json: [String: Any] = [
      "timestamp": 0, "profileId": "00000000000000000000000000000000", "profileName": "Test",
      "textures": textures,
    ]
    let data = try! JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    return data.base64EncodedString()
  }

  // Players for skins and name labels on a grass floor, facing south: Alex (named, slim skin),
  // Steve (named, wide skin and a cape), Nobody (named, no textures property), a player with a
  // skin and no name (as older captures have them), a mannequin with a name and skin, one with
  // neither, a player head block and an armor stand wearing a player head item, both with
  // skins. A wall stands in front of the far player, Hidden, whose label it must cover.
  static func players() -> Scene {
    var scene = Scene(box: [0, 64, 0, 15, 70, 15])
    floor(&scene, "minecraft:grass_block[snowy=false]", y: 64, size: 16)
    let skins = playerSkins
    let head = SIMD3(12, 65, 12)
    scene.blocks[head] = "minecraft:player_head[powered=false,rotation=8]"
    let headTextures = texturesProperty(skin: skins["head"]!)
    scene.data[head] = [
      "clientSnbt":
        "{profile:{id:[I;1,2,3,4],properties:[{name:\"textures\",value:\"\(headTextures)\"}]}}"
    ]
    // The wall in front of Hidden, as high as its label, between it and the south.
    for x in 0...7 {
      for y in 65...69 { scene.blocks[SIMD3(x, y, 4)] = "minecraft:stone_bricks" }
    }
    func entity(
      _ n: Int, type: String = "minecraft:player", x: Double, z: Double, name: String?,
      textures: [String], extra: [String: Any] = [:]
    ) -> [String: Any] {
      var record: [String: Any] = [
        "id": String(format: "5f0c0d36-94a4-4a8e-9c84-6a3c7a1f%04d", n), "type": type,
        "x": x, "y": 65.0, "z": z, "yaw": 0, "pitch": 0, "bodyYaw": 0, "pose": "STANDING",
        "snbt": "{}", "textures": textures, "equipment": [String: String](),
      ]
      if let name { record["name"] = name }
      return record.merging(extra) { _, new in new }
    }
    let helmet: [String: Any] = [
      "textures": [texturesProperty(skin: skins["helmet"]!)], "profile": NSNull(),
      "sherds": [String](),
    ]
    scene.entities = [
      entity(1, x: 3.5, z: 9.5, name: "Alex", textures: [texturesProperty(skin: skins["alex"]!, slim: true)]),
      entity(
        2, x: 6.5, z: 9.5, name: "Steve_2",
        textures: [texturesProperty(skin: skins["steve"]!, cape: skins["cape"]!)]),
      entity(3, x: 9.5, z: 9.5, name: "Nobody", textures: []),
      entity(4, x: 12.5, z: 7.5, name: nil, textures: [texturesProperty(skin: skins["steve"]!)]),
      entity(
        5, type: "minecraft:mannequin", x: 9.5, z: 5.5, name: "Mannequin",
        textures: [texturesProperty(skin: skins["mannequin"]!)]),
      entity(6, type: "minecraft:mannequin", x: 12.5, z: 4.5, name: nil, textures: []),
      entity(7, x: 2.5, z: 2.5, name: "Hidden", textures: [texturesProperty(skin: skins["alex"]!, slim: true)]),
      entity(
        8, type: "minecraft:armor_stand", x: 6.5, z: 5.5, name: nil, textures: [],
        extra: [
          "equipment": ["HEAD": "minecraft:player_head"], "equipmentAppearance": ["HEAD": helmet],
        ]),
    ]
    return scene
  }
}
