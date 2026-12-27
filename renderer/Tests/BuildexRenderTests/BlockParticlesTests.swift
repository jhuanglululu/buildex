import XCTest

@testable import BuildexRender

final class BlockParticlesTests: XCTestCase {
  private var folder: URL!
  private var assets: VanillaAssets!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("particles-\(UUID().uuidString)")
    // Particle definitions are all the generation reads of the assets; one sprite each.
    let particles = folder.appendingPathComponent("assets/assets/minecraft/particles")
    try FileManager.default.createDirectory(at: particles, withIntermediateDirectories: true)
    for type in ParticleType.allCases {
      try Data(#"{"textures": ["minecraft:generic_0"]}"#.utf8)
        .write(to: particles.appendingPathComponent("\(type.rawValue).json"))
    }
    assets = VanillaAssets(root: folder.appendingPathComponent("assets"))
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  // A one-section capture of `blocks` (cell to state) over a stone floor at y 0.
  private func record(_ name: String, _ blocks: [SIMD3<Int>: String]) throws -> SnapshotRecord {
    var names = ["minecraft:air", "minecraft:stone"]
    var cells = [UInt16](repeating: 0, count: 4096)
    for x in 0..<16 {
      for z in 0..<16 { cells[z << 4 | x] = 1 }
    }
    for (p, state) in blocks {
      if !names.contains(state) { names.append(state) }
      cells[p.y << 8 | p.z << 4 | p.x] = UInt16(names.firstIndex(of: state)!)
    }
    let file = SectionFile(
      states: names, cells: cells, biomes: ["minecraft:plains"], quarts: nil, blockEntities: [:])
    let hash = try DevelopmentScenes.store(try file.encoded(), in: folder)
    let states = names.map { state -> String in
      let solid = state == "minecraft:stone"
      return """
        "\(state)": {"shade_brightness": 1, "collision_full": \(solid), \
        "solid_render": \(solid), "light_dampening": \(solid ? 15 : 0), \
        "light_emission": \(state.contains("torch") ? 14 : 0), "emissive_rendering": false, \
        "dynamic_shape": false}
        """
    }
    let manifest = """
      {"world": "world", "branch": "main", "box": [0, 0, 0, 15, 15, 15],
       "captured_at": "2026-01-01T00:00:00Z", "minecraft_version": "26.4.1",
       "sections": [{"at": [0, 0, 0], "hash": "\(hash)"}],
       "states": {\(states.joined(separator: ", "))}}
      """
    let url = folder.appendingPathComponent("\(name).json")
    try Data(manifest.utf8).write(to: url)
    return try CaptureStore(directory: folder)
      .record(try CaptureManifest.read(url), name: name, path: url.path)
  }

  // A picture is a steady state: on average a block shows its rate of `animateTick` calls
  // (about 0.078 a tick) times the ticks its particles are drawn on. A vanilla flame lives
  // `int(8 / (0.2 + 0.8 r)) + 4` ticks and is drawn on each of them and the tick it was made
  // on, 20.6 on average: 1.61 flames per torch.
  func testATorchShowsItsRateTimesTheFlameLifetime() throws {
    var blocks: [SIMD3<Int>: String] = [:]
    for y in 1...4 {
      for z in 0..<16 {
        for x in 0..<16 { blocks[SIMD3(x, y, z)] = "minecraft:torch" }
      }
    }
    let made = BlockParticles.generate(
      try record("torches", blocks), time: PictureTime.noon, types: [.flame], assets: assets)
    let measured = Double(made.instances.count) / Double(blocks.count)
    XCTAssertEqual(measured, 1.61, accuracy: 0.16)
  }

  // The random numbers of a block come from its position and state, not from the rest of the
  // capture: other blocks out of its particles' reach leave them as they were.
  func testFarBlocksLeaveACampfiresParticlesAlone() throws {
    // A campfire gives off smoke on many ticks, so it always has particles to compare.
    let campfire = SIMD3(2, 1, 2)
    let state = "minecraft:campfire[facing=north,lit=true,signal_fire=false,waterlogged=false]"
    let alone = try record("alone", [campfire: state])
    let crowded = try record(
      "crowded",
      [
        campfire: state, SIMD3(13, 1, 13): "minecraft:soul_torch",
        SIMD3(12, 6, 3): "minecraft:stone", SIMD3(3, 1, 12): "minecraft:torch",
      ])
    func near(_ record: SnapshotRecord) -> [String] {
      BlockParticles.generate(
        record, time: PictureTime.noon, types: Set(ParticleType.allCases), assets: assets
      ).instances
        .filter { abs($0.position.x - 2.5) < 2 && abs($0.position.z - 2.5) < 2 }
        .map { "\($0.type) \($0.position) \($0.size) \($0.color) \($0.age)" }
    }
    let first = near(alone)
    XCTAssertFalse(first.isEmpty)
    XCTAssertEqual(first, near(crowded))
  }
}
