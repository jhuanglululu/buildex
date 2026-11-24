import XCTest

@testable import BuildexRender

final class SectionFileTests: XCTestCase {
  // A section with two states, two biomes and one block entity, written byte by byte as the
  // section format defines it.
  func testDecodesAHandBuiltSection() throws {
    var bytes = Array("BXS1".utf8)
    func u16(_ value: Int) { bytes += [UInt8(value & 255), UInt8(value >> 8)] }
    func name(_ text: String) {
      u16(text.utf8.count)
      bytes += Array(text.utf8)
    }
    u16(2)
    name("minecraft:air")
    name("minecraft:oak_stairs[facing=east,half=bottom,shape=straight,waterlogged=false]")
    // Stairs at cell 0 (0, 0, 0) and cell 4095 (15, 15, 15); air elsewhere.
    for cell in 0..<4096 { u16(cell == 0 || cell == 4095 ? 1 : 0) }
    u16(2)
    name("minecraft:plains")
    name("minecraft:desert")
    // Desert in the last quart only.
    for quart in 0..<64 { u16(quart == 63 ? 1 : 0) }
    let json = Array(#"{"4095":{"clientSnbt":"{}","powered":true}}"#.utf8)
    bytes += [UInt8(json.count), 0, 0, 0] + json

    let section = try SectionFile(decoding: bytes)

    XCTAssertEqual(section.states.count, 2)
    XCTAssertEqual(section.state(at: 0), 1)
    XCTAssertEqual(section.state(at: 1), 0)
    XCTAssertEqual(section.state(at: 4095), 1)
    XCTAssertEqual(section.biomes, ["minecraft:plains", "minecraft:desert"])
    XCTAssertEqual(section.biome(atQuart: 0), 0)
    XCTAssertEqual(section.biome(atQuart: 63), 1)
    XCTAssertEqual(Array(section.blockEntities.keys), [4095])
    XCTAssertEqual(section.blockEntities[4095]?.clientSnbt, "{}")
    XCTAssertEqual(section.blockEntities[4095]?.powered, true)
    // Computed independently with Python's hashlib: sha256(bytes).hexdigest()[:32].
    XCTAssertEqual(SectionFile.hash(bytes), "b4b70407cfd4a573ba8a1d0acddb0ff5")
  }
}
