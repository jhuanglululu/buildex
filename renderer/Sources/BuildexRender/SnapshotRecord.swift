import Foundation

/// The world a capture was taken in, as the sky reads it: its name, its dimension key and its
/// environment (`NORMAL`, `NETHER`, `THE_END`) when known.
struct CaptureWorld: Sendable {
  var name: String
  var key: String
  var environment: String?
}

/// One capture as the renderer holds it: its header, its sections on the world grid and its
/// entities. Immutable; the sections are shared with every other snapshot of the same domain
/// that has the same content.
final class SnapshotRecord: @unchecked Sendable {
  /// One chunk column of the capture, in the order the capture sent them, with the tick it was
  /// read at.
  struct Column: Sendable {
    var x: Int
    var z: Int
    var capturedTick: Int
  }

  let protocolVersion: Int
  let schemaVersion: Int
  let id: String
  let capturedAt: String
  let minecraftVersion: String
  let world: CaptureWorld
  let consistency: String
  let domain: PaletteDomain
  /// The requested bounds, and those plus the 2-block margin the plugin captured.
  let coreBounds: SnapshotBounds
  let capturedBounds: SnapshotBounds
  let startTick: Int
  let endTick: Int
  let timeOfDay: Int64
  let fullTime: Int64?
  let storm: Bool
  let thundering: Bool
  /// The lowest section and the number of sections along x, y and z: every section that meets
  /// `capturedBounds`, x fastest, then z, then y.
  let origin: SectionCoord
  let dims: (x: Int, y: Int, z: Int)
  let sections: [SectionRef]
  let columns: [Column]
  let entities: [RenderEntity]?
  /// Blocks in the core that are not air.
  private(set) var nonAirCount = 0
  /// This record and no other, for what is made from it as a whole (its entities and beams in
  /// the mesh cache).
  let renderIdentity = UUID()

  init(
    id: String, capturedAt: String, minecraftVersion: String, world: CaptureWorld,
    domain: PaletteDomain, coreBounds: SnapshotBounds, capturedBounds: SnapshotBounds,
    tick: Int, timeOfDay: Int64, origin: SectionCoord, dims: (x: Int, y: Int, z: Int),
    sections: [SectionRef], entities: [RenderEntity]?
  ) {
    protocolVersion = 1
    schemaVersion = 1
    self.id = id
    self.capturedAt = capturedAt
    self.minecraftVersion = minecraftVersion
    self.world = world
    consistency = "sections"
    self.domain = domain
    self.coreBounds = coreBounds
    self.capturedBounds = capturedBounds
    startTick = tick
    endTick = tick
    self.timeOfDay = timeOfDay
    fullTime = nil
    storm = false
    thundering = false
    self.origin = origin
    self.dims = dims
    self.sections = sections
    columns = []
    self.entities = entities
    nonAirCount = nonAir(in: [coreBounds])
  }

  /// The requested bounds; what readers of a capture's box use.
  var bounds: SnapshotBounds { coreBounds }

  // MARK: Cells

  /// The section at a section position, or nil outside the capture's sections.
  @inline(__always) func section(_ x: Int, _ y: Int, _ z: Int) -> SectionRef? {
    let sx = x - Int(origin.x)
    let sy = y - Int(origin.y)
    let sz = z - Int(origin.z)
    guard sx >= 0, sy >= 0, sz >= 0, sx < dims.x, sy < dims.y, sz < dims.z else { return nil }
    return sections[(sy * dims.z + sz) * dims.x + sx]
  }

  @inline(__always) static func cell(_ x: Int, _ y: Int, _ z: Int) -> Int {
    (y & 15) << 8 | (z & 15) << 4 | (x & 15)
  }

  /// The domain index of the state at a block position; 0, uncaptured, outside the capture.
  @inline(__always) func state(_ x: Int, _ y: Int, _ z: Int) -> UInt16 {
    guard let section = section(x >> 4, y >> 4, z >> 4) else { return 0 }
    return section.blocks[Self.cell(x, y, z)]
  }

  /// Sky light × 16 + block light at a block position; 0 outside the capture.
  @inline(__always) func light(_ x: Int, _ y: Int, _ z: Int) -> UInt8 {
    guard let section = section(x >> 4, y >> 4, z >> 4) else { return 0 }
    return section.light[Self.cell(x, y, z)]
  }

  /// The domain index of the biome at a block position; 0, uncaptured, outside the sections.
  /// Inside them an uncaptured cell may read its quart's biome: readers check `capturedBounds`.
  @inline(__always) func biome(_ x: Int, _ y: Int, _ z: Int) -> UInt16 {
    guard let section = section(x >> 4, y >> 4, z >> 4) else { return 0 }
    return section.biomes[Self.cell(x, y, z)]
  }

  // MARK: Reading

