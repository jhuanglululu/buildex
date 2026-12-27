import Foundation
import simd

/// Reads captures from a section store (`<store>/<first 2 hex of hash>/<hash>`) into the records
/// the mesher draws. Each section file is read and decoded once however many captures list it,
/// and every capture goes into one palette domain where their states agree, so a section with
/// the same content and neighbours is meshed once (`MetalSnapshot.build`). Not thread-safe.
final class CaptureStore {
  let directory: URL
  let light: LightEngine
  /// The domain the captures go into; a capture whose render properties disagree with it for a
  /// state goes into one of its own.
  private let shared = PaletteDomain()
  private var files: [String: SectionFile] = [:]
  private var converted: [String: (BlockSection, BiomeSection, TileSet?)] = [:]
  private var lightHashes: [UInt8: ContentHash] = [:]

  /// The largest grid of sections a capture may have: a 400 × 384 × 400 box touches at most
  /// 26 × 25 × 26 sections.
  static let maximumGrid = (x: 26, y: 25, z: 26)

  /// Seconds the light engine took so far.
  private(set) var lightSeconds = 0.0

  init(directory: URL, light: LightEngine = ComputedLight()) {
    self.directory = directory
    self.light = light
  }

  struct Failure: LocalizedError {
    var reason: String
    var errorDescription: String? { reason }
  }

  /// How many section files have been read and decoded.
  var decodedCount: Int { files.count }

  /// The file of a hash in the store.
  func url(_ hash: String) -> URL {
    directory.appendingPathComponent(String(hash.prefix(2))).appendingPathComponent(hash)
  }

  private func bytes(_ hash: String, what: String, manifest: String) throws -> [UInt8] {
    let file = url(hash)
    guard let data = FileManager.default.contents(atPath: file.path) else {
      throw Failure(
        reason: "The \(what) \(hash) that \(manifest) lists is not in the store (\(file.path)).")
    }
    let bytes = [UInt8](data)
    guard SectionFile.hash(bytes) == hash else {
      throw Failure(reason: "The store file \(file.path) does not match its hash.")
    }
    return bytes
  }

  /// The decoded section of a hash, read once.
  func section(_ hash: String, manifest: String) throws -> SectionFile {
    if let found = files[hash] { return found }
    let bytes = try bytes(hash, what: "section", manifest: manifest)
    let file: SectionFile
    do { file = try SectionFile(decoding: bytes) } catch let error as SectionFile.Malformed {
      throw Failure(reason: "The section file \(url(hash).path) is malformed: \(error.reason).")
    }
    files[hash] = file
    return file
  }

  // The section of an entry with its custom states as what they look like, and the hash of that,
  // which is the entry's own without any. The same file can look otherwise in another capture.
  private func looking(_ hash: String, in manifest: CaptureManifest, path: String) throws
    -> (file: SectionFile, hash: String)
  {
    var file = try section(hash, manifest: path)
    guard let looks = manifest.looks, file.states.contains(where: { looks[$0] != nil }) else {
      return (file, hash)
    }
    file.states = file.states.map { looks[$0] ?? $0 }
    return (file, SectionFile.hash(try file.encoded()))
  }

