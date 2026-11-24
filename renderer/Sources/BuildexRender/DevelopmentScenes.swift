import Foundation

/// Small scenes built in code and written as a capture manifest plus its section files, so
/// pictures can be taken without a server. For development only: the render properties of
/// their states are approximations of the server's, not read from it.
public enum DevelopmentScenes {
  public static let names = ["blocks", "shapes", "details"]

  struct Scene {
    var box: [Int]
    var blocks: [SIMD3<Int>: String] = [:]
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
          for (p, state) in scene.blocks where p.x >> 4 == sx && p.y >> 4 == sy && p.z >> 4 == sz {
            let cell = (p.y & 15) << 8 | (p.z & 15) << 4 | (p.x & 15)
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
      capturedAt: "2026-11-24T00:00:00Z", minecraftVersion: "26.3", sections: listed,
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
    ]
    let emission = ["glowstone": 15, "torch": 14, "lantern": 15][name] ?? 0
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
}
