import Foundation
import Metal
import Synchronization
import simd

/// How a mesh changes while nothing else does, so a view knows how often to draw it.
struct MeshAnimation: OptionSet, Sendable, Hashable {
  let rawValue: UInt8
  /// Animated textures (water, lava, prismarine): a new picture when the game tick changes.
  static let textures = MeshAnimation(rawValue: 1)
  /// Moving or scrolling parts, glint and end portals: a new picture every frame.
  static let motion = MeshAnimation(rawValue: 2)
}

/// The rebuildable meshes of every snapshot drawn, on the GPU, by mesh key: a section whose key
/// a later snapshot has again (the same blocks, light, biomes and neighbours) is drawn from the
/// mesh already uploaded. Entries a live `MetalSnapshot` holds are pinned (a snapshot lives
/// while a view shows it or a call takes its pictures); the others are let go least recently
/// drawn first while the cache holds more than its budget. A mesh the snapshot's detail budget
/// refused something of is never kept by key: what it draws depends on the rest of its
/// snapshot. Thread-safe.
final class MeshCache: @unchecked Sendable {
  /// The budget for rebuildable meshes: 1 GiB or an eighth of the Mac's memory, whichever is
  /// less.
  static let defaultBudget = min(
    1_073_741_824, Int(clamping: ProcessInfo.processInfo.physicalMemory / 8))

  /// One section's meshes (its terrain and its block entities), or a snapshot's entities and
  /// beams, uploaded into the context's slabs. Its ranges go with it.
  final class Entry: @unchecked Sendable {
    let key: ContentHash?
    let section: MetalSnapshot.Section?
    let details: [MetalSnapshot.Detail]
    let textures: Set<UInt16>
    let unsupported: Set<String>
    /// Whether the snapshot's budget refused something of it (`SectionMesh.limited`).
    let limited: Bool
    /// What it took of its snapshot's budget, paid again by a snapshot that draws it.
    let charges: DetailCharges
    let bytes: Int
    private let slabs: MeshSlabs
    // Holds the made textures its mesher named.
    private let lease: AssetCache.Lease
    // Changed under the cache's lock.
    fileprivate var pins = 0
    fileprivate var lastDrawn: UInt64 = 0

    fileprivate init(
      key: ContentHash?, section: MetalSnapshot.Section?, details: [MetalSnapshot.Detail],
      textures: Set<UInt16>, unsupported: Set<String>, limited: Bool,
      charges: DetailCharges = DetailCharges(), slabs: MeshSlabs, lease: AssetCache.Lease
    ) {
      self.charges = charges
      self.key = key
      self.section = section
      self.details = details
      self.textures = textures
      self.unsupported = unsupported
      self.limited = limited
      self.slabs = slabs
      self.lease = lease
      bytes = (section?.range.length ?? 0) + details.reduce(0) { $0 + $1.range.length }
    }

    deinit {
      if let section { slabs.release(section.range) }
      for detail in details { slabs.release(detail.range) }
    }
  }

  private let lock = NSLock()
  private var entries: [ContentHash: Entry] = [:]
  // Unpinned entries by when they were last drawn, least recent first: a node is stale when its
  // entry went or was drawn (or pinned) since, and is skipped when it comes up.
  private var order = StampHeap()
  private var held = 0
  private var limit: Int
  private var clock: UInt64 = 0

  init(budget: Int = MeshCache.defaultBudget) {
    limit = budget
  }

  /// The bytes the cache may hold in meshes no live snapshot uses.
  var budget: Int {
    get { lock.withLock { limit } }
    set {
      let evicted = lock.withLock {
        limit = max(0, newValue)
        return evictLocked()
      }
      withExtendedLifetime(evicted) {}
    }
  }

  /// The bytes of the meshes kept by key.
  var residentBytes: Int { lock.withLock { held } }
  var count: Int { lock.withLock { entries.count } }

