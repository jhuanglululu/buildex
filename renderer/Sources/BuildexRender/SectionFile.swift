import CryptoKit
import Foundation

/// One section file of the store: a 16³ section's block states, biomes and block-entity data.
/// All numbers are unsigned little-endian; cell order is y × 256 + z × 16 + x.
///
/// ```
/// "BXS1"
/// u16 state_count, then each state as (u16 byte length, UTF-8), in order of first occurrence
/// 4,096 × u16 state index                 omitted when state_count is 1
/// u16 biome_count, then each biome name as (u16 byte length, UTF-8)
/// 64 × u16 biome index (4×4×4 quarts)     omitted when biome_count is 1
/// u32 byte length, then UTF-8 JSON: {"<cell index>": block-entity data}   "{}" when none
/// ```
///
/// The file's name is its hash: the first 16 bytes of SHA-256 over the bytes, as 32 lower-case
/// hexadecimal digits.
public struct SectionFile: Equatable {
  /// The block states, in order of first occurrence.
  public var states: [String]
  /// The index into `states` of each of the 4096 cells; nil when there is one state.
  public var cells: [UInt16]?
  /// The biome names, in order of first occurrence.
  public var biomes: [String]
  /// The index into `biomes` of each of the 64 quarts (qy × 16 + qz × 4 + qx); nil when there is
  /// one biome.
  public var quarts: [UInt16]?
  /// The block-entity data of each cell that has any, as JSON objects.
  public var blockEntities: [Int: BlockEntityData]

  public init(
    states: [String], cells: [UInt16]?, biomes: [String], quarts: [UInt16]?,
    blockEntities: [Int: BlockEntityData] = [:]
  ) {
    self.states = states
    self.cells = cells
    self.biomes = biomes
    self.quarts = quarts
    self.blockEntities = blockEntities
  }

  /// The state index of a cell.
  public func state(at cell: Int) -> UInt16 { cells?[cell] ?? 0 }

  /// The biome index of a quart.
  public func biome(atQuart quart: Int) -> UInt16 { quarts?[quart] ?? 0 }

  /// Why bytes are not a section file: where they stop holding together.
  public struct Malformed: LocalizedError, Equatable {
    public var reason: String
    public var errorDescription: String? { "The section file is malformed: \(reason)." }
  }

  public static let magic = Array("BXS1".utf8)

  /// The section in `bytes`, every count and index checked.
  public init(decoding bytes: [UInt8]) throws {
    var reader = Reader(bytes: bytes)
    guard try reader.take(4) == Self.magic else { throw Malformed(reason: "it does not start with BXS1") }
    states = try reader.names("state")
    guard !states.isEmpty else { throw Malformed(reason: "it has no block state") }
    cells = states.count == 1 ? nil : try reader.indices(4096, below: states.count, "state")
    biomes = try reader.names("biome")
    guard !biomes.isEmpty else { throw Malformed(reason: "it has no biome") }
    quarts = biomes.count == 1 ? nil : try reader.indices(64, below: biomes.count, "biome")
    let length = Int(try reader.u32())
    let json = try reader.take(length)
    guard reader.offset == bytes.count else {
      throw Malformed(reason: "\(bytes.count - reader.offset) bytes follow the block-entity data")
    }
    guard let object = try? JSONSerialization.jsonObject(with: Data(json)) as? [String: Any]
    else { throw Malformed(reason: "the block-entity data is not a JSON object") }
    var entities: [Int: BlockEntityData] = [:]
    for (key, value) in object {
      guard let cell = Int(key), (0..<4096).contains(cell), String(cell) == key else {
        throw Malformed(reason: "the block-entity key \"\(key)\" is not a cell index")
      }
      guard let fields = value as? [String: Any] else {
        throw Malformed(reason: "the block-entity data of cell \(cell) is not an object")
      }
      entities[cell] = BlockEntityData(fields: fields)
    }
    blockEntities = entities
  }

