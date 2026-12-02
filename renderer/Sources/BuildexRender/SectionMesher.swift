import CryptoKit
import Foundation
import simd

/// Meshes the 16³ sections of a snapshot record into terrain vertices, each section from its
/// own cells and the 2-block shell of its neighbours, with no CPU work left for the time of day
/// or texture animation: the vertices carry light samples and base colours, which the
/// lightmap and the frame table complete. Jobs are independent and run in parallel; the same
/// inputs give the same bytes whatever the order and the number of threads.
///
/// It reproduces `BlockModelMesh.build` value for value: the same quads per block, culled by
/// the same rules, with the same corner shading, smooth light and tints.
///
/// A job reads flat tables of plain values through pointers made once per mesher, so worker
/// threads share no reference counts.
final class SectionMesher: @unchecked Sendable {
  /// Bumped whenever what a job writes changes, so cached meshes of another version are not
  /// reused.
  static let meshVersion: UInt32 = 2

  let record: SnapshotRecord
  let assets: AssetCache
  /// Blocks of a library volume, which no server describes: a cube buried in opaque cubes is
  /// left out, as `GalleryRenderer` asks of the old mesher.
  let library: Bool
  fileprivate let tables: Tables
  // Keeps alive the fluid masks the tables point into.
  private let masks: [FluidOcclusion?]
  fileprivate let infos: [BlockRenderInfo]
  /// The skins prepared for the snapshot's heads, players and shelves (SkinLibrary.prepare),
  /// which each worker's resolver adopts.
  let skins: VanillaAssets?
  /// The game tick banners sway and enchanting books turn from: the capture's last.
  let tick: Int
  /// Holds the textures the mesher makes (banners, skins, glyphs) while it, or a mesh or
  /// snapshot made from it, lives.
  let madeTextures: AssetCache.Lease
  /// What the snapshot's entity and block-entity data may cost (`DetailBudget`), sections and
  /// effects alike.
  let budgetLimits: DetailBudget.Limits
  private let budgetLock = NSLock()
  private var currentBudget: DetailBudget
  /// The budget jobs charge now: a fresh one once the snapshot was meshed again in order.
  var budget: DetailBudget { budgetLock.withLock { currentBudget } }

  init(
    record: SnapshotRecord, assets: AssetCache, library: Bool = false,
    skins: VanillaAssets? = nil, tick: Int? = nil,
    limits: DetailBudget.Limits = DetailBudget.Limits()
  ) throws {
    budgetLimits = limits
    currentBudget = DetailBudget(limits)
    self.record = record
    self.assets = assets
    self.library = library
    self.skins = skins
    self.tick = tick ?? (library ? 0 : record.endTick)
    madeTextures = assets.lease()
    let entries = record.domain.states
    infos = entries.map { assets.renderInfo($0.name) }
    masks = infos.map(\.fluidMask)
    var fluids: [UInt16] = []
    for kind in [FluidKind.water, .lava] {
      fluids.append(try assets.textureID("minecraft:block/\(kind.rawValue)_still"))
      fluids.append(try assets.textureID("minecraft:block/\(kind.rawValue)_flow"))
    }
    tables = Tables(
      entries: entries, infos: infos,
      colors: try record.domain.biomeColors(
        assets: VanillaAssets.installed(version: record.minecraftVersion)),
      fluidTextures: fluids)
  }

  deinit { tables.free() }

  /// Every section of the record that meets the core.
  var coords: [SectionCoord] {
    let core = record.coreBounds
    var result: [SectionCoord] = []
    for y in (core.minY >> 4)...(core.maxY >> 4) {
      for z in (core.minZ >> 4)...(core.maxZ >> 4) {
        for x in (core.minX >> 4)...(core.maxX >> 4) {
          result.append(SectionCoord(x: Int32(x), y: Int32(y), z: Int32(z)))
        }
      }
    }
    return result
  }

  /// Meshes `coords` on up to `threads` threads; the result is in the order of `coords`.
  func mesh(
    _ coords: [SectionCoord]? = nil, threads: Int = ProcessInfo.processInfo.activeProcessorCount
  ) -> [SectionMesh] {
    let coords = coords ?? self.coords
    let meshes = Meshes(count: coords.count)
    // Handing over cannot fail.
    try? mesh(coords, threads: threads) { index, mesh in meshes.set(index, mesh) }
    return meshes.all
  }

  private final class Meshes: @unchecked Sendable {
    private let lock = NSLock()
    private var meshes: [SectionMesh?]
    init(count: Int) { meshes = Array(repeating: nil, count: count) }
    func set(_ index: Int, _ mesh: SectionMesh) { lock.withLock { meshes[index] = mesh } }
    var all: [SectionMesh] { lock.withLock { meshes.map { $0! } } }
  }

  /// Meshes `coords` on up to `threads` threads and hands each mesh to `each` on the thread that
  /// made it, with its index in `coords`, without keeping it: only the meshes being handed over
  /// are held at once. The first error `each` throws stops the workers and is rethrown.
  ///
  /// When the snapshot's budget refused something, which items were refused depended on which
  /// thread asked first: the sections that charged the budget are then meshed again, one after
  /// another in the order of `coords`, against a fresh budget, and handed over again (a mesh
  /// for an index replaces the one handed over before). What a snapshot draws past its budget
  /// is therefore decided by section order.
  ///
  /// `replay` false leaves that to the caller (`MetalSnapshot.build`, which also replays the
  /// sections it drew from the mesh cache): the meshes handed over are those of the parallel
  /// pass, each `limited` where it was refused something.
  func mesh(
    _ coords: [SectionCoord]? = nil, threads: Int = ProcessInfo.processInfo.activeProcessorCount,
    replay: Bool = true, each: @Sendable (Int, SectionMesh) throws -> Void
  ) throws {
    let coords = coords ?? self.coords
    let workers = max(1, min(threads, coords.count))
    let next = Counter()
    let failure = Failure()
    let charged = Charged()
    let budget = self.budget
    DispatchQueue.concurrentPerform(iterations: workers) { _ in
      let scratch = Scratch()
      defer { scratch.free() }
      while failure.error == nil {
        let index = next.take()
        guard index < coords.count else { break }
        do {
          let account = DetailAccount(budget)
          let mesh = mesh(coords[index], scratch: scratch, account: account)
          charged.note(index, account)
          try each(index, mesh)
        } catch {
          failure.record(error)
        }
      }
    }
    if let error = failure.error { throw error }
    guard replay, charged.refused else { return }
    let fresh = DetailBudget(budgetLimits)
    budgetLock.withLock { currentBudget = fresh }
    let scratch = Scratch()
    defer { scratch.free() }
    for index in charged.indices {
      try each(index, mesh(coords[index], scratch: scratch, account: DetailAccount(fresh)))
    }
  }

  /// The sections whose jobs charged the budget, and whether any was refused.
  private final class Charged: @unchecked Sendable {
    private let lock = NSLock()
    private var charged = Set<Int>()
    private var anyRefused = false
    func note(_ index: Int, _ account: DetailAccount) {
      guard account.used else { return }
      lock.withLock {
        charged.insert(index)
        if account.refused { anyRefused = true }
      }
    }
    var refused: Bool { lock.withLock { anyRefused } }
    var indices: [Int] { lock.withLock { charged.sorted() } }
  }

  /// The first error of a set of workers.
  private final class Failure: @unchecked Sendable {
    private let lock = NSLock()
    private var first: Error?
    var error: Error? { lock.withLock { first } }
    func record(_ error: Error) { lock.withLock { if first == nil { first = error } } }
  }

  /// One section's mesh, charged to `budget`.
  func mesh(_ coord: SectionCoord, budget: DetailBudget) -> SectionMesh {
    let scratch = Scratch()
    defer { scratch.free() }
    return mesh(coord, scratch: scratch, account: DetailAccount(budget))
  }

  /// Makes `budget` the one later jobs and the effects charge (a replay's fresh budget).
  func charge(to budget: DetailBudget) {
    budgetLock.withLock { currentBudget = budget }
  }

  /// One section's mesh.
  func mesh(_ coord: SectionCoord) -> SectionMesh {
    let scratch = Scratch()
    defer { scratch.free() }
    return mesh(coord, scratch: scratch, account: DetailAccount(budget))
  }