  /// The entry kept for `key`, pinned for the caller (`unpin` when done), or nil.
  func checkOut(_ key: ContentHash) -> Entry? {
    lock.withLock {
      guard let found = entries[key] else { return nil }
      found.pins += 1
      return found
    }
  }

  /// Whether a mesh is kept for `key`.
  func contains(_ key: ContentHash) -> Bool { lock.withLock { entries[key] != nil } }

  /// The bytes kept for `keys`.
  func residentBytes(_ keys: some Sequence<ContentHash>) -> Int {
    lock.withLock { Set(keys).reduce(0) { $0 + (entries[$1]?.bytes ?? 0) } }
  }

  /// Keeps `entry` by its key, unless it has none or was limited; a mesh already kept for the
  /// key stays. Returns the entry kept, pinned for the caller when `pin` (`unpin` when done).
  @discardableResult
  func insert(_ entry: Entry, pin: Bool = false) -> Entry {
    let (kept, evicted) = lock.withLock { () -> (Entry, [Entry]) in
      guard let key = entry.key, !entry.limited else {
        if pin { entry.pins += 1 }
        return (entry, [])
      }
      if let found = entries[key] {
        if pin { found.pins += 1 }
        return (found, [])
      }
      if pin { entry.pins += 1 }
      clock += 1
      entry.lastDrawn = clock
      entries[key] = entry
      order.push(clock, key)
      held += entry.bytes
      return (entry, evictLocked())
    }
    withExtendedLifetime(evicted) {}
    return kept
  }

  func pin(_ list: [Entry]) {
    lock.withLock { for entry in list { entry.pins += 1 } }
  }

  /// Ends one pin of each of `list`, noting them drawn now, and lets go of what the budget no
  /// longer has room for.
  func unpin(_ list: [Entry]) {
    let evicted = lock.withLock { () -> [Entry] in
      clock += 1
      for entry in list {
        entry.pins -= 1
        entry.lastDrawn = clock
        if entry.pins <= 0, let key = entry.key, entries[key] === entry {
          order.push(clock, key)
        }
      }
      compactLocked()
      return evictLocked()
    }
    // The ranges go when the last reference does, outside the lock.
    withExtendedLifetime(evicted) {}
  }

  /// Lets go of every mesh no live snapshot uses.
  func removeUnpinned() {
    let evicted = lock.withLock { () -> [Entry] in
      let unpinned = entries.values.filter { $0.pins <= 0 }
      for entry in unpinned {
        entries[entry.key!] = nil
        held -= entry.bytes
      }
      compactLocked()
      return unpinned
    }
    withExtendedLifetime(evicted) {}
  }

  // Least recently drawn first, unpinned only, until the cache is within its budget: each
  // entry let go costs a pop of the order, not a sort of every entry.
  private func evictLocked() -> [Entry] {
    var evicted: [Entry] = []
    while held > limit, let (stamp, key) = order.pop() {
      guard let entry = entries[key], entry.lastDrawn == stamp, entry.pins <= 0 else { continue }
      entries[key] = nil
      held -= entry.bytes
      evicted.append(entry)
    }
    return evicted
  }

  // Drops stale nodes once they outnumber the entries.
  private func compactLocked() {
    guard order.count > 4 * entries.count + 1024 else { return }
    order = StampHeap()
    for (key, entry) in entries where entry.pins <= 0 { order.push(entry.lastDrawn, key) }
  }
}

/// A binary min-heap of (stamp, key).
struct StampHeap {
  private var nodes: [(stamp: UInt64, key: ContentHash)] = []
  var count: Int { nodes.count }

  mutating func push(_ stamp: UInt64, _ key: ContentHash) {
    nodes.append((stamp, key))
    var child = nodes.count - 1
    while child > 0 {
      let parent = (child - 1) / 2
      guard nodes[child].stamp < nodes[parent].stamp else { break }
      nodes.swapAt(child, parent)
      child = parent
    }
  }