  /// The section's bytes, as the plugin writes them: names in order of first occurrence, block
  /// entities by ascending cell.
  public func encoded() throws -> [UInt8] {
    var bytes = Self.magic
    func u16(_ value: Int) {
      bytes.append(UInt8(truncatingIfNeeded: value))
      bytes.append(UInt8(truncatingIfNeeded: value >> 8))
    }
    func palette(_ names: [String], _ values: [UInt16]?, count: Int) {
      let values = values ?? [UInt16](repeating: 0, count: count)
      var local = [Int](repeating: -1, count: names.count)
      var used: [String] = []
      for value in values where local[Int(value)] < 0 {
        local[Int(value)] = used.count
        used.append(names[Int(value)])
      }
      u16(used.count)
      for name in used {
        u16(name.utf8.count)
        bytes += Array(name.utf8)
      }
      if used.count > 1 { for value in values { u16(local[Int(value)]) } }
    }
    palette(states, cells, count: 4096)
    palette(biomes, quarts, count: 64)
    var json = "{"
    for cell in blockEntities.keys.sorted() {
      let data = try JSONSerialization.data(
        withJSONObject: blockEntities[cell]!.fields, options: [.sortedKeys])
      if json.count > 1 { json += "," }
      json += "\"\(cell)\":" + String(decoding: data, as: UTF8.self)
    }
    json += "}"
    let data = Array(json.utf8)
    for shift in [0, 8, 16, 24] { bytes.append(UInt8(truncatingIfNeeded: data.count >> shift)) }
    return bytes + data
  }

  /// The hash of section bytes, as the file is named.
  public static func hash(_ bytes: [UInt8]) -> String {
    ContentHash(of: bytes).description
  }

  private struct Reader {
    let bytes: [UInt8]
    var offset = 0

    mutating func take(_ count: Int) throws -> [UInt8] {
      guard count >= 0, bytes.count - offset >= count else {
        throw Malformed(reason: "it ends after \(bytes.count) bytes")
      }
      defer { offset += count }
      return Array(bytes[offset..<offset + count])
    }

    mutating func u16() throws -> Int {
      let two = try take(2)
      return Int(two[0]) | Int(two[1]) << 8
    }

    mutating func u32() throws -> UInt32 {
      let four = try take(4)
      return four.enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    }

    mutating func names(_ what: String) throws -> [String] {
      let count = try u16()
      var names: [String] = []
      for _ in 0..<count {
        let utf8 = try take(try u16())
        guard let name = String(bytes: utf8, encoding: .utf8), !name.isEmpty else {
          throw Malformed(reason: "a \(what) name is empty or not UTF-8")
        }
        names.append(name)
      }
      guard Set(names).count == names.count else {
        throw Malformed(reason: "a \(what) name is listed twice")
      }
      return names
    }

    mutating func indices(_ count: Int, below limit: Int, _ what: String) throws -> [UInt16] {
      var values = [UInt16](repeating: 0, count: count)
      for i in 0..<count {
        let value = try u16()
        guard value < limit else {
          throw Malformed(reason: "a \(what) index is \(value), past its \(limit) names")
        }
        values[i] = UInt16(value)
      }
      return values
    }
  }
}

/// The block-entity data of one cell: a JSON object with the old plugin's capture field names
/// (`clientSnbt`, `powered`, `animation`, `shelfItems`), and for blocks a script can write, the
/// writing fields too, which the renderer does not read.
public struct BlockEntityData: Equatable {
  /// The JSON object, as `JSONSerialization` reads it.
  public var fields: [String: Any]

  public init(fields: [String: Any]) { self.fields = fields }

  public static func == (a: BlockEntityData, b: BlockEntityData) -> Bool {
    NSDictionary(dictionary: a.fields).isEqual(to: b.fields)
  }

  /// The client's block-entity SNBT; "{}" when the data has none.
  var clientSnbt: String { fields["clientSnbt"] as? String ?? "{}" }
  var powered: Bool? { fields["powered"] as? Bool }

  /// The animation and shelf items, decoded as the old capture format decoded them; nil when
  /// absent or not in that form.
  var animation: SnapshotTile.Animation? { decode("animation") }
  var shelfItems: [String: RenderEntity.ItemAppearance]? { decode("shelfItems") }

  private func decode<T: Decodable>(_ key: String) -> T? {
    guard let value = fields[key], !(value is NSNull),
      let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
  }
}