  /// Hands out job numbers to the workers in turn.
  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func take() -> Int {
      lock.lock()
      defer { lock.unlock() }
      value += 1
      return value - 1
    }
  }

  // MARK: The key

  /// What a section's mesh depends on, hashed: the mesher and assets version, the domain, the
  /// section's position, the content of it and its 26 neighbours, and where the core cuts it.
  func key(_ coord: SectionCoord) -> ContentHash {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(1900)
    func append<T>(_ value: T) {
      withUnsafeBytes(of: value) { bytes += $0 }
    }
    append(Self.meshVersion.littleEndian)
    bytes += Array(record.minecraftVersion.utf8)
    bytes.append(0)
    if let key = record.domain.key {
      bytes += Array(
        "\(key.profile?.uuidString ?? "")|\(key.worldName)|\(key.worldID)|\(key.minecraftVersion)"
          .utf8)
    } else {
      bytes += Array(record.domain.identity.uuidString.utf8)
    }
    bytes.append(library ? 1 : 0)
    append(coord.x.littleEndian)
    append(coord.y.littleEndian)
    append(coord.z.littleEndian)
    for dy in -1...1 {
      for dz in -1...1 {
        for dx in -1...1 {
          if let section = record.section(
            Int(coord.x) + dx, Int(coord.y) + dy, Int(coord.z) + dz)
          {
            bytes +=
              section.blocks.hash.bytes + section.light.hash.bytes
              + section.biomes.hash.bytes
              + (section.tiles?.hash.bytes ?? Array(repeating: 0, count: 16))
          } else {
            bytes += Array(repeating: 0, count: 64)
          }
        }
      }
    }
    bytes += coreClip(coord).map { UInt8(bitPattern: $0) }
    // Banners and enchanting books move with the capture's tick; heads and shelves show the
    // skins prepared for their place.
    if let own = record.section(Int(coord.x), Int(coord.y), Int(coord.z)) {
      let states = own.blocks.states.map { Int($0) }
      if states.contains(where: { tables.flags[$0] & Tables.tickDependent != 0 }) {
        append(Int64(tick).littleEndian)
      }
      if let skins, states.contains(where: { tables.flags[$0] & Tables.special != 0 }) {
        // Skins of heads and shelves are known by their place, never parsed from their key.
        let names = skins.skins.filter { key, _ in
          guard let place = skins.skinPlaces[key] else { return false }
          return place.x >> 4 == Int(coord.x) && place.y >> 4 == Int(coord.y)
            && place.z >> 4 == Int(coord.z)
        }.map { "\($0.key)=\($0.value.texture)" }.sorted()
        bytes += Array(names.joined(separator: "|").utf8)
      }
    }
    return ContentHash(of: bytes)
  }

  /// The core relative to the section's first cell, clamped just past the cells whose core
  /// membership a job reads (−1…16); `Int8.min` six times when the core holds them all.
  func coreClip(_ coord: SectionCoord) -> [Int8] {
    let core = record.coreBounds
    let origin = SIMD3(Int(coord.x) * 16, Int(coord.y) * 16, Int(coord.z) * 16)
    let low = SIMD3(core.minX, core.minY, core.minZ) &- origin
    let high = SIMD3(core.maxX, core.maxY, core.maxZ) &- origin
    if low.x <= -2, low.y <= -2, low.z <= -2, high.x >= 17, high.y >= 17, high.z >= 17 {
      return [Int8](repeating: .min, count: 6)
    }
    let clamp = { (value: Int) in Int8(min(17, max(-2, value))) }
    return [clamp(low.x), clamp(low.y), clamp(low.z), clamp(high.x), clamp(high.y), clamp(high.z)]
  }

  // MARK: One job

  /// The 20³ cells of a section and its 2-block shell, reused from job to job by one worker.
  fileprivate final class Scratch {
    let states = UnsafeMutablePointer<UInt16>.allocate(capacity: 8000)
    let light = UnsafeMutablePointer<UInt8>.allocate(capacity: 8000)
    let biomes = UnsafeMutablePointer<UInt16>.allocate(capacity: 8000)
    // The resolver block entities are built with, the worker's own, made when first needed;
    // its sign text model; and the ids of the textures it names.
    var resolver: VanillaAssets?
    var signs: SignTextModel?
    // The budget account of the job being run.
    var account: DetailAccount?
    var textureIDs: [String: UInt16] = [:]
    func free() {
      states.deallocate()
      light.deallocate()
      biomes.deallocate()
    }
  }

  private func fill(_ scratch: Scratch, origin: SIMD3<Int>) {
    scratch.states.initialize(repeating: 0, count: 8000)
    scratch.light.initialize(repeating: 0, count: 8000)
    scratch.biomes.initialize(repeating: 0, count: 8000)
    let sx = origin.x >> 4
    let sy = origin.y >> 4
    let sz = origin.z >> 4
    for dy in -1...1 {
      for dz in -1...1 {
        for dx in -1...1 {
          guard let section = record.section(sx + dx, sy + dy, sz + dz) else { continue }
          // The cells of this neighbour inside the neighbourhood, in neighbourhood terms.
          let low = SIMD3(dx < 0 ? 14 : 0, dy < 0 ? 14 : 0, dz < 0 ? 14 : 0)
          let high = SIMD3(dx > 0 ? 1 : 15, dy > 0 ? 1 : 15, dz > 0 ? 1 : 15)
          let shift = SIMD3(dx * 16 + 2, dy * 16 + 2, dz * 16 + 2)
          let blocks = section.blocks
          let light = section.light
          let biomes = section.biomes
          let uniformBlock = blocks.uniform
          for y in low.y...high.y {
            for z in low.z...high.z {
              var target = ((y + shift.y) * 20 + z + shift.z) * 20 + low.x + shift.x
              var cell = y << 8 | z << 4 | low.x
              for _ in low.x...high.x {
                scratch.states[target] = uniformBlock ?? blocks[cell]
                scratch.light[target] = light[cell]
                scratch.biomes[target] = biomes[cell]
                target += 1
                cell += 1
              }
            }
          }
        }
      }
    }
  }

  private func mesh(_ coord: SectionCoord, scratch: Scratch, account: DetailAccount)
    -> SectionMesh
  {
    RendererCounters.counted(.sectionMeshJobs)
    let origin = SIMD3(Int(coord.x) * 16, Int(coord.y) * 16, Int(coord.z) * 16)
    let core = record.coreBounds
    var output = Output()
    output.detail.budget = account
    scratch.account = account
    scratch.resolver?.budget = account
    let area = SnapshotBounds(
      minX: max(core.minX, origin.x), minY: max(core.minY, origin.y),
      minZ: max(core.minZ, origin.z), maxX: min(core.maxX, origin.x + 15),
      maxY: min(core.maxY, origin.y + 15), maxZ: min(core.maxZ, origin.z + 15))
    if area.minX <= area.maxX, area.minY <= area.maxY, area.minZ <= area.maxZ,
      !drawsNothing(coord, area: area)
    {
      fill(scratch, origin: origin)
      let cells = Cells(mesher: self, scratch: scratch, origin: origin)
      for y in area.minY...area.maxY {
        for z in area.minZ...area.maxZ {
          for x in area.minX...area.maxX {
            cells.block(SIMD3(x, y, z), into: &output)
          }
        }
      }
    }
    // The portal and translucent quads are appended to the opaque array, taken out of the
    // output first so that it is not copied.
    var terrain: [TerrainVertex] = []
    swap(&terrain, &output.opaque)
    let portalStart = terrain.count
    terrain.reserveCapacity(terrain.count + output.portal.count + output.translucent.count)
    terrain += output.portal
    output.portal = []
    let translucentStart = terrain.count
    terrain += output.translucent
    output.translucent = []
    let details = output.detail.finish()
    for buffer in [terrain.count] + details.map(\.vertices.count) where buffer > 0 {
      RendererCounters.counted(.meshBuffersAllocated)
      RendererCounters.counted(.verticesWritten, buffer)
    }
    return SectionMesh(
      coord: coord, key: key(coord), terrain: terrain, portalStart: portalStart,
      translucentStart: translucentStart, details: details,
      unsupported: output.unsupportedNames.union(
        output.unsupported.map { infos[Int($0)].block.blockType }),
      detailBlocks: output.detailBlocks, madeTextures: madeTextures, limited: account.refused,
      charges: account.charges)
  }

  /// A thing not drawn whole, as an agent reads it: with the reason when it is past the
  /// snapshot's budget.
  static func unsupportedName(_ thing: String, _ error: Error) -> String {
    if case ModelError.overBudget(let reason) = error { return "\(thing): \(reason)" }
    return thing
  }

  /// A section of air only, outside the capture, or of one state the server counts opaque with
  /// such sections on its six sides and the core reaching past it: every cell is left out.
  private func drawsNothing(_ coord: SectionCoord, area: SnapshotBounds) -> Bool {
    let x = Int(coord.x)
    let y = Int(coord.y)
    let z = Int(coord.z)
    guard let value = record.section(x, y, z)?.blocks.uniform else {
      return record.section(x, y, z) == nil
    }
    let flags = tables.flags[Int(value)]
    if flags & Tables.empty != 0 { return true }
    guard flags & Tables.serverOpaque != 0 else { return false }
    let core = record.coreBounds
    let origin = SIMD3(x * 16, y * 16, z * 16)
    guard core.minX < origin.x, core.minY < origin.y, core.minZ < origin.z,
      core.maxX > origin.x + 15, core.maxY > origin.y + 15, core.maxZ > origin.z + 15
    else { return false }
    for side in Cells.sides {
      guard let neighbour = record.section(x + side.x, y + side.y, z + side.z)?.blocks.uniform,
        tables.flags[Int(neighbour)] & Tables.serverOpaque != 0
      else { return false }
    }
    return true
  }

  fileprivate struct Output {
    var opaque: [TerrainVertex] = []
    var portal: [TerrainVertex] = []
    var translucent: [TerrainVertex] = []
    var detail = DetailBuilder()
    var unsupported = Set<UInt16>()
    var unsupportedNames = Set<String>()
    var detailBlocks = 0
    // The block entities, neighbours and effects a section's special blocks read, made at the
    // first one.
    var special: SpecialContext?
  }

  typealias PartKey = DetailBuilder.PartKey
}