  mutating func pop() -> (UInt64, ContentHash)? {
    guard let first = nodes.first else { return nil }
    let last = nodes.removeLast()
    if !nodes.isEmpty {
      nodes[0] = last
      var parent = 0
      while true {
        let left = parent * 2 + 1
        let right = left + 1
        var least = parent
        if left < nodes.count, nodes[left].stamp < nodes[least].stamp { least = left }
        if right < nodes.count, nodes[right].stamp < nodes[least].stamp { least = right }
        guard least != parent else { break }
        nodes.swapAt(parent, least)
        parent = least
      }
    }
    return (first.stamp, first.key)
  }
}

/// A snapshot's meshes uploaded to the GPU, ready to draw at any time of day and animation
/// tick: what changes with those is uniforms and part poses, never vertices. Its meshes are
/// mesh cache entries, pinned while it lives.
final class MetalSnapshot: @unchecked Sendable {
  /// A section's terrain on the GPU: quads with opaque textures, then cutout quads (textures
  /// with transparent texels), then end portal quads, then translucent quads.
  struct Section {
    let coord: SectionCoord
    let range: MeshSlabs.Range
    let opaqueQuads: Int
    let cutoutQuads: Int
    let portalQuads: Int
    let translucentStart: Int
    let translucentQuads: Int
    var animation: MeshAnimation = []
  }

  /// A detail mesh on the GPU (a section's block entities, or the snapshot's beams and
  /// entities): its opaque quads in runs drawn in order, by rendering order and then opaque
  /// textures before cutout ones, then its translucent quads, and the parts its vertices move
  /// with. Positions are from `origin`, a block position.
  struct Detail {
    struct Run {
      let order: Int
      let cutout: Bool
      let start: Int
      let count: Int
    }
    let origin: SIMD3<Int32>
    let range: MeshSlabs.Range
    let runs: [Run]
    let translucentStart: Int
    let translucentQuads: Int
    let parts: [MeshPart]
    /// The box its vertices reach, at rest, from `origin`, widened by its moving parts' reach.
    let low: SIMD3<Float>
    let high: SIMD3<Float>
    var animation: MeshAnimation = []
  }

  /// What a snapshot reads of its record once, shared by the snapshots a view shows of it while
  /// its sections are meshed.
  struct Shared {
    let environment: SnapshotEnvironment
    /// The sky colour of the biome at the middle of the capture.
    let skyColor: SIMD3<Float>
    let sunAndMoon: SkyTextures

    init(record: SnapshotRecord, context: RenderContext, assets: AssetCache) throws {
      skyColor = SkyParameters.skyColor(record: record, root: assets.root)
      environment = try SnapshotEnvironment(
        record: record, assets: VanillaAssets.installed(version: record.minecraftVersion))
      sunAndMoon = try context.skyTextures(root: assets.root)
    }
  }

  let context: RenderContext
  let record: SnapshotRecord
  let shared: Shared
  var environment: SnapshotEnvironment { shared.environment }
  var skyColor: SIMD3<Float> { shared.skyColor }
  var sunAndMoon: SkyTextures { shared.sunAndMoon }
  let sections: [Section]
  let details: [Detail]
  let textureTable: MTLBuffer
  let assets: AssetCache
  /// Textures that could not be uploaded, drawn magenta, and blocks not drawn whole.
  let unsupported: Set<String>
  /// The meshes it draws, pinned in the context's mesh cache while it lives.
  let entries: [MeshCache.Entry]
  /// The translucent order each renderer keeps for this snapshot, by renderer: they go, with
  /// their index ranges, when the snapshot goes.
  let translucentOrders = Mutex<[ObjectIdentifier: TranslucentOrder]>([:])