  /// The block entities of the capture, in section order and cell order within a section.
  var tiles: [SnapshotTile] {
    let names = domain.states
    var result: [SnapshotTile] = []
    for (offset, section) in sections.enumerated() {
      guard let set = section.tiles else { continue }
      let base = position(ofSection: offset)
      for tile in set.tiles {
        result.append(snapshotTile(tile, base: base, names: names))
      }
    }
    return result
  }

  private func snapshotTile(
    _ tile: TileRecord, base: (x: Int, y: Int, z: Int), names: [PaletteDomain.StateEntry]
  ) -> SnapshotTile {
    let index = Int(tile.index)
    return SnapshotTile(
      x: base.x + (index & 15), y: base.y + (index >> 8), z: base.z + ((index >> 4) & 15),
      state: names[Int(tile.state)].name, clientSnbt: tile.clientSnbt, powered: tile.powered,
      animation: tile.animation, shelfItems: tile.shelfItems)
  }

  /// The block entities of the section at a section position, none outside the capture.
  func tiles(inSection x: Int, _ y: Int, _ z: Int) -> [SnapshotTile] {
    let sx = x - Int(origin.x)
    let sy = y - Int(origin.y)
    let sz = z - Int(origin.z)
    guard sx >= 0, sy >= 0, sz >= 0, sx < dims.x, sy < dims.y, sz < dims.z else { return [] }
    let offset = (sy * dims.z + sz) * dims.x + sx
    guard let set = sections[offset].tiles else { return [] }
    let names = domain.states
    let base = position(ofSection: offset)
    return set.tiles.map { snapshotTile($0, base: base, names: names) }
  }

  /// The block position of a section's first cell, by its offset in `sections`.
  func position(ofSection offset: Int) -> (x: Int, y: Int, z: Int) {
    let sx = offset % dims.x
    let sz = offset / dims.x % dims.z
    let sy = offset / (dims.x * dims.z)
    return (
      (Int(origin.x) + sx) * 16, (Int(origin.y) + sy) * 16, (Int(origin.z) + sz) * 16
    )
  }

  /// The part of `box` inside the core, or nil when they do not meet.
  func clipped(_ box: SnapshotBounds, to area: SnapshotBounds) -> SnapshotBounds? {
    let part = SnapshotBounds(
      minX: max(area.minX, box.minX), minY: max(area.minY, box.minY),
      minZ: max(area.minZ, box.minZ), maxX: min(area.maxX, box.maxX),
      maxY: min(area.maxY, box.maxY), maxZ: min(area.maxZ, box.maxZ))
    return part.minX <= part.maxX && part.minY <= part.maxY && part.minZ <= part.maxZ
      ? part : nil
  }

  /// Blocks that are not air in the union of `boxes`, each block once; throws when the task
  /// that asks is cancelled.
  func nonAir(counting boxes: [SnapshotBounds]) throws -> Int {
    try nonAir(in: boxes) { try Task.checkCancellation() }
  }

  /// Blocks that are not air in the union of `boxes`, each block once.
  func nonAir(in boxes: [SnapshotBounds]) -> Int {
    nonAir(in: boxes) {}
  }

  private func nonAir(in boxes: [SnapshotBounds], check: () throws -> Void) rethrows -> Int {
    let parts = boxes.compactMap { clipped($0, to: capturedBounds) }
    guard !parts.isEmpty else { return 0 }
    let air = domain.states.map { $0.isAir || $0.name == PaletteDomain.uncaptured }
    var total = 0
    for (offset, section) in sections.enumerated() {
      try check()
      let base = position(ofSection: offset)
      let box = SnapshotBounds(
        minX: base.x, minY: base.y, minZ: base.z, maxX: base.x + 15, maxY: base.y + 15,
        maxZ: base.z + 15)
      let meeting = parts.compactMap { clipped($0, to: box) }
      guard !meeting.isEmpty else { continue }
      if meeting.contains(where: { $0 == box }) {
        total += section.blocks.nonAirCount
        continue
      }
      if let value = section.blocks.uniform, air[Int(value)] { continue }
      let blocks = section.blocks
      // Every cell of the boxes' extent within the section, counted when one box holds it.
      let minX = meeting.map(\.minX).min()!
      let maxX = meeting.map(\.maxX).max()!
      let minY = meeting.map(\.minY).min()!
      let maxY = meeting.map(\.maxY).max()!
      let minZ = meeting.map(\.minZ).min()!
      let maxZ = meeting.map(\.maxZ).max()!
      for y in minY...maxY {
        for z in minZ...maxZ {
          for x in minX...maxX
          where !air[Int(blocks[Self.cell(x, y, z)])]
            && meeting.contains(where: { $0.contains(x: x, y: y, z: z) })
          {
            total += 1
          }
        }
      }
    }
    return total
  }