/// What one section's special blocks read of their neighbourhood.
final class SpecialContext {
  let tiles: [SIMD3<Int>: SnapshotTile]
  let animations: [String: SnapshotTile.Animation]
  let effects: SpecialBlockEffects
  init(
    tiles: [SIMD3<Int>: SnapshotTile], animations: [String: SnapshotTile.Animation],
    effects: SpecialBlockEffects
  ) {
    self.tiles = tiles
    self.animations = animations
    self.effects = effects
  }
}

extension SectionMesher {
  /// The beams of the snapshot's beacons, which reach to the top of the capture, and its
  /// entities, with the skins prepared for them: built once per snapshot, not per section.
  /// `selection` leaves out the beams without the blocks, and the entities it does not show.
  func effects(_ selection: MeshSelection = .everything) throws -> SnapshotEffects {
    let assets = try VanillaAssets.installed(version: record.minecraftVersion)
    if let skins { assets.adopt(skins) }
    let environment = try SnapshotEnvironment(record: record, assets: assets)
    let origin = SIMD3(
      Int(record.origin.x) * 16, Int(record.origin.y) * 16, Int(record.origin.z) * 16)
    let originFloat = SIMD3<Float>(Float(origin.x), Float(origin.y), Float(origin.z))
    var builder = DetailBuilder()
    let account = DetailAccount(budget)
    builder.budget = account
    assets.budget = account
    var unsupported = Set<String>()
    var textureIDs: [String: UInt16] = [:]
    func textureID(_ name: String) throws -> UInt16 {
      if let found = textureIDs[name] { return found }
      let id = try self.assets.detailTextureID(
        name, assets: assets, lease: madeTextures, budget: account)
      textureIDs[name] = id
      return id
    }

    // `pivotShift` takes the quad's motion pivots to the snapshot's coordinates: a block's
    // are the block's own, an entity's are the world's.
    // A quad whose texture cannot be had draws magenta, its owner named with the reason.
    func write(
      _ quad: BakedBlockQuad, owner: String, name: String, offset: SIMD3<Float>,
      pivotShift: SIMD3<Float>, shaded: Cells.Shaded, flags: UInt16
    ) throws {
      var moved = quad
      if let motion = quad.motion {
        var value = motion
        value.pivot += pivotShift
        value.hinge?.pivot += pivotShift
        moved.motion = value
      }
      let texture: UInt16
      do { texture = try textureID(quad.texture) } catch {
        unsupported.insert(Self.unsupportedName(name, error))
        texture = 0
      }
      let flat = FlatQuad(quad, texture: texture, fluid: nil)
      let order = UInt16(UInt8(bitPattern: Int8(clamping: quad.renderingOrder)))
      let partIndex = try builder.part(
        PartKey(owner: owner, motion: moved.motion, uvScroll: moved.uvScroll))
      if quad.translucent {
        Cells.writeDetail(
          flat, shaded: shaded, offset: offset, part: partIndex,
          flags: flags | order << DetailVertex.orderShift, into: &builder.translucent)
      } else {
        Cells.writeDetail(
          flat, shaded: shaded, offset: offset, part: partIndex,
          flags: flags | order << DetailVertex.orderShift, into: &builder.opaque)
      }
    }
    // Beacons in the core, as the old mesher found their beams: from the block above them to
    // the top of the capture.
    let modelOpaque = Set(infos.filter(\.opaqueCube).map(\.state))
    let beams = SpecialBlockEffects(
      neighbors: [], maxY: record.capturedBounds.maxY, opaqueStates: modelOpaque,
      environment: environment)
    let beacons = Set(
      infos.indices.filter { infos[$0].block.blockType == "minecraft:beacon" }.map { UInt16($0) })
    if !beacons.isEmpty, selection.blocks {
      let core = record.coreBounds
      for (offset, section) in record.sections.enumerated()
      where !Set(section.blocks.states).isDisjoint(with: beacons) {
        let base = record.position(ofSection: offset)
        for cell in 0..<4096 where beacons.contains(section.blocks[cell]) {
          let p = SIMD3(base.x + (cell & 15), base.y + (cell >> 8), base.z + ((cell >> 4) & 15))
          guard core.contains(x: p.x, y: p.y, z: p.z) else { continue }
          let block = Block(
            x: p.x, y: p.y, z: p.z, material: "stone",
            rawState: infos[Int(section.blocks[cell])].state)
          do {
            let offset = SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z)) - originFloat
            for quad in try beams.beacon(block, assets: assets) {
              let shaded = Cells.Shaded(
                base: (quad.color ?? SIMD3(repeating: 1)) * quad.shade,
                corners: SIMD4(repeating: 1),
                samples: Cells.Samples(sky: SIMD4(repeating: 16), block: SIMD4(repeating: 16)))
              try write(
                quad, owner: block.id, name: block.blockType, offset: offset, pivotShift: offset,
                shaded: shaded, flags: 0)
            }
          } catch {
            unsupported.insert(Self.unsupportedName(block.blockType, error))
          }
        }
      }
    }
    // Mobs without a model yet are left out and named.
    for entity in record.entities ?? [] {
      if let name = MobModels.unsupportedName(entity) { unsupported.insert(name) }
    }
    // Entities, lit flat by the cell their position is in (BlockModelMesh.appendEntities).
    for entity in record.entities ?? [] where selection.shows(entity) {
      let quads: [BakedBlockQuad]
      do { quads = try EntityModels.quads(entity, assets: assets, omitted: &unsupported) } catch {
        unsupported.insert(entity.type + ": " + error.localizedDescription)
        continue
      }
      let block = Block(
        x: Int(floor(entity.x)), y: Int(floor(entity.y)), z: Int(floor(entity.z)),
        material: "stone", rawState: "minecraft:air")
      let cell = SIMD3<Float>(Float(block.x), Float(block.y), Float(block.z))
      for quad in quads {
        guard
          quad.vertices.allSatisfy({ p in
            p.x.isFinite && p.y.isFinite && p.z.isFinite
              && abs(p.x) <= 30_001_000 && abs(p.z) <= 30_001_000 && abs(p.y) <= 100_000
          })
        else {
          unsupported.insert(entity.type + ": invalid transform")
          continue
        }
        var local = quad
        local.vertices = quad.vertices.map { $0 - cell }
        let index = quad.emissive ? 256 : Int(environment.lightIndex(block: block, quad: local))
        let light =
          index == 256
          ? SIMD2<Float>(16, 16) : SIMD2(Float(index >> 4), Float(index & 15))
        let shaded = Cells.Shaded(
          base: (quad.color ?? SIMD3(repeating: 1)) * quad.shade, corners: SIMD4(repeating: 1),
          samples: Cells.Samples(sky: SIMD4(repeating: light.x), block: SIMD4(repeating: light.y)))
        var placed = quad
        placed.vertices = local.vertices
        var flags: UInt16 = 0
        if quad.glint {
          flags |= DetailVertex.glintFlags(scale: quad.glintScale)
        }
        do {
          try write(
            placed, owner: "entity:" + entity.id, name: entity.type, offset: cell - originFloat,
            pivotShift: -originFloat, shaded: shaded, flags: flags)
        } catch {
          unsupported.insert(entity.type + ": " + error.localizedDescription)
        }
      }
    }
    if !assets.unavailableSkins.isEmpty {
      unsupported.insert("Some skins were not in the skins folder (drawn with the default skin)")
    }
    let meshes = builder.finish()
    return SnapshotEffects(
      meshes: meshes, unsupported: unsupported, madeTextures: madeTextures,
      limited: account.refused)
  }
}