  /// The capture of a manifest as a record, lit by the light engine, without what `cut` leaves
  /// out. `path` names the manifest in errors.
  func record(
    _ manifest: CaptureManifest, name: String, path: String, cut: PictureCut = .none
  ) throws -> SnapshotRecord {
    let at: [SIMD3<Int>] = manifest.sections.map { SIMD3($0.at[0], $0.at[1], $0.at[2]) }
    let low = at.dropFirst().reduce(at[0]) { simd_min($0, $1) }
    let high = at.dropFirst().reduce(at[0]) { simd_max($0, $1) }
    let dims = (x: high.x - low.x + 1, y: high.y - low.y + 1, z: high.z - low.z + 1)
    guard dims.x <= Self.maximumGrid.x, dims.y <= Self.maximumGrid.y,
      dims.z <= Self.maximumGrid.z
    else {
      throw Failure(
        reason:
          "The manifest \(path) spans \(dims.x) × \(dims.y) × \(dims.z) sections; at most \(Self.maximumGrid.x) × \(Self.maximumGrid.y) × \(Self.maximumGrid.z) can be rendered."
      )
    }
    let origin = SectionCoord(x: Int32(low.x), y: Int32(low.y), z: Int32(low.z))
    let captured = SnapshotBounds(
      minX: low.x * 16, minY: low.y * 16, minZ: low.z * 16, maxX: high.x * 16 + 15,
      maxY: high.y * 16 + 15, maxZ: high.z * 16 + 15)
    guard let box = cut.applied(to: manifest.bounds) else {
      throw Failure(reason: "--cut leaves nothing of the capture \(path).")
    }
    let core = SnapshotBounds(
      minX: max(box.minX, captured.minX), minY: max(box.minY, captured.minY),
      minZ: max(box.minZ, captured.minZ), maxX: min(box.maxX, captured.maxX),
      maxY: min(box.maxY, captured.maxY), maxZ: min(box.maxZ, captured.maxZ))
    guard core.minX <= core.maxX, core.minY <= core.maxY, core.minZ <= core.maxZ else {
      throw Failure(reason: "The box of the manifest \(path) is outside its sections.")
    }

    let files = try manifest.sections.map { try looking($0.hash, in: manifest, path: path) }
    let domain = try adopt(manifest, files: files.map(\.file))
    let uncaptured = uncapturedSection()
    var grid = [(BlockSection, BiomeSection, TileSet?)](repeating: uncaptured, count: dims.x * dims.y * dims.z)
    for (offset, section) in files.enumerated() {
      let p: SIMD3<Int> = at[offset] &- low
      let index: Int = (p.y * dims.z + p.z) * dims.x + p.x
      grid[index] = try convert(section.file, hash: section.hash, into: domain)
    }
    let input = LightInput(
      origin: origin, dims: dims, blocks: grid.map { $0.0 }, states: domain.states)
    let lit = Date()
    let lights = light.light(input)
    lightSeconds += Date().timeIntervalSince(lit)
    guard lights.count == grid.count else {
      throw Failure(reason: "The light engine lit \(lights.count) of \(grid.count) sections.")
    }
    let sections = zip(grid, lights).map { parts, light in
      SectionRef(blocks: parts.0, light: lightSection(light), biomes: parts.1, tiles: parts.2)
    }
    var entities: [RenderEntity]? = nil
    if let hash = manifest.entities {
      entities = try self.entities(hash, path: path).filter {
        // Entities outside the box are cropped with the blocks.
        let x = Int(floor($0.x))
        let y = Int(floor($0.y))
        let z = Int(floor($0.z))
        return box.contains(x: x, y: y, z: z)
      }
    }
    return SnapshotRecord(
      id: name, capturedAt: manifest.capturedAt, minecraftVersion: manifest.minecraftVersion,
      world: CaptureWorld(name: manifest.world, key: manifest.world, environment: nil),
      domain: domain, coreBounds: core, capturedBounds: captured, tick: 0,
      timeOfDay: CaptureStore.noon, origin: origin, dims: dims, sections: sections,
      entities: entities)
  }

  /// The time of day pictures are lit at.
  static let noon: Int64 = 6000

  // The domain the manifest's states and biomes go into: the shared one, unless a state's
  // render properties there differ from the manifest's.
  private func adopt(_ manifest: CaptureManifest, files: [SectionFile]) throws -> PaletteDomain {
    let looking = manifest.states.map { (manifest.looks?[$0.key] ?? $0.key, $0.value) }
    let states = Dictionary(looking, uniquingKeysWith: { first, _ in first })
    let listed = states.keys.sorted()
    let properties = listed.map { states[$0]!.light }
    var named = Set<String>()
    var biomes: [String] = []
    var seenBiomes = Set<String>()
    for file in files {
      named.formUnion(file.states)
      for biome in file.biomes where seenBiomes.insert(biome).inserted { biomes.append(biome) }
    }
    let unlisted = named.subtracting(listed).sorted()
    for domain in [shared, PaletteDomain()] {
      do {
        _ = try domain.adopt(
          [(names: listed, light: properties)], extra: unlisted, biomes: [biomes])
        return domain
      } catch PaletteDomain.Refusal.otherLight {
        continue
      } catch {
        throw SnapshotFailure.tooLarge
      }
    }
    throw SnapshotFailure.invalidData
  }

