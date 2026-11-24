import CryptoKit
import Foundation
import Synchronization

// The section store: world data cut into 16³ sections on the world grid, each kind (blocks,
// light, biomes, block entities) content-addressed by a hash of a canonical byte form, so a
// section with the same content is held once however many snapshots use it. Sections hold
// indices into a palette domain: one palette of block states and one of biomes per world.

/// A section's position: the block position divided by 16, rounded down.
struct SectionCoord: Hashable, Sendable {
  var x: Int32, y: Int32, z: Int32

  init(x: Int32, y: Int32, z: Int32) {
    self.x = x
    self.y = y
    self.z = z
  }

  /// The section holding the block at (x, y, z).
  init(blockX x: Int, y: Int, z: Int) {
    self.init(x: Int32(x >> 4), y: Int32(y >> 4), z: Int32(z >> 4))
  }
}

/// The first 128 bits of SHA-256 over a section's canonical bytes.
struct ContentHash: Hashable, Sendable, CustomStringConvertible {
  let high: UInt64
  let low: UInt64

  init(high: UInt64, low: UInt64) {
    self.high = high
    self.low = low
  }

  init<Bytes: DataProtocol>(of bytes: Bytes) {
    self.init(digest: SHA256.hash(data: bytes))
  }

  init(digest: SHA256.Digest) {
    var high: UInt64 = 0
    var low: UInt64 = 0
    for (offset, byte) in digest.prefix(16).enumerated() {
      if offset < 8 {
        high = high << 8 | UInt64(byte)
      } else {
        low = low << 8 | UInt64(byte)
      }
    }
    self.init(high: high, low: low)
  }

  /// The hash written as 32 lowercase hexadecimal digits, as `description` writes it; nil for
  /// anything else.
  init?(hex: String) {
    let digits = Array(hex.utf8)
    guard digits.count == 32 else { return nil }
    var words: [UInt64] = [0, 0]
    for (offset, digit) in digits.enumerated() {
      let value: UInt8
      switch digit {
      case UInt8(ascii: "0")...UInt8(ascii: "9"): value = digit - UInt8(ascii: "0")
      case UInt8(ascii: "a")...UInt8(ascii: "f"): value = digit - UInt8(ascii: "a") + 10
      default: return nil
      }
      words[offset / 16] = words[offset / 16] << 4 | UInt64(value)
    }
    self.init(high: words[0], low: words[1])
  }

  /// The 16 bytes, most significant first, as SHA-256 produced them.
  var bytes: [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: high >> (56 - 8 * $0)) }
      + (0..<8).map { UInt8(truncatingIfNeeded: low >> (56 - 8 * $0)) }
  }

  var description: String {
    let digits = Array("0123456789abcdef".utf8)
    let bytes = self.bytes
    var text = [UInt8]()
    text.reserveCapacity(bytes.count * 2)
    for byte in bytes {
      text.append(digits[Int(byte >> 4)])
      text.append(digits[Int(byte & 15)])
    }
    return String(decoding: text, as: UTF8.self)
  }
}

/// A content hash taken over bytes given in parts.
struct ContentHasher {
  private var sha = SHA256()
  mutating func update(_ bytes: [UInt8]) { sha.update(data: bytes) }
  func finish() -> ContentHash { ContentHash(digest: sha.finalize()) }
}

/// The canonical byte forms that section hashes are taken over. The plugin builds the same
/// bytes for blocks, light and quart biomes, so a hash means the same content on both sides.
enum CanonicalBytes {
  static let cells = 4096
  static let quarts = 64

  /// `bxb1`, the local palette (count, then each name as a length and its UTF-8 bytes, in order
  /// of first occurrence in cell order), then 4096 local indices. All UInt16 little-endian.
  static func blocks(
    _ cells: UnsafeBufferPointer<UInt16>, names: [[UInt8]], into bytes: inout [UInt8]
  ) {
    bytes.removeAll(keepingCapacity: true)
    bytes += Array("bxb1".utf8)
    palette(cells, names: names, into: &bytes)
  }

  /// `bxl1`, then 4096 bytes of sky light × 16 + block light.
  static func light(_ cells: UnsafeBufferPointer<UInt8>, into bytes: inout [UInt8]) {
    bytes.removeAll(keepingCapacity: true)
    bytes += Array("bxl1".utf8)
    bytes += cells
  }