/// A model quad as plain values, with what the mesher asks of its geometry for every block
/// found once. The questions are the old mesher's, asked in the same way.
struct FlatQuad {
  var p: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
  var uv: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)
  var color: SIMD3<Float>
  var hasColor: Bool
  var texture: UInt16
  /// The cull face's raw value index in `BlockFace.allCases`, or −1.
  var cull: Int8
  var shade: Float
  var tinted: Bool
  var tintIndex: Int32
  var ambientOcclusion: Bool
  var translucent: Bool
  var doubleSided: Bool
  var emissive: Bool
  var opacity: Float
  /// 0 none, 1 water, 2 lava: the fluid whose texture it shows.
  var fluid: UInt8
  // Corner shading (as the old CornerShading.factors): the face, or −1 when the quad is not
  // shaded.
  var shadeFace: Int8
  var shadeExterior: Bool
  var shadeEdgeOnly: Bool
  // Smooth light (cornerLight): the face, or −1 when the quad is lit flat.
  var lightFace: Int8
  var lightConstant: Bool
  var lightOnEdge: Bool
  // Each corner's place on its face, clamped to the face.
  var corner: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)
  var lightCorner: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)
  // The light index's neighbour (lightIndex): the cell its centre faces, and whether it faces
  // down.
  var lightCell: SIMD3<Int32>
  var facesDown: Bool

  static let noTint = Int32.min

  init(_ quad: BakedBlockQuad, texture: UInt16, fluid: FluidKind?) {
    let v = quad.vertices
    p = (v[0], v[1], v[2], v[3])
    uv = (quad.uv[0], quad.uv[1], quad.uv[2], quad.uv[3])
    color = quad.color ?? .zero
    hasColor = quad.color != nil
    self.texture = texture
    cull = quad.cull.map { Int8(BlockFace.allCases.firstIndex(of: $0)!) } ?? -1
    shade = quad.shade
    tinted = quad.tinted
    tintIndex = quad.tintIndex.map(Int32.init) ?? Self.noTint
    ambientOcclusion = quad.ambientOcclusion
    translucent = quad.translucent
    doubleSided = quad.doubleSided
    emissive = quad.emissive
    opacity = quad.opacity
    self.fluid = fluid == .water ? 1 : fluid == .lava ? 2 : 0
    // As the old CornerShading.factors
    var shadeFace: Int8 = -1
    var exterior = false
    var edgeOnly = false
    var corners = [SIMD2<Float>](repeating: .zero, count: 4)
    let cross = simd_cross(v[1] - v[0], v[2] - v[0])
    if simd_length_squared(cross) > 0.000001 {
      let normal = simd_normalize(cross)
      let face = BlockFace.nearest(normal)
      if simd_dot(normal, face.normal) > 0.9999 {
        shadeFace = Int8(BlockFace.allCases.firstIndex(of: face)!)
        let boundary: Float = [.up, .south, .east].contains(face) ? 1 : 0
        let constant = v.allSatisfy { abs(simd_dot($0 - v[0], face.normal)) < 0.0001 }
        edgeOnly = v.allSatisfy { abs(simd_dot($0, face.normal) - boundary) < 0.0001 }
        exterior = constant
        corners = v.map { simd_clamp(face.uv($0), .zero, SIMD2(repeating: 1)) }
      }
    }
    self.shadeFace = shadeFace
    shadeExterior = exterior
    shadeEdgeOnly = edgeOnly
    corner = (corners[0], corners[1], corners[2], corners[3])
    // cornerLight
    var lightFace: Int8 = -1
    var lightConstant = false
    var lightOnEdge = false
    var lightCorners = [SIMD2<Float>](repeating: .zero, count: 4)
    if simd_length_squared(cross) > 0.000001 {
      let face = BlockFace.nearest(simd_normalize(cross))
      let n = SIMD3(Int(face.normal.x), Int(face.normal.y), Int(face.normal.z))
      let axis = (0..<3).first { n[$0] != 0 }!
      let edge: Float = n[axis] > 0 ? 1 : 0
      lightFace = Int8(BlockFace.allCases.firstIndex(of: face)!)
      lightConstant = v.allSatisfy { abs($0[axis] - v[0][axis]) < 0.0001 }
      lightOnEdge = v.allSatisfy { abs($0[axis] - edge) < 0.0001 }
      lightCorners = v.map { simd_clamp(face.uv($0), .zero, SIMD2(repeating: 1)) }
    }
    self.lightFace = lightFace
    self.lightConstant = lightConstant
    self.lightOnEdge = lightOnEdge
    lightCorner = (lightCorners[0], lightCorners[1], lightCorners[2], lightCorners[3])
    // SnapshotEnvironment.lightIndex
    let normal =
      simd_length_squared(cross) > 0.0000001 ? simd_normalize(cross) : SIMD3<Float>(0, 1, 0)
    let center = v.reduce(SIMD3<Float>.zero, +) / 4 + normal * 0.01
    // A model's centre is near its block; one that is not finite or far away is read as its
    // own cell, never converted unchecked.
    func cell(_ value: Float) -> Int32 {
      value.isFinite ? Int32(max(-1024, min(1024, floor(value)))) : 0
    }
    lightCell = SIMD3(cell(center.x), cell(center.y), cell(center.z))
    facesDown = normal.y < -0.5
  }

  subscript(position i: Int) -> SIMD3<Float> {
    switch i {
    case 0: return p.0
    case 1: return p.1
    case 2: return p.2
    default: return p.3
    }
  }
  subscript(uv i: Int) -> SIMD2<Float> {
    switch i {
    case 0: return uv.0
    case 1: return uv.1
    case 2: return uv.2
    default: return uv.3
    }
  }
}

/// What the mesher reads of each state of the domain, flat, through pointers made once.
private struct Tables {
  static let empty: UInt16 = 1
  static let serverOpaque: UInt16 = 2
  static let opaqueCube: UInt16 = 4
  static let special: UInt16 = 8
  static let unsupported: UInt16 = 16
  static let lava: UInt16 = 32
  static let lavaCauldron: UInt16 = 64
  static let untintedIndexZero: UInt16 = 128
  static let fixedTint: UInt16 = 256
  static let fluid: UInt16 = 512
  /// A banner or an enchanting table: its mesh depends on the capture's tick.
  static let tickDependent: UInt16 = 1024

  struct Range {
    var start: Int32
    var count: Int32
  }
  struct Choice {
    var quads: Range
    var weight: Int32
  }

  let count: Int
  let flags: UnsafeMutablePointer<UInt16>
  let light: UnsafeMutablePointer<SnapshotLightProperties?>
  let tint: UnsafeMutablePointer<SIMD3<Float>>
  let biomeTint: UnsafeMutablePointer<UInt8>
  let fluidCells: UnsafeMutablePointer<FluidCell?>
  let masks: UnsafeMutablePointer<Unmanaged<FluidOcclusionBox>?>
  let stateGroups: UnsafeMutablePointer<Range>
  let groups: UnsafeMutableBufferPointer<Range>
  let choices: UnsafeMutableBufferPointer<Choice>
  let quads: UnsafeMutableBufferPointer<FlatQuad>
  let colors: UnsafeMutableBufferPointer<BiomeColors>
  /// Water still, water flow, lava still, lava flow.
  let fluidTextures: (UInt16, UInt16, UInt16, UInt16)
  private let boxes: [FluidOcclusionBox?]

  init(
    entries: [PaletteDomain.StateEntry], infos: [BlockRenderInfo], colors: [BiomeColors],
    fluidTextures: [UInt16]
  ) {
    count = entries.count
    flags = .allocate(capacity: count)
    light = .allocate(capacity: count)
    tint = .allocate(capacity: count)
    biomeTint = .allocate(capacity: count)
    fluidCells = .allocate(capacity: count)
    masks = .allocate(capacity: count)
    stateGroups = .allocate(capacity: count)
    var groupList: [Range] = []
    var choiceList: [Choice] = []
    var quadList: [FlatQuad] = []
    var boxes: [FluidOcclusionBox?] = []
    for (i, entry) in entries.enumerated() {
      let info = infos[i]
      var value: UInt16 = 0
      if entry.isAir || entry.name == PaletteDomain.uncaptured { value |= Self.empty }
      if entry.opaque { value |= Self.serverOpaque }
      if info.opaqueCube { value |= Self.opaqueCube }
      if info.special { value |= Self.special }
      if info.unsupported { value |= Self.unsupported }
      if info.isLava { value |= Self.lava }
      if info.isLavaCauldron { value |= Self.lavaCauldron }
      if info.untintedIndexZero { value |= Self.untintedIndexZero }
      if info.fixedTint != nil { value |= Self.fixedTint }
      if info.fluid != nil { value |= Self.fluid }
      if BannerModel.baseColor(info.block) != nil
        || info.block.blockType == "minecraft:enchanting_table"
      {
        value |= Self.tickDependent
      }
      flags[i] = value
      (light + i).initialize(to: entry.light)
      tint[i] = info.fixedTint ?? .zero
      switch info.biomeTint {
      case .grass: biomeTint[i] = 0
      case .foliage: biomeTint[i] = 1
      case .dryFoliage: biomeTint[i] = 2
      case .water: biomeTint[i] = 3
      case .none: biomeTint[i] = 4
      }
      (fluidCells + i).initialize(to: info.fluid)
      let box = info.fluidMask.map(FluidOcclusionBox.init)
      boxes.append(box)
      (masks + i).initialize(to: box.map { Unmanaged.passUnretained($0) })
      stateGroups[i] = Range(start: Int32(groupList.count), count: Int32(info.groups.count))
      for group in info.groups {
        groupList.append(Range(start: Int32(choiceList.count), count: Int32(group.count)))
        for choice in group {
          choiceList.append(
            Choice(
              quads: Range(start: Int32(quadList.count), count: Int32(choice.quads.count)),
              weight: Int32(choice.weight)))
          for placed in choice.quads {
            quadList.append(
              FlatQuad(placed.quad, texture: placed.texture, fluid: placed.fluidTexture))
          }
        }
      }
    }
    self.boxes = boxes
    func copy<T>(_ list: [T]) -> UnsafeMutableBufferPointer<T> {
      let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: max(1, list.count))
      _ = buffer.initialize(from: list)
      return UnsafeMutableBufferPointer(rebasing: buffer[0..<list.count])
    }
    groups = copy(groupList)
    choices = copy(choiceList)
    quads = copy(quadList)
    self.colors = copy(colors)
    self.fluidTextures = (fluidTextures[0], fluidTextures[1], fluidTextures[2], fluidTextures[3])
  }

  func free() {
    flags.deallocate()
    light.deinitialize(count: count)
    light.deallocate()
    tint.deallocate()
    biomeTint.deallocate()
    fluidCells.deinitialize(count: count)
    fluidCells.deallocate()
    masks.deinitialize(count: count)
    masks.deallocate()
    stateGroups.deallocate()
    groups.baseAddress?.deallocate()
    choices.baseAddress?.deallocate()
    quads.baseAddress?.deallocate()
    colors.baseAddress?.deallocate()
  }
}