  /// Uploads `meshes` and `effects` into the context's slabs and their textures into its
  /// arrays, kept by this snapshot alone. Counted as one mesh buffer and its vertices per mesh
  /// with vertices.
  convenience init(
    record: SnapshotRecord, meshes: [SectionMesh], effects: SnapshotEffects? = nil,
    context: RenderContext, assets: AssetCache
  ) throws {
    let upload = MeshUpload(context: context, assets: assets)
    var entries = try meshes.map { try upload.entry($0) }
    if let effects { entries.append(try upload.entry(effects, record: record, key: nil)) }
    try self.init(record: record, entries: entries, context: context, assets: assets)
  }

  /// Meshes the record's sections and effects with `mesher` and uploads each section as it is
  /// made, so the meshes of the whole snapshot are never held on the CPU at once. Its meshes
  /// are its own, not kept by key.
  convenience init(
    record: SnapshotRecord, mesher: SectionMesher, context: RenderContext, assets: AssetCache
  ) throws {
    let upload = MeshUpload(context: context, assets: assets)
    let made = MeshUpload.Made()
    try mesher.mesh { index, mesh in made.set(index, try upload.entry(mesh)) }
    var entries = made.inOrder
    entries.append(try upload.entry(mesher.effects(), record: record, key: nil))
    try self.init(record: record, entries: entries, context: context, assets: assets)
  }

  /// A snapshot of `entries` (sections in their order, then detail), which it pins.
  init(
    record: SnapshotRecord, entries: [MeshCache.Entry], context: RenderContext,
    assets: AssetCache, shared: Shared? = nil
  ) throws {
    self.context = context
    self.record = record
    self.assets = assets
    self.shared = try shared ?? Shared(record: record, context: context, assets: assets)
    let textures = entries.reduce(into: Set<UInt16>()) { $0.formUnion($1.textures) }
    let prepared = try context.textures.prepare(textures, assets: assets)
    textureTable = prepared.table
    sections = entries.compactMap(\.section)
    details = entries.flatMap(\.details)
    unsupported = entries.reduce(into: prepared.unsupported) { $0.formUnion($1.unsupported) }
    self.entries = entries
    context.meshes.pin(entries)
  }

  deinit { context.meshes.unpin(entries) }

  var vertexBytes: Int { entries.reduce(0) { $0 + $1.bytes } }

  /// How the meshes of `sections` and `details` (indices) change while nothing else does.
  func animation(sections visible: [Int], details visibleDetails: [Int]) -> MeshAnimation {
    var result: MeshAnimation = []
    for index in visible {
      result.formUnion(sections[index].animation)
      if result.contains(.motion) { return result }
    }
    for index in visibleDetails {
      result.formUnion(details[index].animation)
      if result.contains(.motion) { return result }
    }
    return result
  }