  /// `bxm1`, the local palette of biome names, then 64 local indices of the quarts (4×4×4 cells
  /// each, index qy × 16 + qz × 4 + qx).
  static func quartBiomes(
    _ quarts: UnsafeBufferPointer<UInt16>, names: [[UInt8]], into bytes: inout [UInt8]
  ) {
    bytes.removeAll(keepingCapacity: true)
    bytes += Array("bxm1".utf8)
    palette(quarts, names: names, into: &bytes)
  }

  /// `bxm2`, the local palette of biome names, then 4096 local indices: the app's own form for
  /// biomes that are not uniform within a quart (older captures and test data). Never sent.
  static func cellBiomes(
    _ cells: UnsafeBufferPointer<UInt16>, names: [[UInt8]], into bytes: inout [UInt8]
  ) {
    bytes.removeAll(keepingCapacity: true)
    bytes += Array("bxm2".utf8)
    palette(cells, names: names, into: &bytes)
  }

  private static func palette(
    _ values: UnsafeBufferPointer<UInt16>, names: [[UInt8]], into bytes: inout [UInt8]
  ) {
    var local: [UInt16: UInt16] = [:]
    var order: [UInt16] = []
    var indices = [UInt16](repeating: 0, count: values.count)
    for (offset, value) in values.enumerated() {
      if let found = local[value] {
        indices[offset] = found
      } else {
        let next = UInt16(order.count)
        local[value] = next
        order.append(value)
        indices[offset] = next
      }
    }
    append(UInt16(order.count), to: &bytes)
    for value in order {
      let name = names[Int(value)]
      append(UInt16(name.count), to: &bytes)
      bytes += name
    }
    for index in indices { append(index, to: &bytes) }
  }

  private static func append(_ value: UInt16, to bytes: inout [UInt8]) {
    bytes.append(UInt8(truncatingIfNeeded: value))
    bytes.append(UInt8(truncatingIfNeeded: value >> 8))
  }
}

/// The block states of one section, as indices into its domain's palette, in cell order
/// y × 256 + z × 16 + x.
final class BlockSection: @unchecked Sendable {
  enum Storage {
    case uniform(UInt16)
    case byte(palette: [UInt16], indices: [UInt8])
    case wide([UInt16])
  }
  let hash: ContentHash
  /// Cells that are neither air nor outside the capture.
  let nonAirCount: Int
  // The storage, flat: a cell read is then a load or two, with no copy of an array.
  private let form: UInt8
  private let value: UInt16
  private let palette: [UInt16]
  private let indices: [UInt8]
  private let values: [UInt16]

  init(hash: ContentHash, storage: Storage, nonAirCount: Int) {
    self.hash = hash
    self.nonAirCount = nonAirCount
    switch storage {
    case .uniform(let value):
      (form, self.value, palette, indices, values) = (0, value, [], [], [])
    case .byte(let palette, let indices):
      (form, value, self.palette, self.indices, values) = (1, 0, palette, indices, [])
    case .wide(let values):
      (form, value, palette, indices, self.values) = (2, 0, [], [], values)
    }
  }

  var storage: Storage {
    switch form {
    case 0: return .uniform(value)
    case 1: return .byte(palette: palette, indices: indices)
    default: return .wide(values)
    }
  }

  @inline(__always) subscript(index: Int) -> UInt16 {
    switch form {
    case 0: return value
    case 1: return palette[Int(indices[index])]
    default: return values[index]
    }
  }

  var uniform: UInt16? { form == 0 ? value : nil }

  /// The domain indices present, each once.
  var states: [UInt16] {
    switch storage {
    case .uniform(let value): return [value]
    case .byte(let palette, _): return palette
    case .wide(let values): return Array(Set(values))
    }
  }

  var byteCount: Int {
    switch storage {
    case .uniform: return 64
    case .byte(let palette, _): return 64 + palette.count * 2 + 4096
    case .wide: return 64 + 8192
    }
  }
}

/// The light of one section: sky light × 16 + block light per cell. Cells outside the capture
/// are 0.
final class LightSection: @unchecked Sendable {
  enum Storage {
    case uniform(UInt8)
    case dense([UInt8])
  }
  let hash: ContentHash
  private let value: UInt8
  private let values: [UInt8]

  init(hash: ContentHash, storage: Storage) {
    self.hash = hash
    switch storage {
    case .uniform(let value): (self.value, values) = (value, [])
    case .dense(let values): (value, self.values) = (0, values)
    }
  }