/// A fluid mask held by a reference the tables keep, read without counting.
final class FluidOcclusionBox {
  let mask: FluidOcclusion
  init(_ mask: FluidOcclusion) { self.mask = mask }
}

/// The cells of one job's neighbourhood and the questions the old mesher asked of its world,
/// answered from them: the same answers for every cell of the neighbourhood.
private struct Cells {
  unowned(unsafe) let mesher: SectionMesher
  unowned(unsafe) let scratch: SectionMesher.Scratch
  let tables: Tables
  let library: Bool
  let states: UnsafeMutablePointer<UInt16>
  let light: UnsafeMutablePointer<UInt8>
  let biomes: UnsafeMutablePointer<UInt16>
  let origin: SIMD3<Int>
  let core: SnapshotBounds

  init(mesher: SectionMesher, scratch: SectionMesher.Scratch, origin: SIMD3<Int>) {
    self.mesher = mesher
    self.scratch = scratch
    tables = mesher.tables
    library = mesher.library
    states = scratch.states
    light = scratch.light
    biomes = scratch.biomes
    self.origin = origin
    core = mesher.record.coreBounds
  }

  /// The neighbourhood index of a block position, nil outside it (read as outside the
  /// capture).
  @inline(__always) func index(_ p: SIMD3<Int>) -> Int? {
    let l = p &- origin &+ 2
    guard l.x >= 0, l.y >= 0, l.z >= 0, l.x < 20, l.y < 20, l.z < 20 else { return nil }
    return (l.y * 20 + l.z) * 20 + l.x
  }
  @inline(__always) func state(_ p: SIMD3<Int>) -> Int {
    index(p).map { Int(states[$0]) } ?? 0
  }
  @inline(__always) func flags(_ p: SIMD3<Int>) -> UInt16 { tables.flags[state(p)] }
  /// What the server says of the cell's light; nil outside the capture or when it said nothing.
  @inline(__always) func properties(_ p: SIMD3<Int>) -> SnapshotLightProperties? {
    let s = state(p)
    return s == 0 ? nil : tables.light[s]
  }
  /// A cell the server counts opaque, inside the capture.
  @inline(__always) func occludes(_ p: SIMD3<Int>) -> Bool {
    flags(p) & Tables.serverOpaque != 0
  }
  /// The cell's light byte; nil outside the capture.
  @inline(__always) func sample(_ p: SIMD3<Int>) -> UInt8? {
    guard let i = index(p), states[i] != 0 else { return nil }
    return light[i]
  }
  /// A block (not air) inside the capture: what the old mesher's block lists held.
  @inline(__always) func listed(_ p: SIMD3<Int>) -> Bool { flags(p) & Tables.empty == 0 }
  /// A listed block whose model is a full opaque cube.
  @inline(__always) func modelOpaque(_ p: SIMD3<Int>) -> Bool {
    flags(p) & (Tables.empty | Tables.opaqueCube) == Tables.opaqueCube
  }

  // MARK: A block

  static let sides: [SIMD3<Int>] = [
    [-1, 0, 0], [1, 0, 0], [0, 0, -1], [0, 0, 1], [0, -1, 0], [0, 1, 0],
  ]

  func block(_ p: SIMD3<Int>, into output: inout SectionMesher.Output) {
    let i = index(p)!
    let s = Int(states[i])
    let flags = tables.flags[s]
    guard flags & Tables.empty == 0 else { return }
    // A cube the server counts opaque with such cubes on every side, inside the core: the
    // capture's render blocks leave it out.
    if flags & Tables.serverOpaque != 0, p.x > core.minX, p.x < core.maxX, p.y > core.minY,
      p.y < core.maxY, p.z > core.minZ, p.z < core.maxZ,
      tables.flags[Int(states[i - 1])] & Tables.serverOpaque != 0,
      tables.flags[Int(states[i + 1])] & Tables.serverOpaque != 0,
      tables.flags[Int(states[i - 20])] & Tables.serverOpaque != 0,
      tables.flags[Int(states[i + 20])] & Tables.serverOpaque != 0,
      tables.flags[Int(states[i - 400])] & Tables.serverOpaque != 0,
      tables.flags[Int(states[i + 400])] & Tables.serverOpaque != 0
    {
      return
    }
    if library, flags & Tables.opaqueCube != 0,
      Self.sides.allSatisfy({ modelOpaque(p &+ $0) })
    {
      return
    }
    if flags & Tables.unsupported != 0 { output.unsupported.insert(UInt16(s)) }
    if flags & Tables.special != 0 {
      output.detailBlocks += 1
      special(p, state: s, flags: flags, into: &output)
    } else {
      model(p, state: s, flags: flags, into: &output)
    }
    if flags & Tables.fluid != 0, let fluid = tables.fluidCells[s] {
      fluidQuads(p, fluid: fluid, state: s, flags: flags, into: &output)
    }
  }

  // The model's quads: one choice of each group, by the block's place.
  private func model(
    _ p: SIMD3<Int>, state s: Int, flags: UInt16, into output: inout SectionMesher.Output
  ) {
    let groups = tables.stateGroups[s]
    if groups.count > 0 {
      var random = BlockModelRandom(x: p.x, y: p.y, z: p.z)
      for g in Int(groups.start)..<Int(groups.start + groups.count) {
        let group = tables.groups[g]
        guard group.count > 0 else { continue }
        var total = 0
        for c in Int(group.start)..<Int(group.start + group.count) {
          total += Int(tables.choices[c].weight)
        }
        var target = random.nextInt(total)
        for c in Int(group.start)..<Int(group.start + group.count) {
          let choice = tables.choices[c]
          target -= Int(choice.weight)
          if target < 0 {
            for q in Int(choice.quads.start)..<Int(choice.quads.start + choice.quads.count) {
              emit(tables.quads[q], at: p, state: s, flags: flags, into: &output)
            }
            break
          }
        }
      }
    }
  }

  // MARK: Special blocks (the old mesher's extras)

  /// Where a special block's quad goes: the terrain (its model, a magenta cube), the portal
  /// group, or the detail mesh (block entities, text, books, banners, the conduit).
  enum Target {
    case terrain, portal, detail
  }

  /// A block entity, text, book, conduit, portal or banner, built by the model code the old
  /// mesher calls, with the same choices and the same failures. A beacon's beam is the
  /// snapshot's (`SectionMesher.effects`).
  private func special(
    _ p: SIMD3<Int>, state s: Int, flags: UInt16, into output: inout SectionMesher.Output
  ) {
    let info = mesher.infos[s]
    let block = Block(x: p.x, y: p.y, z: p.z, material: "stone", rawState: info.state)
    let type = block.blockType
    let context = specialContext(&output)
    // Without a resolver (no assets for the version) the block's detail cannot be built: its
    // model alone is drawn, and the block is listed.
    guard let resolver = scratch.resolver else {
      output.unsupportedNames.insert(type)
      model(p, state: s, flags: flags, into: &output)
      return
    }
    var random = BlockModelRandom(x: p.x, y: p.y, z: p.z)
    var selected: [(BakedBlockQuad, Target)] = info.groups.flatMap { group in
      guard !group.isEmpty else { return [(BakedBlockQuad, Target)]() }
      var target = random.nextInt(group.reduce(0) { $0 + $1.weight })
      for choice in group {
        target -= choice.weight
        if target < 0 { return choice.quads.map { ($0.quad, Target.terrain) } }
      }
      return []
    }
    func missingCube() -> [(BakedBlockQuad, Target)] {
      BlockFace.allCases.map { face in
        (
          BakedBlockQuad(
            vertices: face.corners(.zero, SIMD3(repeating: 1)),
            uv: [[0, 0], [0, 1], [1, 1], [1, 0]], texture: AssetCache.missingTexture, cull: nil,
            shade: 1, tinted: false, translucent: false), .terrain
        )
      }
    }
    let tile = context.tiles[p]
    do {
      let extra = try SpecialBlockModels.quads(
        block: block, snbt: tile?.clientSnbt, assets: resolver, powered: tile?.powered == true,
        animation: BlockEntityMotion.animation(
          for: block, captures: context.animations, blocks: context.effects.blocks),
        shelfItems: tile?.shelfItems
      ).map { ($0, Target.detail) }
      if SpecialBlockModels.replacesModel(block) { selected = extra } else { selected += extra }
      if type.hasSuffix("_sign") {
        if scratch.signs == nil { scratch.signs = SignTextModel(assets: resolver) }
        selected += try scratch.signs!.quads(block: block, snbt: tile?.clientSnbt).map {
          ($0, Target.detail)
        }
      }
      selected += try BookBlockModel.quads(block: block, tick: mesher.tick, assets: resolver)
        .map { ($0, Target.detail) }
      if type == "minecraft:conduit",
        let active = try context.effects.conduit(block, assets: resolver)
      {
        selected = active.map { ($0, Target.detail) }
      }
      if type == "minecraft:beacon" {
        // The beam reaches past the neighbourhood: drawn with the snapshot's effects.
      }
      if ["minecraft:end_portal", "minecraft:end_gateway"].contains(type) {
        selected = try SpecialBlockEffects.portal(block, assets: resolver).map {
          ($0, Target.portal)
        }
      }
    } catch {
      output.unsupportedNames.insert(SectionMesher.unsupportedName(type, error))
      if selected.isEmpty { selected = missingCube() }
    }
    if BannerModel.baseColor(block) != nil {
      do {
        selected = try BannerModel.quads(
          block: block, snbt: tile?.clientSnbt, tick: mesher.tick, assets: resolver
        ).map { ($0, Target.detail) }
      } catch {
        output.unsupportedNames.insert(SectionMesher.unsupportedName(type, error))
        selected = missingCube()
      }
    }
    for (quad, target) in selected {
      let texture: UInt16
      do {
        texture = try textureID(quad.texture)
      } catch {
        output.unsupportedNames.insert(SectionMesher.unsupportedName(type, error))
        texture = 0
      }
      let fluid: FluidKind? =
        quad.texture.hasPrefix("minecraft:block/water_")
        ? .water : quad.texture.hasPrefix("minecraft:block/lava_") ? .lava : nil
      let flat = FlatQuad(quad, texture: texture, fluid: fluid)
      switch target {
      case .terrain: emit(flat, at: p, state: s, flags: flags, into: &output)
      case .portal:
        emit(
          flat, at: p, state: s, flags: flags, into: &output,
          portalLayers: quad.portalLayers ?? 0)
      case .detail:
        emitDetail(
          flat, extras: quad, owner: block.id, at: p, state: s, flags: flags, into: &output)
      }
    }
  }