  /// The non-air blocks inside `box`, in read_blocks order, with their states.
  func blocks(in box: SnapshotBounds) throws -> [Block] {
    var result: [Block] = []
    let names = domain.states
    try visitNonAir(in: box) { x, y, z, state in
      let entry = names[Int(state)]
      result.append(Block(x: x, y: y, z: z, material: entry.blockType, rawState: entry.name))
      return true
    }
    return result
  }

  /// The non-air blocks inside `box` in the order the capture sent them: its chunk columns as
  /// they came, then by y, z and x within each. The order propose_gallery_entry has always kept.
  func blocksInCaptureOrder(in box: SnapshotBounds) throws -> [Block] {
    guard let area = clipped(box, to: capturedBounds) else { return [] }
    let names = domain.states
    let air = names.map { $0.isAir || $0.name == PaletteDomain.uncaptured }
    var result: [Block] = []
    for column in columns {
      try Task.checkCancellation()
      let minX = max(area.minX, column.x * 16)
      let maxX = min(area.maxX, column.x * 16 + 15)
      let minZ = max(area.minZ, column.z * 16)
      let maxZ = min(area.maxZ, column.z * 16 + 15)
      guard minX <= maxX, minZ <= maxZ else { continue }
      for y in area.minY...area.maxY {
        guard let section = section(column.x, y >> 4, column.z) else { continue }
        if let value = section.blocks.uniform, air[Int(value)] { continue }
        for z in minZ...maxZ {
          for x in minX...maxX {
            let state = Int(section.blocks[Self.cell(x, y, z)])
            guard !air[state] else { continue }
            let entry = names[state]
            result.append(Block(x: x, y: y, z: z, material: entry.blockType, rawState: entry.name))
          }
        }
      }
    }
    return result
  }

  /// Calls `visit` for every non-air block inside `box`, in read_blocks order: chunk columns by
  /// x then z, then within a column by y, z and x. Stops when `visit` returns false.
  func visitNonAir(
    in box: SnapshotBounds, _ visit: (Int, Int, Int, UInt16) throws -> Bool
  ) throws {
    guard let area = clipped(box, to: capturedBounds) else { return }
    let air = domain.states.map { $0.isAir || $0.name == PaletteDomain.uncaptured }
    for cx in (area.minX >> 4)...(area.maxX >> 4) {
      for cz in (area.minZ >> 4)...(area.maxZ >> 4) {
        try Task.checkCancellation()
        let minX = max(area.minX, cx * 16)
        let maxX = min(area.maxX, cx * 16 + 15)
        let minZ = max(area.minZ, cz * 16)
        let maxZ = min(area.maxZ, cz * 16 + 15)
        for y in area.minY...area.maxY {
          guard let section = section(cx, y >> 4, cz) else { continue }
          if let value = section.blocks.uniform, air[Int(value)] { continue }
          for z in minZ...maxZ {
            for x in minX...maxX {
              let state = section.blocks[Self.cell(x, y, z)]
              guard !air[Int(state)] else { continue }
              guard try visit(x, y, z, state) else { return }
            }
          }
        }
      }
    }
  }

  /// Every block state inside `box` with its count, air included.
  func stateCounts(in box: SnapshotBounds) throws -> [UInt16: Int] {
    guard let area = clipped(box, to: capturedBounds) else { return [:] }
    // Counted in a flat table by domain index; a uniform section counts in one step, a row of
    // a section with a palette by its indices.
    var totals = [Int](repeating: 0, count: domain.states.count)
    for (offset, section) in sections.enumerated() {
      try Task.checkCancellation()
      let base = position(ofSection: offset)
      let sectionBox = SnapshotBounds(
        minX: base.x, minY: base.y, minZ: base.z, maxX: base.x + 15, maxY: base.y + 15,
        maxZ: base.z + 15)
      guard let part = clipped(area, to: sectionBox) else { continue }
      let blocks = section.blocks
      if let value = blocks.uniform {
        totals[Int(value)] += part.volume
        continue
      }
      for y in part.minY...part.maxY {
        for z in part.minZ...part.maxZ {
          var cell = Self.cell(part.minX, y, z)
          for _ in part.minX...part.maxX {
            totals[Int(blocks[cell])] += 1
            cell += 1
          }
        }
      }
    }
    var result: [UInt16: Int] = [:]
    for (state, count) in totals.enumerated() where count > 0 { result[UInt16(state)] = count }
    return result
  }

  /// The bytes the capture's sections take, each section counted once.
  var storeBytes: Int {
    var seen = Set<ObjectIdentifier>()
    var total = 0
    func add(_ object: AnyObject, _ bytes: Int) {
      if seen.insert(ObjectIdentifier(object)).inserted { total += bytes }
    }
    for section in sections {
      add(section.blocks, section.blocks.byteCount)
      add(section.light, section.light.byteCount)
      add(section.biomes, section.biomes.byteCount)
      if let tiles = section.tiles { add(tiles, tiles.byteCount) }
    }
    return total + sections.count * MemoryLayout<SectionRef>.stride
  }
}