  var storage: Storage { values.isEmpty ? .uniform(value) : .dense(values) }

  @inline(__always) subscript(index: Int) -> UInt8 {
    values.isEmpty ? value : values[index]
  }

  var byteCount: Int {
    if case .dense = storage { return 64 + 4096 }
    return 64
  }
}

/// The biomes of one section, as indices into its domain's biome palette: one per quart when
/// every quart is uniform, as the plugin samples them, else one per cell.
final class BiomeSection: @unchecked Sendable {
  enum Storage {
    case uniform(UInt16)
    case quarts([UInt16])
    case dense([UInt16])
  }
  let hash: ContentHash
  private let form: UInt8
  private let value: UInt16
  private let values: [UInt16]

  init(hash: ContentHash, storage: Storage) {
    self.hash = hash
    switch storage {
    case .uniform(let value): (form, self.value, values) = (0, value, [])
    case .quarts(let values): (form, value, self.values) = (1, 0, values)
    case .dense(let values): (form, value, self.values) = (2, 0, values)
    }
  }

  var storage: Storage {
    switch form {
    case 0: return .uniform(value)
    case 1: return .quarts(values)
    default: return .dense(values)
    }
  }

  @inline(__always) subscript(index: Int) -> UInt16 {
    switch form {
    case 0: return value
    case 1: return values[(index >> 10) << 4 | ((index >> 6) & 3) << 2 | (index & 15) >> 2]
    default: return values[index]
    }
  }

  var byteCount: Int {
    switch storage {
    case .uniform: return 64
    case .quarts: return 64 + 128
    case .dense: return 64 + 8192
    }
  }
}

/// One block entity of a section: its cell, its state, and what the plugin sent about it.
struct TileRecord: Codable, Sendable {
  var index: UInt16
  var state: UInt16
  var clientSnbt: String
  var powered: Bool?
  var animation: SnapshotTile.Animation?
  var shelfItems: [String: RenderEntity.ItemAppearance]?
}

/// The block entities of one section, by cell. Its hash is the app's own: SHA-256 over the
/// records as JSON with sorted keys.
final class TileSet: @unchecked Sendable {
  let hash: ContentHash
  let tiles: [TileRecord]

  init(hash: ContentHash, tiles: [TileRecord]) {
    self.hash = hash
    self.tiles = tiles
  }

  var byteCount: Int {
    64 + tiles.reduce(0) { $0 + 64 + $1.clientSnbt.utf8.count }
  }
}

/// Everything stored for one section.
struct SectionRef: @unchecked Sendable {
  var blocks: BlockSection
  var light: LightSection
  var biomes: BiomeSection
  var tiles: TileSet?
}

/// One palette of block states and one of biomes for a world, with the sections stored in it,
/// held weakly for deduplication. The palettes only grow. Index 0 of each is
/// `buildex:uncaptured`, the cells outside a capture; index 1 of the states is `minecraft:air`.
final class PaletteDomain: @unchecked Sendable {
  /// A world on a server, at one Minecraft version: captures of it share one domain.
  struct Key: Hashable, Sendable {
    var profile: UUID?
    var worldName: String
    var worldID: String
    var minecraftVersion: String
  }

  struct StateEntry: Sendable {
    let name: String
    let blockType: String
    let properties: [String: String]
    /// What the server sent about the state's light, or nil when it sent nothing.
    let light: SnapshotLightProperties?
    let isAir: Bool
    /// What the server counts as an opaque cell: it hides its neighbours' faces.
    let opaque: Bool
  }

  static let uncaptured = "buildex:uncaptured"
  static let airNames: Set<String> = ["minecraft:air", "minecraft:cave_air", "minecraft:void_air"]
  /// What one domain can hold. Vanilla 26.2 has about 30,000 block states, whose names take
  /// about 2.4 MB, and 66 biomes; the limits leave room for modded servers. Block states are
  /// also limited by their 16-bit indices.
  static let stateCapacity = 65_534
  static let stateNameCapacity = 16 * 1_048_576
  static let biomeCapacity = 4_096
  static let biomeNameCapacity = 1_048_576