  /// The id of a texture a special block names, by the worker's resolver.
  private func textureID(_ name: String) throws -> UInt16 {
    if name == AssetCache.missingTexture { return 0 }
    if let found = scratch.textureIDs[name] { return found }
    guard let resolver = scratch.resolver else { throw ModelError.missingAssets }
    let id = try mesher.assets.detailTextureID(
      name, assets: resolver, lease: mesher.madeTextures, budget: scratch.account)
    scratch.textureIDs[name] = id
    return id
  }

  /// What a section's special blocks read: the block entities of the section and its
  /// neighbours, the blocks of the neighbourhood (a double chest's other half, a conduit's
  /// frame), and a worker's resolver with the snapshot's skins.
  private func specialContext(_ output: inout SectionMesher.Output) -> SpecialContext {
    if let context = output.special { return context }
    if scratch.resolver == nil {
      let resolver = try? VanillaAssets.installed(version: mesher.record.minecraftVersion)
      if let skins = mesher.skins { resolver?.adopt(skins) }
      resolver?.budget = scratch.account
      scratch.resolver = resolver
    }
    var tiles: [SIMD3<Int>: SnapshotTile] = [:]
    let section = SIMD3(origin.x >> 4, origin.y >> 4, origin.z >> 4)
    for dy in -1...1 {
      for dz in -1...1 {
        for dx in -1...1 {
          for tile in mesher.record.tiles(
            inSection: section.x + dx, section.y + dy, section.z + dz)
          {
            tiles[SIMD3(tile.x, tile.y, tile.z)] = tile
          }
        }
      }
    }
    var blocks: [Block] = []
    for ly in -2..<18 {
      for lz in -2..<18 {
        for lx in -2..<18 {
          let p = origin &+ SIMD3(lx, ly, lz)
          let s = state(p)
          guard tables.flags[s] & Tables.empty == 0 else { continue }
          blocks.append(
            Block(x: p.x, y: p.y, z: p.z, material: "stone", rawState: mesher.infos[s].state))
        }
      }
    }
    let context = SpecialContext(
      tiles: tiles,
      animations: Dictionary(
        tiles.values.compactMap { tile in
          tile.animation.map { ("\(tile.x),\(tile.y),\(tile.z)", $0) }
        },
        uniquingKeysWith: { _, last in last }),
      effects: SpecialBlockEffects(
        neighbors: blocks, maxY: mesher.record.capturedBounds.maxY, opaqueStates: []))
    output.special = context
    return context
  }

  /// A quad's colour and light, as the old mesher found them; nil when its cull face is hidden.
  struct Shaded {
    var base: SIMD3<Float>
    var corners: SIMD4<Float>
    var samples: Samples
  }

  private func shaded(_ quad: FlatQuad, at p: SIMD3<Int>, state: Int, flags: UInt16) -> Shaded? {
    if quad.cull >= 0 {
      let n = BlockFace.allCases[Int(quad.cull)].normal
      let q = SIMD3(p.x + Int(n.x), p.y + Int(n.y), p.z + Int(n.z))
      if core.contains(x: q.x, y: q.y, z: q.z) {
        let neighbour = self.state(q)
        let other = tables.flags[neighbour]
        if other & Tables.serverOpaque != 0 { return nil }
        if other & Tables.empty == 0,
          other & Tables.opaqueCube != 0 || (quad.texture == 0 && neighbour == state)
        {
          return nil
        }
      }
    }
    let tint = tint(quad, at: p, state: state, flags: flags)
    return Shaded(
      base: tint * quad.shade, corners: cornerFactors(quad, at: p, flags: flags),
      samples: quad.emissive
        ? Samples(sky: SIMD4(repeating: 16), block: SIMD4(repeating: 16))
        : cornerLight(quad, at: p, state: state, flags: flags))
  }

  private func emit(
    _ quad: FlatQuad, at p: SIMD3<Int>, state: Int, flags: UInt16,
    into output: inout SectionMesher.Output, portalLayers: Int = 0
  ) {
    guard let shaded = shaded(quad, at: p, state: state, flags: flags) else { return }
    let (base, corners, samples) = (shaded.base, shaded.corners, shaded.samples)
    let local = p & 15
    let offset = SIMD3<Float>(Float(local.x), Float(local.y), Float(local.z))
    func vertex(_ i: Int) -> TerrainVertex {
      let position = (quad[position: i] + offset + 8) * TerrainVertex.positionScale
      let color = base * corners[i]
      let sky = samples.sky[i]
      let blockLight = samples.block[i]
      let bright = sky > 15
      let uv = quad[uv: i]
      return TerrainVertex(
        x: Self.unorm16(position.x), y: Self.unorm16(position.y), z: Self.unorm16(position.z),
        texture: quad.texture, u: Self.unit16(uv.x), v: Self.unit16(uv.y),
        r: Self.unit8(color.x), g: Self.unit8(color.y), b: Self.unit8(color.z),
        a: Self.unit8(quad.opacity),
        sky: bright ? TerrainVertex.fullBright : UInt8(max(0, min(240, sky * 16))),
        block: bright ? TerrainVertex.fullBright : UInt8(max(0, min(240, blockLight * 16))),
        flags: (bright ? TerrainVertex.emissive : 0)
          | UInt16(min(31, portalLayers)) << TerrainVertex.portalShift)
    }
    // The diagonal the old mesher split along, by rotating which corner comes first.
    let first = corners[0] + corners[2] > corners[1] + corners[3] ? 1 : 0
    let a = vertex(first)
    let b = vertex((first + 1) & 3)
    let c = vertex((first + 2) & 3)
    let d = vertex((first + 3) & 3)
    func append(_ list: inout [TerrainVertex]) {
      list.append(a)
      list.append(b)
      list.append(c)
      list.append(d)
      if quad.doubleSided {
        for vertex in [a, d, c, b] {
          var back = vertex
          back.flags |= TerrainVertex.backFace
          list.append(back)
        }
      }
    }
    if quad.translucent {
      append(&output.translucent)
    } else if portalLayers > 0 {
      append(&output.portal)
    } else {
      append(&output.opaque)
    }
  }

  /// A block entity's quad, in float positions, with its part: what moves with it and how its
  /// texture scrolls, one part per motion of each block.
  private func emitDetail(
    _ quad: FlatQuad, extras: BakedBlockQuad, owner: String, at p: SIMD3<Int>, state: Int,
    flags: UInt16, into output: inout SectionMesher.Output
  ) {
    guard let shaded = shaded(quad, at: p, state: state, flags: flags) else { return }
    let local = p & 15
    let offset = SIMD3<Float>(Float(local.x), Float(local.y), Float(local.z))
    let motion = extras.motion.map { motion -> ModelMotion in
      var value = motion
      value.pivot += offset
      value.hinge?.pivot += offset
      return value
    }
    let part: UInt16
    do {
      part = try output.detail.part(
        SectionMesher.PartKey(owner: owner, motion: motion, uvScroll: extras.uvScroll))
    } catch {
      // Past the snapshot's part limit: the block is named, by its type, as not drawn whole.
      output.unsupportedNames.insert(
        SectionMesher.unsupportedName(mesher.infos[state].block.blockType, error))
      return
    }
    let order = UInt16(UInt8(bitPattern: Int8(clamping: extras.renderingOrder)))
    if quad.translucent {
      Self.writeDetail(
        quad, shaded: shaded, offset: offset, part: part,
        flags: order << DetailVertex.orderShift, into: &output.detail.translucent)
    } else {
      Self.writeDetail(
        quad, shaded: shaded, offset: offset, part: part,
        flags: order << DetailVertex.orderShift, into: &output.detail.opaque)
    }
  }