  /// The snapshot of `record` through the context's mesh cache: sections whose key is kept are
  /// drawn from the kept mesh; the others are meshed (nearest `nearest` first when given) and
  /// kept. `progress` is handed, from a worker thread, a snapshot of the sections meshed so
  /// far about every `interval` seconds. The entities and beams are kept per record and
  /// `selection`. Without the blocks no section is meshed. Meshing ends with a
  /// `CancellationError` once `stop` says so.
  static func build(
    record: SnapshotRecord, selection: MeshSelection = .everything, library: Bool = false,
    skins: VanillaAssets? = nil,
    context: RenderContext, assets: AssetCache,
    limits: DetailBudget.Limits = DetailBudget.Limits(), nearest: SIMD3<Double>? = nil,
    interval: TimeInterval = 0.1, stop: @Sendable () -> Bool = { false },
    progress: (@Sendable (MetalSnapshot) -> Void)? = nil
  ) throws -> MetalSnapshot {
    let cache = context.meshes
    let mesher = try SectionMesher(
      record: record, assets: assets, library: library, skins: skins, limits: limits)
    let coords = selection.blocks ? mesher.coords : []
    let keys = Self.keys(coords, mesher: mesher)
    let shared = try Shared(record: record, context: context, assets: assets)
    let made = MeshUpload.Made(count: coords.count)
    // Every entry pinned here, unpinned once the snapshot made has pinned them itself.
    var pinned: [MeshCache.Entry] = []
    defer { cache.unpin(pinned) }
    var missing: [Int] = []
    // A kept mesh pays what it took of its own snapshot's budget again, in section order, so
    // the same record draws the same whatever the cache holds.
    var overBudget = false
    for (index, key) in keys.enumerated() {
      if let found = cache.checkOut(key) {
        made.set(index, found)
        pinned.append(found)
        if !found.charges.isEmpty, !mesher.budget.charge(found.charges) { overBudget = true }
      } else {
        missing.append(index)
      }
    }
    if let nearest {
      func distance(_ index: Int) -> Double {
        let c = coords[index]
        let middle = SIMD3(Double(c.x) * 16 + 8, Double(c.y) * 16 + 8, Double(c.z) * 16 + 8)
        return simd_length_squared(middle - nearest)
      }
      missing.sort { (distance($0), $0) < (distance($1), $1) }
    }
    let upload = MeshUpload(context: context, assets: assets)
    let published = Published(interval: interval)
    let order = missing
    try mesher.mesh(order.map { coords[$0] }, replay: false) { position, mesh in
      // A view that no longer shows the record stops its meshing.
      if stop() { throw CancellationError() }
      made.set(order[position], try upload.entry(mesh))
      if let progress, published.due() {
        progress(
          try MetalSnapshot(
            record: record, entries: made.inOrder, context: context, assets: assets,
            shared: shared))
      }
    }
    var missed = Set(missing)
    // Past the budget, which items were refused depended on which thread asked first and on
    // what the cache held: every section that took anything of it is drawn again in section
    // order against a fresh budget, a kept mesh by paying its charges when they fit, any other
    // by meshing it again (as `SectionMesher.mesh` replays).
    if overBudget || order.contains(where: { made.entry($0)?.limited == true }) {
      let fresh = DetailBudget(limits)
      mesher.charge(to: fresh)
      for index in coords.indices {
        guard let entry = made.entry(index), entry.limited || !entry.charges.isEmpty else {
          continue
        }
        if !missed.contains(index), !entry.limited, fresh.charge(entry.charges) { continue }
        made.set(index, try upload.entry(mesher.mesh(coords[index], budget: fresh)))
        missed.insert(index)
      }
    }
    var entries: [MeshCache.Entry] = []
    entries.reserveCapacity(coords.count + 1)
    for index in coords.indices {
      guard var entry = made.entry(index) else { continue }
      if missed.contains(index) {
        entry = cache.insert(entry, pin: true)
        pinned.append(entry)
      }
      entries.append(entry)
    }
    let effectsKey = Self.effectsKey(
      record, tick: mesher.tick, library: library, limits: limits, selection: selection)
    let effects =
      try cache.checkOut(effectsKey)
      ?? cache.insert(
        try upload.entry(mesher.effects(selection), record: record, key: effectsKey), pin: true)
    pinned.append(effects)
    entries.append(effects)
    return try MetalSnapshot(
      record: record, entries: entries, context: context, assets: assets, shared: shared)
  }