  let key: Key?
  // Tells apart domains of their own, which have no key, in mesh keys.
  let identity = UUID()
  private let lock = NSLock()
  private var stateList: [StateEntry] = []
  private var stateIndex: [String: UInt16] = [:]
  private var stateNameBytes: [[UInt8]] = []
  private var stateNameTotal = 0
  private var biomeNameTotal = 0
  // Reserved entries whose light properties the first capture to name them gives: air.
  private var unsettled: Set<UInt16> = [1]
  private var biomeList: [String] = []
  private var biomeIndex: [String: UInt16] = [:]
  private var biomeNameBytes: [[UInt8]] = []
  private var biomeColorCache: [BiomeColors] = []
  private var uniformBlockHashes: [UInt16: ContentHash] = [:]
  private var uniformBiomeHashes: [UInt16: ContentHash] = [:]
  private var uniformLightHashes: [UInt8: ContentHash] = [:]
  // Names a capture still being read has added (or, for a reserved entry, settled), with the
  // captures still reading that use them; and names no capture holds that could not be taken
  // back yet because a later name follows them.
  private var provisionalStates: [UInt16: Set<ObjectIdentifier>] = [:]
  private var provisionalBiomes: [UInt16: Set<ObjectIdentifier>] = [:]
  private var abandonedStates: Set<UInt16> = []
  private var abandonedBiomes: Set<UInt16> = []
  // Captures still reading that another capture's light properties displaced: they cannot be
  // kept in this domain.
  private var displaced: Set<ObjectIdentifier> = []