  static func writeDetail(
    _ quad: FlatQuad, shaded: Shaded, offset: SIMD3<Float>, part: UInt16, flags: UInt16,
    into list: inout [DetailVertex]
  ) {
    func vertex(_ i: Int) -> DetailVertex {
      let position = quad[position: i] + offset
      let color = shaded.base * shaded.corners[i]
      let sky = shaded.samples.sky[i]
      let bright = sky > 15
      let uv = quad[uv: i]
      return DetailVertex(
        x: position.x, y: position.y, z: position.z, u: uv.x, v: uv.y, texture: quad.texture,
        sky: bright ? TerrainVertex.fullBright : UInt8(max(0, min(240, sky * 16))),
        block: bright
          ? TerrainVertex.fullBright : UInt8(max(0, min(240, shaded.samples.block[i] * 16))),
        r: unit8(color.x), g: unit8(color.y), b: unit8(color.z), a: unit8(quad.opacity),
        part: part, flags: flags | (bright ? DetailVertex.emissive : 0))
    }
    let corners = shaded.corners
    let first = corners[0] + corners[2] > corners[1] + corners[3] ? 1 : 0
    let a = vertex(first)
    let b = vertex((first + 1) & 3)
    let c = vertex((first + 2) & 3)
    let d = vertex((first + 3) & 3)
    list.append(a)
    list.append(b)
    list.append(c)
    list.append(d)
    if quad.doubleSided {
      for vertex in [a, d, c, b] {
        var back = vertex
        back.flags |= DetailVertex.backFace
        list.append(back)
      }
    }
  }

  static func unorm16(_ value: Float) -> UInt16 {
    value.isNaN ? 0 : UInt16(max(0, min(65535, value.rounded())))
  }
  static func unit16(_ value: Float) -> UInt16 { unorm16(value * 65535) }
  static func unit8(_ value: Float) -> UInt8 {
    value.isNaN ? 0 : UInt8(max(0, min(255, (value * 255).rounded())))
  }

  // MARK: Tint (SnapshotEnvironment.tint)

  private func tint(_ quad: FlatQuad, at p: SIMD3<Int>, state: Int, flags: UInt16)
    -> SIMD3<Float>
  {
    if quad.fluid == 2 { return SIMD3(repeating: 1) }
    let water = quad.fluid == 1
    guard quad.tinted || water else {
      return quad.hasColor ? quad.color : SIMD3(repeating: 1)
    }
    if flags & Tables.untintedIndexZero != 0, quad.tintIndex == 0 { return SIMD3(repeating: 1) }
    if flags & Tables.fixedTint != 0 { return tables.tint[state] }
    let kind = water ? 3 : tables.biomeTint[state]
    if kind == 4 { return SIMD3(repeating: 1) }
    var sum = SIMD3<Float>.zero
    var count: Float = 0
    for dz in -1...1 {
      for dx in -1...1 {
        guard let i = index(SIMD3(p.x + dx, p.y, p.z + dz)), states[i] != 0 else { continue }
        let color = tables.colors[Int(biomes[i])]
        switch kind {
        case 3: sum += color.water
        case 2: sum += color.dryFoliage
        case 1: sum += color.foliage
        default: sum += color.grass
        }
        count += 1
      }
    }
    return count > 0 ? sum / count : SIMD3(repeating: 1)
  }

  // MARK: Corner shading (as the old CornerShading.factors computed it)

  // 26.3 BlockModelLighter: a neighbour occludes unless BlockStateBase.isLightPermeable,
  // that is `!solidRender || lightDampening == 0`.
  private func blocksLight(_ p: SIMD3<Int>) -> Bool {
    if let properties = properties(p) {
      return properties.solidRender && properties.lightDampening > 0
    }
    return modelOpaque(p)
  }

  private func shade(_ p: SIMD3<Int>) -> Float {
    properties(p)?.shadeBrightness ?? (modelOpaque(p) ? 0.2 : 1)
  }

  private func cornerFactors(_ quad: FlatQuad, at origin: SIMD3<Int>, flags: UInt16)
    -> SIMD4<Float>
  {
    let unshaded = SIMD4<Float>(repeating: 1)
    guard quad.ambientOcclusion, flags & Tables.lavaCauldron == 0,
      properties(origin)?.lightEmission ?? 0 == 0, quad.shadeFace >= 0
    else {
      return unshaded
    }
    let face = BlockFace.allCases[Int(quad.shadeFace)]
    let n = SIMD3<Int>(Int(face.normal.x), Int(face.normal.y), Int(face.normal.z))
    let exterior =
      quad.shadeExterior
      && (quad.shadeEdgeOnly || properties(origin)?.collisionFull == true)
    let base = origin &+ (exterior ? n : .zero)
    let axes = Self.axes[Int(quad.shadeFace)]
    var values = SIMD4<Float>()
    for (k, corner) in Self.faceCorners[Int(quad.shadeFace)].enumerated() {
      var a = SIMD3<Int>.zero
      var b = SIMD3<Int>.zero
      a[axes.0] = corner[axes.0] < 0.5 ? -1 : 1
      b[axes.1] = corner[axes.1] < 0.5 ? -1 : 1
      let edgeA = base &+ a
      let edgeB = base &+ b
      let diagonal =
        blocksLight(edgeA &+ n) && blocksLight(edgeB &+ n)
        ? shade(base &+ CornerShading.firstNeighbor(face)) : shade(base &+ a &+ b)
      values[k] = (shade(base) + shade(edgeA) + shade(edgeB) + diagonal) / 4
    }
    var result = SIMD4<Float>()
    for (k, uv) in [quad.corner.0, quad.corner.1, quad.corner.2, quad.corner.3].enumerated() {
      result[k] =
        values[0] * (1 - uv.x) * (1 - uv.y) + values[1] * (1 - uv.x) * uv.y
        + values[2] * uv.x * uv.y + values[3] * uv.x * (1 - uv.y)
    }
    return result
  }

  static let faceCorners: [[SIMD3<Float>]] = BlockFace.allCases.map {
    $0.corners(.zero, SIMD3(repeating: 1))
  }
  static let axes: [(Int, Int)] = BlockFace.allCases.map { face in
    let n = SIMD3(Int(face.normal.x), Int(face.normal.y), Int(face.normal.z))
    let found = (0..<3).filter { n[$0] == 0 }
    return (found[0], found[1])
  }
  static let normalAxis: [Int] = BlockFace.allCases.map { face in
    let n = SIMD3(Int(face.normal.x), Int(face.normal.y), Int(face.normal.z))
    return (0..<3).first { n[$0] != 0 }!
  }

  // MARK: Light (SnapshotEnvironment.lightIndex, cornerLight)

  struct Samples {
    var sky: SIMD4<Float>
    var block: SIMD4<Float>
  }

  private func lightIndex(_ quad: FlatQuad, at p: SIMD3<Int>, state: Int, flags: UInt16) -> UInt8 {
    let properties = state == 0 ? nil : tables.light[state]
    if properties?.emissiveRendering == true { return 255 }
    let own = sample(p) ?? 0
    let emission =
      properties?.lightEmission
      ?? (flags & (Tables.lava | Tables.lavaCauldron) != 0 ? 15 : 0)
    let cell = SIMD3(
      p.x + Int(quad.lightCell.x), p.y + Int(quad.lightCell.y), p.z + Int(quad.lightCell.z))
    // A face that looks out of the capture (past its box, or into a section it lacks) shows a
    // cut through the world, whose light beyond is unknown: it is lit as open sky, so cut
    // ground reads as ground, not as a dark fault.
    let cut =
      index(cell).map { states[$0] == 0 || !core.contains(x: cell.x, y: cell.y, z: cell.z) }
      ?? false
    if quad.fluid != 0 {
      let vertical = sample(SIMD3(p.x, p.y + (quad.facesDown ? -1 : 1), p.z)) ?? own
      return UInt8(
        (cut ? 15 : max(Int(own >> 4), Int(vertical >> 4))) * 16
          + max(emission, Int(own & 15), Int(vertical & 15)))
    }
    let neighbor = cut ? 15 << 4 | own & 15 : sample(cell) ?? own
    return UInt8(Int(neighbor >> 4) * 16 + max(emission, Int(neighbor & 15)))
  }