  /// The mesh keys of `coords`, worked out on every core.
  static func keys(_ coords: [SectionCoord], mesher: SectionMesher) -> [ContentHash] {
    let keys = MeshUpload.Keys(count: coords.count)
    let workers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, coords.count / 64))
    DispatchQueue.concurrentPerform(iterations: workers) { worker in
      var index = worker
      while index < coords.count {
        keys.set(index, mesher.key(coords[index]))
        index += workers
      }
    }
    return keys.all
  }

  /// The key of a record's entities and beams: the record itself, the tick they are posed at
  /// and how it is meshed, under which detail limits, with which of them selected.
  static func effectsKey(
    _ record: SnapshotRecord, tick: Int, library: Bool,
    limits: DetailBudget.Limits = DetailBudget.Limits(), selection: MeshSelection = .everything
  ) -> ContentHash {
    let budget = DetailBudget.Kind.allCases.map { String(limits.value($0)) }.joined(separator: ",")
    return ContentHash(
      of: Array(
        "effects|\(SectionMesher.meshVersion)|\(record.renderIdentity)|\(tick)|\(library)|\(budget)\(selection.key)"
          .utf8))
  }

  // Whether a partial snapshot is due.
  private final class Published: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    let interval: TimeInterval
    init(interval: TimeInterval) { self.interval = interval }
    func due() -> Bool {
      lock.withLock {
        let now = Date()
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
      }
    }
  }
}

/// Uploads meshes into the context's slabs as mesh cache entries: each one's vertices written
/// straight into its slab range in drawing order. Usable from any thread.
final class MeshUpload: @unchecked Sendable {
  let context: RenderContext
  let assets: AssetCache
  private let lock = NSLock()
  // Each texture's facts asked of the asset cache once per upload.
  private var facts: [UInt16: (opaque: Bool, animated: Bool)] = [:]

  init(context: RenderContext, assets: AssetCache) {
    self.context = context
    self.assets = assets
  }