  fileprivate final class Weak<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value) { self.value = value }
  }
  private struct Table<Value: AnyObject> {
    var entries: [ContentHash: Weak<Value>] = [:]
    var pruneAt = 1024

    func find(_ hash: ContentHash) -> Value? { entries[hash]?.value }

    // Stores `made` under its hash, or returns what another thread stored first.
    mutating func insert(_ hash: ContentHash, _ made: Value) -> Value {
      if let found = entries[hash]?.value { return found }
      entries[hash] = Weak(made)
      if entries.count >= pruneAt {
        entries = entries.filter { $0.value.value != nil }
        pruneAt = max(1024, entries.count * 2)
      }
      return made
    }

    var live: Int { entries.values.reduce(0) { $0 + ($1.value == nil ? 0 : 1) } }
  }
  // The newest content stored at each section position, while a snapshot holds it (§9 of the
  // design: what the app lists in `have`).
  private final class Latest {
    weak var blocks: BlockSection?
    weak var light: LightSection?
    weak var biomes: BiomeSection?
    init(_ section: SectionRef) {
      blocks = section.blocks
      light = section.light
      biomes = section.biomes
    }
  }
  private var latestTable: [SectionCoord: Latest] = [:]
  private var latestPruneAt = 4096
  private var blockTable = Table<BlockSection>()
  private var lightTable = Table<LightSection>()
  private var biomeTable = Table<BiomeSection>()
  private var tileTable = Table<TileSet>()

  /// A domain for `key`, or with no key one of its own that nothing else shares.
  init(key: Key? = nil) {
    self.key = key
    addStatesLocked([(Self.uncaptured, nil), ("minecraft:air", nil)])
    addBiomesLocked([Self.uncaptured])
  }

  // MARK: Domains shared by world

  private static let shared = Mutex<[Key: Weak<PaletteDomain>]>([:])

  /// The one domain of a world at a version, while anything holds it: the snapshots stored in
  /// it hold it, so a world no snapshot of the app holds keeps nothing.
  static func shared(_ key: Key) -> PaletteDomain {
    shared.withLock { domains in
      if let found = domains[key]?.value { return found }
      domains = domains.filter { $0.value.value != nil }
      let made = PaletteDomain(key: key)
      domains[key] = Weak(made)
      return made
    }
  }

  /// The keys of the shared domains alive now.
  static var sharedKeys: [Key] {
    shared.withLock { domains in domains.filter { $0.value.value != nil }.map(\.key) }
  }

  // MARK: Palettes

  var states: [StateEntry] { lock.withLock { stateList } }
  var stateNames: [[UInt8]] { lock.withLock { stateNameBytes } }
  var biomes: [String] { lock.withLock { biomeList } }
  var biomeNames: [[UInt8]] { lock.withLock { biomeNameBytes } }

  /// The domain index of a state the domain has.
  func index(of name: String) throws -> UInt16 {
    guard let found = lock.withLock({ stateIndex[name] }) else { throw SnapshotFailure.invalidData }
    return found
  }

  func state(_ index: UInt16) -> StateEntry { lock.withLock { stateList[Int(index)] } }
  func biome(_ index: UInt16) -> String { lock.withLock { biomeList[Int(index)] } }

  /// What a capture's names are in a domain: the index of each state of each chunk palette,
  /// and of each biome of each biome palette.
  struct Adoption {
    var states: [[UInt16]]
    var biomes: [[UInt16]]
  }

  /// One capture being read into the domain a part at a time. What its adoptions add stays
  /// provisional until `finish(_:keep:)`: kept, it is the domain's like any name; let go, the
  /// names no other capture has used since are taken back, so a refused or broken capture
  /// leaves nothing behind.
  final class Staging: @unchecked Sendable {
    // The names this capture has adopted, read and written under the domain's lock: within one
    // capture the first light properties given for a name hold, batch after batch.
    fileprivate var names = Set<String>()
  }

  enum Refusal: Error {
    /// A state the domain has came with other light properties.
    case otherLight
    /// The domain cannot take the names the capture adds.
    case full
  }

  /// Takes a capture's palettes, appending the states and biomes the domain does not have, all
  /// or nothing. Within one capture the first light properties given for a name hold; `extra`
  /// are states named outside the palettes (block entities'), with none. With `staging`, what
  /// this adds is provisional until the staging finishes; without, it is kept, and so is any
  /// provisional name it uses. A name only captures still reading (or none) hold takes the light
  /// properties this capture gives; the captures that gave others are displaced and cannot be
  /// kept here, so a capture that fails, or races another, never decides a name's light.
  func adopt(
    _ palettes: [(names: [String], light: [SnapshotLightProperties]?)],
    extra: [String] = [], biomes biomePalettes: [[String]] = [], staging: Staging? = nil
  ) throws -> Adoption {
    try lock.withLock {
      let owner = staging.map(ObjectIdentifier.init)
      if let owner, displaced.contains(owner) { throw Refusal.otherLight }
      var first: [String: SnapshotLightProperties?] = [:]
      var added: [(String, SnapshotLightProperties?)] = []
      var used: [UInt16] = []
      var relit: [(UInt16, SnapshotLightProperties?)] = []
      for (names, light) in palettes.map({ ($0.names, $0.light) }) + [(extra, nil)] {
        for (offset, name) in names.enumerated() where first[name] == nil {
          let given = light?[offset]
          first[name] = .some(given)
          if let known = stateIndex[name] {
            used.append(known)
            if staging?.names.contains(name) == true || stateList[Int(known)].light == given
              || unsettled.contains(known)
            {
              continue
            }
            // Held by no kept capture: this capture's light properties replace the others.
            guard abandonedStates.contains(known) || provisionalStates[known] != nil else {
              throw Refusal.otherLight
            }
            relit.append((known, given))
          } else {
            added.append((name, given))
          }
        }
      }
      var newBiomes: [String] = []
      var usedBiomes: [UInt16] = []
      var seen = Set<String>()
      for name in biomePalettes.joined() where seen.insert(name).inserted {
        if let known = biomeIndex[name] { usedBiomes.append(known) } else { newBiomes.append(name) }
      }
      guard stateList.count + added.count <= Self.stateCapacity,
        stateNameTotal + added.reduce(0, { $0 + $1.0.utf8.count }) <= Self.stateNameCapacity,
        biomeList.count + newBiomes.count <= Self.biomeCapacity,
        biomeNameTotal + newBiomes.reduce(0, { $0 + $1.utf8.count }) <= Self.biomeNameCapacity
      else { throw Refusal.full }
      for (index, light) in relit {
        stateList[Int(index)] = Self.entry(stateList[Int(index)].name, light)
        for other in provisionalStates[index] ?? [] where other != owner { displaced.insert(other) }
        // Now this capture's alone (kept at once without a staging).
        provisionalStates[index] = owner.map { [$0] }
        abandonedStates.remove(index)
      }
      staging?.names.formUnion(first.keys)
      // Names already there: a provisional or abandoned one is now this capture's too.
      Self.use(used, by: owner, provisional: &provisionalStates, abandoned: &abandonedStates)
      Self.use(usedBiomes, by: owner, provisional: &provisionalBiomes, abandoned: &abandonedBiomes)
      for index in unsettled {
        let name = stateList[Int(index)].name
        guard let light = first[name] else { continue }
        stateList[Int(index)] = Self.entry(name, light)
        unsettled.remove(index)
        if let owner { provisionalStates[index] = [owner] }
      }
      if let owner {
        for offset in 0..<added.count {
          provisionalStates[UInt16(stateList.count + offset)] = [owner]
        }
        for offset in 0..<newBiomes.count {
          provisionalBiomes[UInt16(biomeList.count + offset)] = [owner]
        }
      }
      addStatesLocked(added)
      addBiomesLocked(newBiomes)
      return Adoption(
        states: palettes.map { palette in palette.names.map { stateIndex[$0]! } },
        biomes: biomePalettes.map { palette in palette.map { biomeIndex[$0]! } })
    }
  }

  private static func use(
    _ indices: [UInt16], by owner: ObjectIdentifier?,
    provisional: inout [UInt16: Set<ObjectIdentifier>], abandoned: inout Set<UInt16>
  ) {
    guard !provisional.isEmpty || !abandoned.isEmpty else { return }
    for index in indices {
      let wasAbandoned = abandoned.remove(index) != nil
      guard wasAbandoned || provisional[index] != nil else { continue }
      if let owner {
        provisional[index, default: []].insert(owner)
      } else {
        provisional[index] = nil
      }
    }
  }

  /// Ends a staging: `keep` makes what it adopted the domain's; otherwise the names only it
  /// used are taken back. A reserved entry it settled is unsettled again; the others go once
  /// no kept name follows them (until then they stay, unused, and a later capture may use them).
  /// Returns whether it was kept: a displaced capture is let go even when `keep` is asked.
  @discardableResult
  func finish(_ staging: Staging, keep asked: Bool) -> Bool {
    let owner = ObjectIdentifier(staging)
    return lock.withLock {
      let keep = asked && displaced.remove(owner) == nil
      displaced.remove(owner)
      for (index, var owners) in provisionalStates where owners.contains(owner) {
        owners.remove(owner)
        if keep {
          provisionalStates[index] = nil
        } else if owners.isEmpty {
          provisionalStates[index] = nil
          if index < 2 {
            let name = stateList[Int(index)].name
            stateList[Int(index)] = Self.entry(name, nil)
            unsettled.insert(index)
          } else {
            abandonedStates.insert(index)
          }
        } else {
          provisionalStates[index] = owners
        }
      }
      for (index, var owners) in provisionalBiomes where owners.contains(owner) {
        owners.remove(owner)
        if keep {
          provisionalBiomes[index] = nil
        } else if owners.isEmpty {
          provisionalBiomes[index] = nil
          abandonedBiomes.insert(index)
        } else {
          provisionalBiomes[index] = owners
        }
      }
      while let last = stateList.indices.last.map(UInt16.init), abandonedStates.contains(last) {
        abandonedStates.remove(last)
        let name = stateList.removeLast().name
        stateIndex[name] = nil
        stateNameBytes.removeLast()
        stateNameTotal -= name.utf8.count
        uniformBlockHashes[last] = nil
      }
      while let last = biomeList.indices.last.map(UInt16.init), abandonedBiomes.contains(last) {
        abandonedBiomes.remove(last)
        let name = biomeList.removeLast()
        biomeIndex[name] = nil
        biomeNameBytes.removeLast()
        biomeNameTotal -= name.utf8.count
        uniformBiomeHashes[last] = nil
      }
      if biomeColorCache.count > biomeList.count {
        biomeColorCache.removeLast(biomeColorCache.count - biomeList.count)
      }
      return keep
    }
  }

  private func addStatesLocked(_ entries: [(String, SnapshotLightProperties?)]) {
    for (name, light) in entries where stateIndex[name] == nil {
      stateIndex[name] = UInt16(stateList.count)
      stateNameBytes.append(Array(name.utf8))
      stateNameTotal += name.utf8.count
      stateList.append(Self.entry(name, light))
    }
  }

  private static func entry(_ name: String, _ light: SnapshotLightProperties?) -> StateEntry {
    let block = Block(x: 0, y: 0, z: 0, material: "stone", rawState: name)
    return StateEntry(
      name: name, blockType: block.blockType, properties: block.blockState, light: light,
      isAir: airNames.contains(name),
      opaque: light?.solidRender == true && light?.collisionFull == true
        && light?.dynamicShape == false)
  }

  private func addBiomesLocked(_ names: [String]) {
    for name in names where biomeIndex[name] == nil {
      biomeIndex[name] = UInt16(biomeList.count)
      biomeNameBytes.append(Array(name.utf8))
      biomeNameTotal += name.utf8.count
      biomeList.append(name)
    }
  }

  /// The colours of every biome of the domain, by index; a biome without a definition in the
  /// assets gets the plains colours.
  func biomeColors(assets: VanillaAssets) throws -> [BiomeColors] {
    let names = biomes
    let known = lock.withLock { biomeColorCache }
    guard known.count < names.count else { return known }
    let fallback = try BiomeColors.load("minecraft:plains", assets: assets)
    let added = names[known.count...].map {
      $0 == Self.uncaptured ? fallback : (try? BiomeColors.load($0, assets: assets)) ?? fallback
    }
    let colors: [BiomeColors]? = lock.withLock {
      if biomeColorCache.count == known.count {
        // A failed capture's biomes may have been taken back meanwhile: then read again.
        guard biomeList.count >= names.count,
          biomeList[known.count..<names.count].elementsEqual(names[known.count...])
        else { return nil }
        biomeColorCache += added
      }
      return biomeColorCache
    }
    return try colors ?? biomeColors(assets: assets)
  }

  // MARK: Sections

  /// The stored section with this content, or `make`'s, stored. `make` runs outside the lock;
  /// when two threads make the same content, the one stored first is kept.
  func intern(block hash: ContentHash, _ make: () -> BlockSection) -> BlockSection {
    if let found = lock.withLock({ blockTable.find(hash) }) { return found }
    let made = make()
    return lock.withLock { blockTable.insert(hash, made) }
  }
  func intern(light hash: ContentHash, _ make: () -> LightSection) -> LightSection {
    if let found = lock.withLock({ lightTable.find(hash) }) { return found }
    let made = make()
    return lock.withLock { lightTable.insert(hash, made) }
  }
  func intern(biomes hash: ContentHash, _ make: () -> BiomeSection) -> BiomeSection {
    if let found = lock.withLock({ biomeTable.find(hash) }) { return found }
    let made = make()
    return lock.withLock { biomeTable.insert(hash, made) }
  }
  func intern(tiles hash: ContentHash, _ make: () -> TileSet) -> TileSet {
    if let found = lock.withLock({ tileTable.find(hash) }) { return found }
    let made = make()
    return lock.withLock { tileTable.insert(hash, made) }
  }

  /// The hash of a section that is `value` in every cell, computed once per value.
  func uniformBlockHash(_ value: UInt16, compute: () -> ContentHash) -> ContentHash {
    if let found = lock.withLock({ uniformBlockHashes[value] }) { return found }
    let hash = compute()
    lock.withLock { uniformBlockHashes[value] = hash }
    return hash
  }
  func uniformBiomeHash(_ value: UInt16, compute: () -> ContentHash) -> ContentHash {
    if let found = lock.withLock({ uniformBiomeHashes[value] }) { return found }
    let hash = compute()
    lock.withLock { uniformBiomeHashes[value] = hash }
    return hash
  }
  func uniformLightHash(_ value: UInt8, compute: () -> ContentHash) -> ContentHash {
    if let found = lock.withLock({ uniformLightHashes[value] }) { return found }
    let hash = compute()
    lock.withLock { uniformLightHashes[value] = hash }
    return hash
  }

  // MARK: Latest content by position

  /// Makes a kept record's sections the newest content at their positions.
  func noteLatest(_ record: SnapshotRecord) {
    guard record.domain === self else { return }
    lock.withLock {
      for (offset, section) in record.sections.enumerated() {
        let base = record.position(ofSection: offset)
        latestTable[SectionCoord(blockX: base.x, y: base.y, z: base.z)] = Latest(section)
      }
      if latestTable.count >= latestPruneAt {
        latestTable = latestTable.filter {
          $0.value.blocks != nil && $0.value.light != nil && $0.value.biomes != nil
        }
        latestPruneAt = max(4096, latestTable.count * 2)
      }
    }
  }

  /// The shared domain of `key` if something holds it now; never makes one.
  static func existing(_ key: Key) -> PaletteDomain? {
    shared.withLock { $0[key]?.value }
  }

  /// Sections of each kind held by some snapshot now.
  var stored: (blocks: Int, light: Int, biomes: Int, tiles: Int) {
    lock.withLock { (blockTable.live, lightTable.live, biomeTable.live, tileTable.live) }
  }
}
