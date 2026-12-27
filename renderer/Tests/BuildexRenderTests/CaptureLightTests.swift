import XCTest

@testable import BuildexRender

final class CaptureLightTests: XCTestCase {
  // One section of air under a stone roof at y 10 with a one-block hole at (8, 10, 8), and a
  // glowstone at (2, 2, 2). Sky light falls through the hole undimmed, then loses one level
  // per block sideways; nothing comes in through the sides of the capture. Values worked out
  // by hand.
  func testSkyThroughAHoleInARoofAndBlockLightFromGlowstone() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("buildex-light-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var cells = [UInt16](repeating: 0, count: 4096)
    for z in 0..<16 {
      for x in 0..<16 where !(x == 8 && z == 8) { cells[10 << 8 | z << 4 | x] = 1 }
    }
    cells[2 << 8 | 2 << 4 | 2] = 2
    let file = SectionFile(
      states: ["minecraft:air", "minecraft:stone", "minecraft:glowstone"], cells: cells,
      biomes: ["minecraft:plains"], quarts: nil, blockEntities: [:])
    let hash = try DevelopmentScenes.store(try file.encoded(), in: folder)
    func state(dampening: Int, emission: Int) -> String {
      """
      {"shade_brightness": 1, "collision_full": \(dampening > 0), "solid_render": \(dampening > 0), \
      "light_dampening": \(dampening), "light_emission": \(emission), \
      "emissive_rendering": false, "dynamic_shape": false}
      """
    }
    let manifest = """
      {"world": "world", "branch": "main", "box": [0, 0, 0, 15, 15, 15],
       "captured_at": "2026-01-01T00:00:00Z", "minecraft_version": "26.4.1",
       "sections": [{"at": [0, 0, 0], "hash": "\(hash)"}],
       "states": {"minecraft:air": \(state(dampening: 0, emission: 0)),
                  "minecraft:stone": \(state(dampening: 15, emission: 0)),
                  "minecraft:glowstone": \(state(dampening: 15, emission: 15))}}
      """
    let url = folder.appendingPathComponent("roof.json")
    try Data(manifest.utf8).write(to: url)
    let record = try CaptureStore(directory: folder)
      .record(try CaptureManifest.read(url), name: "roof", path: url.path)
    func sky(_ x: Int, _ y: Int, _ z: Int) -> UInt8 { record.light(x, y, z) >> 4 }
    func block(_ x: Int, _ y: Int, _ z: Int) -> UInt8 { record.light(x, y, z) & 15 }

    XCTAssertEqual(sky(3, 12, 3), 15, "above the roof")
    XCTAssertEqual(sky(4, 10, 4), 0, "in the roof")
    XCTAssertEqual(sky(8, 0, 8), 15, "straight down through the hole")
    XCTAssertEqual(sky(9, 5, 8), 14)
    XCTAssertEqual(sky(8, 5, 11), 12)
    XCTAssertEqual(sky(0, 9, 8), 7, "eight blocks from the hole; none from beyond the side")
    XCTAssertEqual(sky(0, 5, 0), 0, "sixteen blocks from the hole")

    XCTAssertEqual(block(2, 2, 2), 15, "the glowstone")
    XCTAssertEqual(block(2, 2, 5), 12)
    XCTAssertEqual(block(5, 4, 3), 9)
  }

  // Two captures list the same section file, in which a custom block is the lamp of one and the
  // stone of the other. Each is drawn and lit as its own manifest says.
  func testACustomBlockIsWhatItsCaptureSaysItLooksLike() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("buildex-looks-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    var cells = [UInt16](repeating: 0, count: 4096)
    cells[2 << 8 | 2 << 4 | 2] = 1
    let file = SectionFile(
      states: ["minecraft:air", "rpg:lamp"], cells: cells, biomes: ["minecraft:plains"],
      quarts: nil, blockEntities: [:])
    let hash = try DevelopmentScenes.store(try file.encoded(), in: folder)
    let store = CaptureStore(directory: folder)
    func record(_ look: String, emission: Int) throws -> SnapshotRecord {
      func state(solid: Bool, emission: Int) -> String {
        """
        {"shade_brightness": 1, "collision_full": \(solid), "solid_render": \(solid), \
        "light_dampening": \(solid ? 15 : 0), "light_emission": \(emission), \
        "emissive_rendering": false, "dynamic_shape": false}
        """
      }
      let manifest = """
        {"world": "world", "branch": "main", "box": [0, 0, 0, 15, 15, 15],
         "captured_at": "2026-01-01T00:00:00Z", "minecraft_version": "26.4.1",
         "sections": [{"at": [0, 0, 0], "hash": "\(hash)"}],
         "states": {"minecraft:air": \(state(solid: false, emission: 0)),
                    "rpg:lamp": \(state(solid: true, emission: emission))},
         "looks": {"rpg:lamp": "\(look)"}}
        """
      let url = folder.appendingPathComponent("lamp.json")
      try Data(manifest.utf8).write(to: url)
      return try store.record(try CaptureManifest.read(url), name: "lamp", path: url.path)
    }
    let lamp = try record("minecraft:glowstone", emission: 15)
    let stone = try record("minecraft:stone", emission: 0)

    func name(_ record: SnapshotRecord) -> String {
      record.domain.states[Int(record.state(2, 2, 2))].name
    }
    XCTAssertEqual(name(lamp), "minecraft:glowstone")
    XCTAssertEqual(lamp.light(2, 2, 5) & 15, 12)
    XCTAssertEqual(name(stone), "minecraft:stone")
    XCTAssertEqual(stone.light(2, 2, 5) & 15, 0)
    // Meshes are shared between sections of the same hash.
    XCTAssertNotEqual(lamp.sections[0].blocks.hash, stone.sections[0].blocks.hash)
  }
}