  /// Entries by index, from any thread.
  final class Made: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [MeshCache.Entry?]
    init(count: Int = 0) {
      entries = Array(repeating: nil, count: count)
    }
    /// An entry for `index`; one set again replaces the earlier one.
    func set(_ index: Int, _ entry: MeshCache.Entry) {
      lock.withLock {
        while entries.count <= index { entries.append(nil) }
        entries[index] = entry
      }
    }
    func entry(_ index: Int) -> MeshCache.Entry? {
      lock.withLock { index < entries.count ? entries[index] : nil }
    }
    var inOrder: [MeshCache.Entry] { lock.withLock { entries.compactMap { $0 } } }
  }

  final class Keys: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [ContentHash?]
    init(count: Int) { keys = Array(repeating: nil, count: count) }
    func set(_ index: Int, _ key: ContentHash) { lock.withLock { keys[index] = key } }
    var all: [ContentHash] { lock.withLock { keys.map { $0! } } }
  }

  private func facts(_ ids: Set<UInt16>) -> [UInt16: (opaque: Bool, animated: Bool)] {
    let known = lock.withLock { facts }
    var table = known
    for id in ids where table[id] == nil {
      let texture = assets.texture(id)
      table[id] = (texture.opaque, texture.animated)
    }
    if table.count > known.count {
      lock.withLock { facts.merge(table) { old, _ in old } }
    }
    return table
  }

  /// A section's mesh as an entry under its key.
  func entry(_ mesh: SectionMesh) throws -> MeshCache.Entry {
    var ranges: [MeshSlabs.Range] = []
    do {
      let origin = SIMD3<Int32>(mesh.coord.x * 16, mesh.coord.y * 16, mesh.coord.z * 16)
      var textures = Set<UInt16>()
      var details: [MetalSnapshot.Detail] = []
      for detail in mesh.details {
        guard let made = try upload(detail, origin: origin, textures: &textures) else { continue }
        ranges.append(made.range)
        details.append(made)
      }
      let section = try upload(mesh, textures: &textures)
      if let section { ranges.append(section.range) }
      return MeshCache.Entry(
        key: mesh.key, section: section, details: details, textures: textures,
        unsupported: mesh.unsupported, limited: mesh.limited, charges: mesh.charges,
        slabs: context.slabs,
        lease: mesh.madeTextures)
    } catch {
      for range in ranges { context.slabs.release(range) }
      throw error
    }
  }

  /// The snapshot's beams and entities, positioned from its first section's first cell.
  func entry(_ effects: SnapshotEffects, record: SnapshotRecord, key: ContentHash?) throws
    -> MeshCache.Entry
  {
    var ranges: [MeshSlabs.Range] = []
    do {
      let origin = SIMD3<Int32>(record.origin.x * 16, record.origin.y * 16, record.origin.z * 16)
      var textures = Set<UInt16>()
      var details: [MetalSnapshot.Detail] = []
      for mesh in effects.meshes {
        guard let made = try upload(mesh, origin: origin, textures: &textures) else { continue }
        ranges.append(made.range)
        details.append(made)
      }
      return MeshCache.Entry(
        key: key, section: nil, details: details, textures: textures,
        unsupported: effects.unsupported, limited: effects.limited, slabs: context.slabs,
        lease: effects.madeTextures)
    } catch {
      for range in ranges { context.slabs.release(range) }
      throw error
    }
  }

  private func upload(_ mesh: SectionMesh, textures: inout Set<UInt16>) throws
    -> MetalSnapshot.Section?
  {
    let terrain = mesh.terrain
    guard !terrain.isEmpty else { return nil }
    let portal = mesh.portalStart
    let start = mesh.translucentStart
    guard portal >= 0, portal <= start, start <= terrain.count, portal % 4 == 0,
      start % 4 == 0, terrain.count % 4 == 0
    else { throw RenderError.allocation("a mesh whose groups do not split into quads") }
    var ids = Set<UInt16>()
    for vertex in terrain { ids.insert(vertex.texture) }
    let table = facts(ids)
    let size = MemoryLayout<TerrainVertex>.stride
    let range = try context.slabs.allocate(terrain.count * size)
    let target = range.buffer.contents().advanced(by: range.offset).bindMemory(
      to: TerrainVertex.self, capacity: terrain.count)
    var written = 0
    var solid = 0
    terrain.withUnsafeBufferPointer { source in
      for pass in [true, false] {
        for quad in stride(from: 0, to: portal, by: 4)
        where table[source[quad].texture]?.opaque == pass {
          (target + written).update(from: source.baseAddress! + quad, count: 4)
          written += 4
        }
        if pass { solid = written / 4 }
      }
      (target + written).update(
        from: source.baseAddress! + portal, count: terrain.count - portal)
    }
    RendererCounters.counted(.meshBuffersAllocated)
    RendererCounters.counted(.verticesWritten, terrain.count)
    textures.formUnion(ids)
    var animation: MeshAnimation = ids.contains { table[$0]?.animated == true } ? .textures : []
    if start > portal { animation.insert(.motion) }
    return MetalSnapshot.Section(
      coord: mesh.coord, range: range, opaqueQuads: solid, cutoutQuads: portal / 4 - solid,
      portalQuads: (start - portal) / 4, translucentStart: start / 4,
      translucentQuads: (terrain.count - start) / 4, animation: animation)
  }

  private func upload(
    _ mesh: DetailMesh, origin: SIMD3<Int32>, textures: inout Set<UInt16>
  ) throws -> MetalSnapshot.Detail? {
    let vertices = mesh.vertices
    guard !vertices.isEmpty else { return nil }
    let start = mesh.translucentStart
    guard start >= 0, start <= vertices.count, start % 4 == 0, vertices.count % 4 == 0,
      vertices.allSatisfy({ Int($0.part) <= mesh.parts.count })
    else { throw RenderError.allocation("a detail mesh whose groups do not split into quads") }
    var ids = Set<UInt16>()
    var low = SIMD3<Float>(repeating: .infinity)
    var high = SIMD3<Float>(repeating: -.infinity)
    var glint = false
    for vertex in vertices {
      ids.insert(vertex.texture)
      guard vertex.position.x.isFinite, vertex.position.y.isFinite, vertex.position.z.isFinite
      else { throw RenderError.allocation("a detail vertex at no place") }
      low = simd_min(low, vertex.position)
      high = simd_max(high, vertex.position)
      if vertex.flags & (DetailVertex.glint | DetailVertex.armorGlint | DetailVertex.shieldGlint)
        != 0
      {
        glint = true
      }
    }
    // A moving part keeps its vertices within a ball round its pivot (`PartPoses`): a
    // rotation keeps their distance from it, a hinge's child turn adds the distance between
    // the two pivots, and the pivot itself moves by the bob or a keyframe's translation.
    let corners = [low, high].flatMap { x in
      [low, high].flatMap { y in [low, high].map { z in SIMD3(x.x, y.y, z.z) } }
    }
    func farthest(from point: SIMD3<Float>) -> Float {
      corners.map { simd_length($0 - point) }.max() ?? 0
    }
    var reachLow = low
    var reachHigh = high
    for part in mesh.parts {
      guard let motion = part.motion else { continue }
      var radius = farthest(from: motion.pivot)
      if let hinge = motion.hinge {
        radius = max(
          radius, farthest(from: hinge.pivot) + simd_length(hinge.pivot - motion.pivot))
      }
      let moved = max(
        abs(motion.bob), motion.keyframes?.map { simd_length($0.translation) }.max() ?? 0)
      radius += moved + 1
      guard radius.isFinite, motion.pivot.x.isFinite, motion.pivot.y.isFinite,
        motion.pivot.z.isFinite
      else { continue }
      reachLow = simd_min(reachLow, motion.pivot - radius)
      reachHigh = simd_max(reachHigh, motion.pivot + radius)
    }
    low = reachLow
    high = reachHigh
    let table = facts(ids)
    // Runs of the opaque group by rendering order, opaque textures before cutout ones.
    func order(_ vertex: DetailVertex) -> Int {
      Int(Int8(bitPattern: UInt8(truncatingIfNeeded: vertex.flags >> DetailVertex.orderShift)))
    }
    var keyed: [(order: Int, cutout: Bool, quad: Int)] = []
    keyed.reserveCapacity(start / 4)
    for quad in stride(from: 0, to: start, by: 4) {
      let vertex = vertices[quad]
      keyed.append((order(vertex), table[vertex.texture]?.opaque != true, quad))
    }
    keyed.sort {
      ($0.order, $0.cutout ? 1 : 0, $0.quad) < ($1.order, $1.cutout ? 1 : 0, $1.quad)
    }
    let size = MemoryLayout<DetailVertex>.stride
    let range = try context.slabs.allocate(vertices.count * size)
    let target = range.buffer.contents().advanced(by: range.offset).bindMemory(
      to: DetailVertex.self, capacity: vertices.count)
    var runs: [MetalSnapshot.Detail.Run] = []
    vertices.withUnsafeBufferPointer { source in
      for (written, entry) in keyed.enumerated() {
        (target + written * 4).update(from: source.baseAddress! + entry.quad, count: 4)
        if let last = runs.last, last.order == entry.order, last.cutout == entry.cutout {
          runs[runs.count - 1] = MetalSnapshot.Detail.Run(
            order: last.order, cutout: last.cutout, start: last.start, count: last.count + 1)
        } else {
          runs.append(
            MetalSnapshot.Detail.Run(
              order: entry.order, cutout: entry.cutout, start: written, count: 1))
        }
      }
      (target + start).update(from: source.baseAddress! + start, count: vertices.count - start)
    }
    RendererCounters.counted(.meshBuffersAllocated)
    RendererCounters.counted(.verticesWritten, vertices.count)
    textures.formUnion(ids)
    var animation: MeshAnimation = ids.contains { table[$0]?.animated == true } ? .textures : []
    if glint || mesh.parts.contains(where: { $0.motion != nil || $0.uvScroll != nil }) {
      animation.insert(.motion)
    }
    return MetalSnapshot.Detail(
      origin: origin, range: range, runs: runs, translucentStart: start / 4,
      translucentQuads: (vertices.count - start) / 4, parts: mesh.parts, low: low, high: high,
      animation: animation)
  }
}