  private func convert(_ file: SectionFile, hash: String, into domain: PaletteDomain) throws
    -> (BlockSection, BiomeSection, TileSet?)
  {
    let key = domain.identity.uuidString + hash
    if let found = converted[key] { return found }
    let content = ContentHash(hex: hash)!
    let states = try file.states.map { try domain.index(of: $0) }
    let entries = domain.states
    let notAir = states.map {
      !entries[Int($0)].isAir && entries[Int($0)].name != PaletteDomain.uncaptured
    }
    let blocks: BlockSection
    if let cells = file.cells {
      let nonAir = cells.reduce(0) { $0 + (notAir[Int($1)] ? 1 : 0) }
      if states.count <= 256 {
        blocks = BlockSection(
          hash: content, storage: .byte(palette: states, indices: cells.map { UInt8($0) }),
          nonAirCount: nonAir)
      } else {
        blocks = BlockSection(
          hash: content, storage: .wide(cells.map { states[Int($0)] }), nonAirCount: nonAir)
      }
    } else {
      blocks = BlockSection(
        hash: content, storage: .uniform(states[0]), nonAirCount: notAir[0] ? 4096 : 0)
    }
    let biomeNames = domain.biomes
    var biomeIndex: [String: UInt16] = [:]
    for (index, name) in biomeNames.enumerated() { biomeIndex[name] = UInt16(index) }
    let biomeValues = file.biomes.map { biomeIndex[$0] ?? 0 }
    let biomes = BiomeSection(
      hash: content,
      storage: file.quarts.map { .quarts($0.map { biomeValues[Int($0)] }) }
        ?? .uniform(biomeValues[0]))
    var tiles: TileSet? = nil
    if !file.blockEntities.isEmpty {
      let records = file.blockEntities.keys.sorted().map { cell -> TileRecord in
        let data = file.blockEntities[cell]!
        return TileRecord(
          index: UInt16(cell), state: blocks[cell], clientSnbt: data.clientSnbt,
          powered: data.powered, animation: data.animation, shelfItems: data.shelfItems)
      }
      tiles = TileSet(hash: content, tiles: records)
    }
    let made = (blocks, biomes, tiles)
    converted[key] = made
    return made
  }

  // A section position the manifest does not list: no blocks, nothing drawn.
  private func uncapturedSection() -> (BlockSection, BiomeSection, TileSet?) {
    let none = ContentHash(high: 0, low: 0)
    return (
      BlockSection(hash: none, storage: .uniform(0), nonAirCount: 0),
      BiomeSection(hash: none, storage: .uniform(0)), nil
    )
  }

  private func lightSection(_ light: SectionLight) -> LightSection {
    switch light {
    case .uniform(let value):
      if let hash = lightHashes[value] {
        return LightSection(hash: hash, storage: .uniform(value))
      }
      let cells = [UInt8](repeating: value, count: 4096)
      let hash = lightHash(cells)
      lightHashes[value] = hash
      return LightSection(hash: hash, storage: .uniform(value))
    case .cells(let cells):
      precondition(cells.count == 4096, "a section's light has 4096 cells")
      return LightSection(hash: lightHash(cells), storage: .dense(cells))
    }
  }

  private func lightHash(_ cells: [UInt8]) -> ContentHash {
    var bytes: [UInt8] = []
    cells.withUnsafeBufferPointer { CanonicalBytes.light($0, into: &bytes) }
    return ContentHash(of: bytes)
  }

  /// The entity records stored under a hash.
  private func entities(_ hash: String, path: String) throws -> [RenderEntity] {
    let bytes = try bytes(hash, what: "entities", manifest: path)
    let entities: [RenderEntity]
    do { entities = try JSONDecoder().decode([RenderEntity].self, from: Data(bytes)) } catch {
      throw Failure(reason: "The entities \(hash) of \(path) are not a JSON array of entities: \(error).")
    }
    for entity in entities {
      do { try entity.validate() } catch {
        throw Failure(reason: "The entity \(entity.id) of \(path) is invalid.")
      }
    }
    return entities
  }
}