  private func cornerLight(_ quad: FlatQuad, at origin: SIMD3<Int>, state: Int, flags: UInt16)
    -> Samples
  {
    let packed = lightIndex(quad, at: origin, state: state, flags: flags)
    var flat = SIMD2(Float(packed >> 4), Float(packed & 15))
    let properties = state == 0 ? nil : tables.light[state]
    guard quad.ambientOcclusion, !quad.emissive, properties?.lightEmission ?? 0 == 0,
      quad.lightFace >= 0
    else {
      return Samples(sky: SIMD4(repeating: flat.x), block: SIMD4(repeating: flat.y))
    }
    let faceIndex = Int(quad.lightFace)
    let face = BlockFace.allCases[faceIndex]
    let n = SIMD3(Int(face.normal.x), Int(face.normal.y), Int(face.normal.z))
    let exterior =
      quad.lightConstant && (quad.lightOnEdge || properties?.collisionFull == true)
    let base = origin &+ (exterior ? n : .zero)
    let adjacent = origin &+ n
    if !exterior, !(self.properties(adjacent)?.solidRender ?? modelOpaque(adjacent)),
      let value = sample(adjacent)
    {
      flat = SIMD2(Float(value >> 4), Float(value & 15))
    }
    let axes = Self.axes[faceIndex]
    func light(_ p: SIMD3<Int>) -> SIMD2<Float> {
      let value = sample(p) ?? packed
      var result = SIMD2(Float(value >> 4), Float(value & 15))
      if flat.x > 2 || flat.y > 2 {
        if value == 0 { result = flat } else if result.x == 0 { result.x = flat.x }
      }
      return result
    }
    var values: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>) = (
      .zero, .zero, .zero, .zero
    )
    for (k, corner) in Self.faceCorners[faceIndex].enumerated() {
      var a = SIMD3<Int>.zero
      var b = SIMD3<Int>.zero
      a[axes.0] = corner[axes.0] < 0.5 ? -1 : 1
      b[axes.1] = corner[axes.1] < 0.5 ? -1 : 1
      let diagonal =
        blocksLight(base &+ a &+ n) && blocksLight(base &+ b &+ n)
        ? light(base &+ CornerShading.firstNeighbor(face)) : light(base &+ a &+ b)
      let value = (flat + light(base &+ a) + light(base &+ b) + diagonal) / 4
      switch k {
      case 0: values.0 = value
      case 1: values.1 = value
      case 2: values.2 = value
      default: values.3 = value
      }
    }
    var result = Samples(sky: .zero, block: .zero)
    for (k, uv) in [quad.lightCorner.0, quad.lightCorner.1, quad.lightCorner.2, quad.lightCorner.3]
      .enumerated()
    {
      let upper = values.0 * (1 - uv.x) + values.3 * uv.x
      let lower = values.1 * (1 - uv.x) + values.2 * uv.x
      let value = upper * (1 - uv.y) + lower * uv.y
      result.sky[k] = floor(value.x * 16) / 16
      result.block[k] = floor(value.y * 16) / 16
    }
    return result
  }

  // MARK: Fluids (as the old FluidSurface drew them)

  private func fluid(_ p: SIMD3<Int>) -> FluidCell? {
    let s = state(p)
    return tables.flags[s] & Tables.empty != 0 ? nil : tables.fluidCells[s]
  }

  private func mask(_ p: SIMD3<Int>) -> FluidOcclusion? {
    tables.masks[state(p)]?.takeUnretainedValue().mask
  }

  private func height(_ p: SIMD3<Int>, kind: FluidKind) -> Float {
    guard let cell = fluid(p), cell.kind == kind else {
      return modelOpaque(p) || occludes(p) ? -1 : 0
    }
    return fluid(p &+ [0, 1, 0])?.kind == kind ? 1 : cell.ownHeight
  }

  private func cornerHeight(_ p: SIMD3<Int>, dx: Int, dz: Int, kind: FluidKind) -> Float {
    let center = height(p, kind: kind)
    if center >= 1 { return 1 }
    let x = height(p &+ [dx, 0, 0], kind: kind)
    let z = height(p &+ [0, 0, dz], kind: kind)
    if x >= 1 || z >= 1 { return 1 }
    var total: Float = 0
    var weights: Float = 0
    func add(_ value: Float) {
      guard value >= 0 else { return }
      let weight: Float = value >= 0.8 ? 10 : 1
      total += value * weight
      weights += weight
    }
    add(center)
    add(x)
    add(z)
    if x > 0 || z > 0 {
      let diagonal = height(p &+ [dx, 0, dz], kind: kind)
      if diagonal >= 1 { return 1 }
      add(diagonal)
    }
    return weights > 0 ? total / weights : 0
  }

  private func fluidQuads(
    _ p: SIMD3<Int>, fluid: FluidCell, state: Int, flags: UInt16,
    into output: inout SectionMesher.Output
  ) {
    let ownMask = mask(p)
    func covered(_ face: BlockFace) -> Bool {
      if face != .up, ownMask?.covers(face) == true { return true }
      let n = face.normal
      let adjacent = p &+ SIMD3<Int>(Int(n.x), Int(n.y), Int(n.z))
      guard listed(adjacent), core.contains(x: adjacent.x, y: adjacent.y, z: adjacent.z) else {
        return false
      }
      return self.fluid(adjacent)?.kind == fluid.kind
    }
    // Most fluid cells are inside a body of fluid: no face of theirs is drawn, whatever the
    // heights.
    if BlockFace.allCases.allSatisfy(covered) { return }
    let heights = [
      cornerHeight(p, dx: -1, dz: -1, kind: fluid.kind),
      cornerHeight(p, dx: -1, dz: 1, kind: fluid.kind),
      cornerHeight(p, dx: 1, dz: 1, kind: fluid.kind),
      cornerHeight(p, dx: 1, dz: -1, kind: fluid.kind),
    ]
    let tint: SIMD3<Float> = fluid.kind == .water ? SIMD3(63, 118, 228) / 255 : [1, 1, 1]
    func visible(_ face: BlockFace) -> Bool {
      if face != .up, ownMask?.covers(face) == true { return false }
      let n = face.normal
      let adjacent = p &+ SIMD3<Int>(Int(n.x), Int(n.y), Int(n.z))
      guard listed(adjacent), core.contains(x: adjacent.x, y: adjacent.y, z: adjacent.z) else {
        return true
      }
      if self.fluid(adjacent)?.kind == fluid.kind { return false }
      if mask(adjacent)?.covers(
        face.opposite, height: face == .down ? 8.0 / 9 : heights.max()!) == true
      {
        if face != .up || heights.min()! >= 1 { return false }
      }
      return !modelOpaque(adjacent) || (face == .up && heights.min()! < 1)
    }
    let topOffset: Float = visible(.up) ? 0.001 : 0
    let bottomOffset: Float = visible(.down) ? 0.001 : 0
    let textures = tables.fluidTextures
    for face in BlockFace.allCases {
      guard visible(face) else { continue }
      var vertices = face.corners(.zero, SIMD3(repeating: 1))
      for index in vertices.indices {
        let v = vertices[index]
        let corner = v.x < 0.5 ? (v.z < 0.5 ? 0 : 1) : (v.z < 0.5 ? 3 : 2)
        vertices[index].y = v.y > 0.5 ? heights[corner] - topOffset : bottomOffset
        if face == .north { vertices[index].z = 0.001 }
        if face == .south { vertices[index].z = 0.999 }
        if face == .west { vertices[index].x = 0.001 }
        if face == .east { vertices[index].x = 0.999 }
      }
      var uv: [SIMD2<Float>] = [[0, 0], [0, 1], [1, 1], [1, 0]]
      var flowing = false
      if face == .up {
        let flow = flow(p, fluid: fluid)
        if simd_length_squared(flow) > 0.000001 {
          flowing = true
          let angle = atan2(flow.y, flow.x) - Float.pi / 2
          let s = sin(angle) * 0.25
          let c = cos(angle) * 0.25
          uv = [
            [0.5 - c - s, 0.5 - c + s], [0.5 - c + s, 0.5 + c + s],
            [0.5 + c + s, 0.5 + c - s], [0.5 + c - s, 0.5 - c - s],
          ]
        }
      } else if face != .down {
        flowing = true
        uv = vertices.enumerated().map { index, v in
          SIMD2<Float>(index < 2 ? 0 : 0.5, (1 - v.y) * 0.5)
        }
      }
      let shade: Float =
        face == .up ? 1 : face == .down ? 0.5 : face == .east || face == .west ? 0.6 : 0.8
      let texture =
        fluid.kind == .water
        ? (flowing ? textures.1 : textures.0) : (flowing ? textures.3 : textures.2)
      let quad = FlatQuad(
        BakedBlockQuad(
          vertices: vertices, uv: uv, texture: "", cull: nil, shade: shade, tinted: false,
          translucent: fluid.kind == .water, color: tint, doubleSided: face != .down),
        texture: texture, fluid: fluid.kind)
      emit(quad, at: p, state: state, flags: flags, into: &output)
    }
  }

  private func flow(_ p: SIMD3<Int>, fluid: FluidCell) -> SIMD2<Float> {
    var result = SIMD2<Float>.zero
    for direction: SIMD3<Int> in [[-1, 0, 0], [1, 0, 0], [0, 0, -1], [0, 0, 1]] {
      let adjacent = p &+ direction
      var difference: Float = 0
      if let neighbor = self.fluid(adjacent) {
        guard neighbor.kind == fluid.kind else { continue }
        difference = fluid.ownHeight - neighbor.ownHeight
      } else if !modelOpaque(adjacent), let below = self.fluid(adjacent &+ [0, -1, 0]),
        below.kind == fluid.kind
      {
        difference = fluid.ownHeight - (below.ownHeight - 8.0 / 9)
      }
      result += SIMD2<Float>(Float(direction.x), Float(direction.z)) * difference
    }
    return result
  }
}
