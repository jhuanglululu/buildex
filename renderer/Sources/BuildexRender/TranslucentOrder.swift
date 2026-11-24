import Foundation
import Metal
import simd

/// The order one renderer draws a snapshot's translucent quads in, back to front, kept from
/// picture to picture.
///
/// - Sections with translucent quads in view are drawn back to front by their centre (squared
///   distance in perspective, distance along the view in orthographic), worked out every
///   picture: a few thousand at most.
/// - A section's translucent quads are kept sorted by centroid, farthest first, in an index
///   range of their own with the depth of each, and sorted again only when the camera crosses a
///   threshold (`needsSort`). A sort writes indices only, never a vertex.
/// - Translucent detail quads are items: a still quad on its own; the quads that move or scroll
///   with one part, or glint, together by texture, at the middle of their box where the part
///   puts it, drawn in the order they were built. An item whose middle is in a translucent
///   section in view splits that section's quads at its depth, found by a binary search over
///   the depths the section was sorted with; any other goes between sections by its depth,
///   after each translucent section next to it that it is in front of (a plane of the section's
///   box between them with the camera on the item's side) and before the others next to it.
///   Items are placed every picture: their parts move.
///
/// Not thread-safe: one renderer draws one picture at a time with it.
final class TranslucentOrder {
  /// Where quads are sorted from.
  struct Viewpoint: Equatable {
    var position: SIMD3<Double>
    var forward: SIMD3<Float>
    var orthographic: Bool

    init(_ camera: RenderCamera) {
      position = camera.position
      forward = camera.forward
      orthographic = camera.orthographic
    }

    init(position: SIMD3<Double>, forward: SIMD3<Float>, orthographic: Bool) {
      self.position = position
      self.forward = forward
      self.orthographic = orthographic
    }

    /// The block the camera is in.
    var cell: SIMD3<Double> { floor(position) }

    /// How far a point is, to order translucent quads as the old renderer did: squared
    /// distance in perspective, along the view in orthographic. Never NaN.
    func depth(_ point: SIMD3<Double>) -> Float {
      let delta = SIMD3<Float>(point - position)
      let depth = orthographic ? simd_dot(delta, forward) : simd_length_squared(delta)
      return depth.isNaN ? .infinity : depth
    }
  }

  /// Within this distance of a section's centre, a perspective camera sorts the section again
  /// when it moves into another block.
  static let nearDistance: Double = 48
  /// Farther away, when the direction to the section's centre turns more than 2° or its
  /// distance changes by more than 4%.
  static let farTurnDegrees: Double = 2
  static let farDistanceChange: Double = 0.04
  /// An orthographic camera sorts again when its view turns more than 0.5°.
  static let orthographicTurnDegrees: Double = 0.5

  /// Whether a section whose centre is `center`, sorted from `sorted`, is to be sorted again
  /// for a camera at `now`.
  static func needsSort(sorted: Viewpoint?, now: Viewpoint, center: SIMD3<Double>) -> Bool {
    guard let sorted, sorted.orthographic == now.orthographic else { return true }
    if now.orthographic {
      let a = SIMD3<Double>(sorted.forward)
      let b = SIMD3<Double>(now.forward)
      let lengths = simd_length(a) * simd_length(b)
      guard lengths > 0 else { return a != b }
      return simd_dot(a, b) < cos(orthographicTurnDegrees * .pi / 180) * lengths
    }
    let toCenter = center - now.position
    let distance = simd_length(toCenter)
    if distance <= nearDistance { return sorted.cell != now.cell }
    let before = center - sorted.position
    let beforeDistance = simd_length(before)
    guard beforeDistance > 0 else { return true }
    if abs(distance - beforeDistance) > beforeDistance * farDistanceChange { return true }
    return simd_dot(toCenter, before) < cos(farTurnDegrees * .pi / 180) * distance * beforeDistance
  }

  /// One draw of the translucent pass: a run of a section's sorted quads (indices from `start`
  /// in its own range), or a run of detail quads (indices from `start` in the picture's detail
  /// order).
  enum Draw: Equatable {
    case section(Int, start: Int, count: Int)
    case detail(Int, start: Int, count: Int)
  }

  /// What a picture draws in its translucent pass, in order, and the detail indices its detail
  /// draws read.
  struct Plan {
    var draws: [Draw] = []
    var detailIndices: [UInt32] = []
    /// Sections sorted again for this picture, and the indices that wrote.
    var sectionsSorted = 0
    var indicesWritten = 0
    /// Sections whose order is being worked out for this camera, drawn meanwhile in the order
    /// they had.
    var pendingSorts = 0
    /// Index ranges a deferred sort replaced: the frames in flight may still read them, so they
    /// are released once this picture's commands complete.
    var retired: [MeshSlabs.Range] = []
  }

  // One section's quads, kept sorted. Its index range goes with it.
  fileprivate final class Sorted: @unchecked Sendable {
    let slabs: MeshSlabs
    var range: MeshSlabs.Range
    /// Each translucent quad's centroid, from the section's origin, in the mesh's order.
    let centroids: [SIMD3<Float>]
    /// The depth of the quad at each place of the sorted order, from `viewpoint`.
    var depths: [Float]
    var viewpoint: Viewpoint?
    /// The mesh range the indices point into, to know the section again in another snapshot.
    let mesh: MeshSlabs.Range
    // A sort made on the sorting queue, waiting to be swapped in whole; whether one is asked.
    private let lock = NSLock()
    private var done: (range: MeshSlabs.Range, depths: [Float], viewpoint: Viewpoint)?
    private var failed = false
    private(set) var asked = false

    init(
      slabs: MeshSlabs, range: MeshSlabs.Range, centroids: [SIMD3<Float>], mesh: MeshSlabs.Range
    ) {
      self.slabs = slabs
      self.range = range
      self.centroids = centroids
      self.mesh = mesh
      depths = Array(repeating: 0, count: centroids.count)
    }

    func ask() { asked = true }

    func finish(_ range: MeshSlabs.Range, _ depths: [Float], _ viewpoint: Viewpoint) {
      let replaced = lock.withLock {
        defer { done = (range, depths, viewpoint) }
        return done?.range
      }
      if let replaced { slabs.release(replaced) }
    }

    /// A sort that could not get a range: the section is asked for again.
    func failSort() { lock.withLock { failed = true } }

    /// The finished sort, if any, swapped in; returns the range it replaced.
    func swapIn() -> MeshSlabs.Range? {
      let (finished, didFail) = lock.withLock {
        () -> ((MeshSlabs.Range, [Float], Viewpoint)?, Bool) in
        defer {
          done = nil
          failed = false
        }
        return (done, failed)
      }
      if didFail { asked = false }
      guard let finished else { return nil }
      let old = range
      range = finished.0
      depths = finished.1
      viewpoint = finished.2
      asked = false
      return old
    }

    deinit {
      slabs.release(range)
      if let done { slabs.release(done.range) }
    }
  }

  // A detail mesh's translucent quads as items, made once.
  private struct Items {
    /// Each item's quads (from the mesh's first vertex, in quads), item after item.
    var quads: [UInt32] = []
    var items: [Item] = []
  }
  private struct Item {
    var start: Int
    var count: Int
    /// The middle of its quads at rest, from the mesh's origin.
    var middle: SIMD3<Float>
    /// The part that moves it, or 0.
    var part: Int
  }

  let slabs: MeshSlabs
  private var sorted: [Int: Sorted] = [:]
  private var items: [Int: Items] = [:]

  /// Whether quads are sorted front to back (wrong; for the parity harness's fault test).
  let frontToBack: Bool

  /// Where sorts past a threshold run, when they are not made in place: a view with frames in
  /// flight draws the order it has until a sort made on this queue is swapped in whole, then
  /// is told to draw again (`sorted`).
  struct Deferred {
    var queue: DispatchQueue
    var sorted: @Sendable () -> Void
  }
  let deferred: Deferred?

  init(slabs: MeshSlabs, frontToBack: Bool = false, deferred: Deferred? = nil) {
    self.slabs = slabs
    self.frontToBack = frontToBack
    self.deferred = deferred
  }

  /// Takes the orders `other` kept for the sections and detail meshes of `old` that `new` draws
  /// too (the same mesh ranges), so a view showing a later snapshot of mostly the same meshes
  /// sorts only what is new.
  func adopt(from other: TranslucentOrder, old: MetalSnapshot, new: MetalSnapshot) {
    guard other !== self, other.slabs === slabs else { return }
    var sectionAt: [ObjectIdentifier: [Int: Int]] = [:]
    for (index, section) in new.sections.enumerated() {
      sectionAt[ObjectIdentifier(section.range.buffer), default: [:]][section.range.offset] = index
    }
    for (index, entry) in other.sorted {
      guard index < old.sections.count,
        let at = sectionAt[ObjectIdentifier(entry.mesh.buffer)]?[entry.mesh.offset],
        sorted[at] == nil
      else { continue }
      sorted[at] = entry
      other.sorted[index] = nil
    }
    var detailAt: [ObjectIdentifier: [Int: Int]] = [:]
    for (index, detail) in new.details.enumerated() {
      detailAt[ObjectIdentifier(detail.range.buffer), default: [:]][detail.range.offset] = index
    }
    for (index, made) in other.items where index < old.details.count {
      let range = old.details[index].range
      guard let at = detailAt[ObjectIdentifier(range.buffer)]?[range.offset], items[at] == nil
      else { continue }
      items[at] = made
    }
  }

  /// Index bytes kept for sorted sections.
  var indexBytes: Int { sorted.values.reduce(0) { $0 + $1.range.length } }

  /// The translucent pass of a picture of `snapshot` from `camera`: `sections` and `details`
  /// are the indices in the snapshot of those in view; `partBases[i]` is where the poses of
  /// `details[i]`'s parts start in `poses`. Sections whose order crossed a threshold are sorted
  /// again first.
  func plan(
    _ snapshot: MetalSnapshot, camera: RenderCamera, sections: [Int], details: [Int],
    partBases: [Int], poses: [PartPoses.State]
  ) throws -> Plan {
    let now = Viewpoint(camera)
    var plan = Plan()
    // Sections back to front by centre; equal ones bottom first, then by z and x.
    var ordered: [(section: Int, depth: Float)] = []
    var asked: [(Sorted, MetalSnapshot.Section, Float)] = []
    for index in sections where snapshot.sections[index].translucentQuads > 0 {
      let section = snapshot.sections[index]
      let order = try sortedSection(index, section)
      let center = Self.center(section.coord)
      if deferred != nil, let replaced = order.swapIn() { plan.retired.append(replaced) }
      if Self.needsSort(sorted: order.viewpoint, now: now, center: center) {
        if deferred == nil {
          plan.indicesWritten += Self.sort(
            order, section: section, from: now, frontToBack: frontToBack)
          plan.sectionsSorted += 1
        } else {
          plan.pendingSorts += 1
          if !order.asked {
            order.ask()
            asked.append((order, section, now.depth(center)))
          }
        }
      }
      ordered.append((index, now.depth(center)))
    }
    if let deferred, !asked.isEmpty {
      // Nearest first; each sort writes a range of its own, swapped in by a later picture.
      let front = frontToBack
      let jobs = asked.sorted(by: { $0.2 < $1.2 }).map { ($0.0, $0.1) }
      // One job for the frame's sorts, nearest first; the view hears of each as it finishes.
      deferred.queue.async {
        for (done, (order, section)) in jobs.enumerated() {
          guard let range = try? order.slabs.allocate(order.centroids.count * 24) else {
            // Asked again by a later picture.
            order.failSort()
            continue
          }
          let depths = Self.write(
            order.centroids, section: section, from: now, into: range, frontToBack: front)
          order.finish(range, depths, now)
          if done % 32 == 31 || done == jobs.count - 1 { deferred.sorted() }
        }
      }
    }
    ordered.sort { a, b in
      guard a.depth == b.depth else { return a.depth > b.depth }
      let p = snapshot.sections[a.section].coord
      let q = snapshot.sections[b.section].coord
      return (p.y, p.z, p.x) < (q.y, q.z, q.x)
    }
    var slot: [SectionCoord: Int] = [:]
    for (k, entry) in ordered.enumerated() { slot[snapshot.sections[entry.section].coord] = k }

    // Items, placed in a section in view or between sections.
    typealias Placed = (detail: Int, item: Int, depth: Float, split: Int)
    var inside = [[Placed]](repeating: [], count: ordered.count)
    var loose: [Placed] = []
    for (position, index) in details.enumerated() {
      let detail = snapshot.details[index]
      guard detail.translucentQuads > 0 else { continue }
      let made = try itemsOf(index, detail)
      let origin = SIMD3<Double>(detail.origin)
      for (number, item) in made.items.enumerated() {
        var middle = SIMD4(item.middle, 1)
        let pose = partBases[position] + item.part - 1
        if item.part > 0, pose < poses.count { middle = poses[pose].transform * middle }
        let world = origin + SIMD3<Double>(Double(middle.x), Double(middle.y), Double(middle.z))
        if let k = Self.coord(world).flatMap({ slot[$0] }),
          let viewpoint = sorted[ordered[k].section]?.viewpoint,
          let order = sorted[ordered[k].section]
        {
          let depth = viewpoint.depth(world)
          inside[k].append((index, number, depth, Self.split(order.depths, depth)))
        } else {
          let depth = now.depth(world)
          loose.append(
            (index, number, depth, place(world, depth: depth, ordered: ordered, slot: slot, now)))
        }
      }
    }
    func earlier(_ a: Placed, _ b: Placed) -> Bool {
      a.depth == b.depth ? (a.detail, a.item) < (b.detail, b.item) : a.depth > b.depth
    }
    loose.sort { a, b in a.split == b.split ? earlier(a, b) : a.split < b.split }

    func emit(_ placed: Placed) {
      let made = items[placed.detail]!
      let item = made.items[placed.item]
      let start = plan.detailIndices.count
      for quad in made.quads[item.start..<(item.start + item.count)] {
        let first = quad * 4
        plan.detailIndices += [first, first + 1, first + 2, first, first + 2, first + 3]
      }
      let count = plan.detailIndices.count - start
      if case .detail(let detail, let from, let length) = plan.draws.last,
        detail == placed.detail, from + length == start
      {
        plan.draws[plan.draws.count - 1] = .detail(detail, start: from, count: length + count)
      } else {
        plan.draws.append(.detail(placed.detail, start: start, count: count))
      }
    }
    var next = 0
    for (k, entry) in ordered.enumerated() {
      while next < loose.count, loose[next].split <= k {
        emit(loose[next])
        next += 1
      }
      let quads = snapshot.sections[entry.section].translucentQuads
      var at = 0
      for placed in inside[k].sorted(by: earlier) {
        if placed.split > at {
          plan.draws.append(.section(entry.section, start: at * 6, count: (placed.split - at) * 6))
          at = placed.split
        }
        emit(placed)
      }
      if at < quads {
        plan.draws.append(.section(entry.section, start: at * 6, count: (quads - at) * 6))
      }
    }
    while next < loose.count {
      emit(loose[next])
      next += 1
    }
    return plan
  }

  // Where an item in no translucent section in view goes among the sections (before the
  // section at the place returned): after those farther by their centre, moved, if need be,
  // so that it comes after each translucent section next to it that it is in front of and
  // before each it is behind. An item is in front of a section's box when some plane of the box
  // between them has the camera on the item's side.
  private func place(
    _ world: SIMD3<Double>, depth: Float, ordered: [(section: Int, depth: Float)],
    slot: [SectionCoord: Int], _ now: Viewpoint
  ) -> Int {
    var low = 0
    var high = ordered.count
    while low < high {
      let middle = (low + high) / 2
      if ordered[middle].depth >= depth { low = middle + 1 } else { high = middle }
    }
    let base = low
    guard let cell = Self.coord(world) else { return base }
    var earliest = 0
    var latest = ordered.count
    for dz in Int32(-1)...1 {
      for dy in Int32(-1)...1 {
        for dx in Int32(-1)...1 {
          let coord = SectionCoord(x: cell.x &+ dx, y: cell.y &+ dy, z: cell.z &+ dz)
          guard let k = slot[coord] else { continue }
          if Self.inFront(world, of: coord, now) {
            earliest = max(earliest, k + 1)
          } else {
            latest = min(latest, k)
          }
        }
      }
    }
    return earliest <= latest ? min(max(base, earliest), latest) : base
  }

  private static func inFront(_ point: SIMD3<Double>, of coord: SectionCoord, _ now: Viewpoint)
    -> Bool
  {
    let low = SIMD3<Double>(Double(coord.x), Double(coord.y), Double(coord.z)) * 16
    let high = low + 16
    for axis in 0..<3 {
      if point[axis] < low[axis] {
        if now.orthographic ? now.forward[axis] > 0 : now.position[axis] < low[axis] {
          return true
        }
      } else if point[axis] > high[axis] {
        if now.orthographic ? now.forward[axis] < 0 : now.position[axis] > high[axis] {
          return true
        }
      }
    }
    return false
  }

  /// The index range a section's sorted quads are in.
  func indexRange(_ section: Int) -> MeshSlabs.Range? { sorted[section]?.range }

  /// The camera a section was last sorted from.
  func viewpoint(_ section: Int) -> Viewpoint? { sorted[section]?.viewpoint }

  // A section's sorted order, made (unsorted) the first time it is asked for.
  private func sortedSection(_ index: Int, _ section: MetalSnapshot.Section) throws -> Sorted {
    if let found = sorted[index] { return found }
    let quads = section.translucentQuads
    // Vertex numbers are 32 bits.
    guard section.translucentStart >= 0, quads > 0,
      (section.translucentStart + quads) <= Int(UInt32.max / 4),
      (section.translucentStart + quads) * 4 * MemoryLayout<TerrainVertex>.stride
        <= section.range.length
    else { throw RenderError.allocation("a translucent order for \(quads) quads") }
    let vertices = section.range.buffer.contents().advanced(by: section.range.offset)
      .assumingMemoryBound(to: TerrainVertex.self)
    var centroids: [SIMD3<Float>] = []
    centroids.reserveCapacity(quads)
    for quad in section.translucentStart..<(section.translucentStart + quads) {
      var sum = SIMD3<Float>.zero
      for corner in 0..<4 { sum += vertices[quad * 4 + corner].position }
      centroids.append(sum / 4)
    }
    let made = Sorted(
      slabs: slabs, range: try slabs.allocate(quads * 24), centroids: centroids,
      mesh: section.range)
    if deferred != nil {
      // Drawn in the mesh's order until its first sort is swapped in.
      let target = made.range.buffer.contents().advanced(by: made.range.offset)
        .bindMemory(to: UInt32.self, capacity: quads * 6)
      let first = UInt32(section.translucentStart)
      for quad in 0..<UInt32(quads) {
        let base = (first + quad) * 4
        let at = Int(quad) * 6
        target[at] = base
        target[at + 1] = base + 1
        target[at + 2] = base + 2
        target[at + 3] = base
        target[at + 4] = base + 2
        target[at + 5] = base + 3
      }
    }
    sorted[index] = made
    return made
  }

  // Sorts a section's quads farthest first from `viewpoint` (equal ones in mesh order) and
  // writes their indices: six per quad, nothing else. Returns the indices written.
  @discardableResult
  private static func sort(
    _ order: Sorted, section: MetalSnapshot.Section, from viewpoint: Viewpoint,
    frontToBack: Bool = false
  ) -> Int {
    order.depths = write(
      order.centroids, section: section, from: viewpoint, into: order.range,
      frontToBack: frontToBack)
    order.viewpoint = viewpoint
    return order.centroids.count * 6
  }

  // Sorts quads with `centroids` farthest first from `viewpoint` (equal ones in mesh order),
  // writes their indices into `range`, six per quad and nothing else, and returns the depth at
  // each place. Counted.
  private static func write(
    _ centroids: [SIMD3<Float>], section: MetalSnapshot.Section, from viewpoint: Viewpoint,
    into range: MeshSlabs.Range, frontToBack: Bool
  ) -> [Float] {
    let origin = SIMD3<Double>(
      Double(section.coord.x) * 16, Double(section.coord.y) * 16, Double(section.coord.z) * 16)
    let relative = SIMD3<Float>(origin - viewpoint.position)
    var keyed: [(depth: Float, quad: UInt32)] = []
    keyed.reserveCapacity(centroids.count)
    for (quad, centroid) in centroids.enumerated() {
      let delta = relative + centroid
      var depth =
        viewpoint.orthographic ? simd_dot(delta, viewpoint.forward) : simd_length_squared(delta)
      if depth.isNaN { depth = .infinity }
      keyed.append((depth, UInt32(quad)))
    }
    keyed.sort { $0.depth == $1.depth ? $0.quad < $1.quad : $0.depth > $1.depth }
    if frontToBack { keyed.reverse() }
    let target = range.buffer.contents().advanced(by: range.offset)
      .bindMemory(to: UInt32.self, capacity: keyed.count * 6)
    let first = UInt32(section.translucentStart)
    var depths = [Float](repeating: 0, count: keyed.count)
    for (place, entry) in keyed.enumerated() {
      let base = (first + entry.quad) * 4
      let at = place * 6
      target[at] = base
      target[at + 1] = base + 1
      target[at + 2] = base + 2
      target[at + 3] = base
      target[at + 4] = base + 2
      target[at + 5] = base + 3
      depths[place] = entry.depth
    }
    RendererCounters.counted(.sectionsSorted)
    RendererCounters.counted(.quadsSorted, keyed.count)
    RendererCounters.counted(.translucentIndicesWritten, keyed.count * 6)
    return depths
  }

  // A detail mesh's items, made the first time it is asked for.
  private func itemsOf(_ index: Int, _ detail: MetalSnapshot.Detail) throws -> Items {
    if let found = items[index] { return found }
    // Vertex numbers are 32 bits.
    guard detail.translucentStart >= 0,
      detail.translucentStart + detail.translucentQuads <= Int(UInt32.max / 4),
      (detail.translucentStart + detail.translucentQuads) * 4 * MemoryLayout<DetailVertex>.stride
        <= detail.range.length
    else {
      throw RenderError.allocation("a translucent order for \(detail.translucentQuads) quads")
    }
    let vertices = detail.range.buffer.contents().advanced(by: detail.range.offset)
      .assumingMemoryBound(to: DetailVertex.self)
    struct Key: Hashable {
      var part: UInt16
      var texture: UInt16
      var glint: UInt16
    }
    struct Group {
      var quads: [UInt32]
      var low: SIMD3<Float>
      var high: SIMD3<Float>
    }
    var groups: [Key: Int] = [:]
    var gathered: [Group] = []
    // Items in the order of their first quad.
    for quad in detail.translucentStart..<(detail.translucentStart + detail.translucentQuads) {
      let vertex = vertices[quad * 4]
      var low = vertex.position
      var high = vertex.position
      for corner in 1..<4 {
        low = simd_min(low, vertices[quad * 4 + corner].position)
        high = simd_max(high, vertices[quad * 4 + corner].position)
      }
      let glint =
        vertex.flags & (DetailVertex.glint | DetailVertex.armorGlint | DetailVertex.shieldGlint)
      if vertex.part == 0, glint == 0 {
        gathered.append(Group(quads: [UInt32(quad)], low: low, high: high))
        continue
      }
      let key = Key(part: vertex.part, texture: vertex.texture, glint: glint)
      if let at = groups[key] {
        gathered[at].quads.append(UInt32(quad))
        gathered[at].low = simd_min(gathered[at].low, low)
        gathered[at].high = simd_max(gathered[at].high, high)
      } else {
        groups[key] = gathered.count
        gathered.append(Group(quads: [UInt32(quad)], low: low, high: high))
      }
    }
    var made = Items()
    for group in gathered {
      let part = Int(vertices[Int(group.quads[0]) * 4].part)
      made.items.append(
        Item(
          start: made.quads.count, count: group.quads.count, middle: (group.low + group.high) / 2,
          part: part <= detail.parts.count ? part : 0))
      made.quads += group.quads
    }
    items[index] = made
    return made
  }

  private static func center(_ coord: SectionCoord) -> SIMD3<Double> {
    SIMD3(Double(coord.x) * 16 + 8, Double(coord.y) * 16 + 8, Double(coord.z) * 16 + 8)
  }

  // The section a point is in, or nil when it is at no place a section can be.
  private static func coord(_ point: SIMD3<Double>) -> SectionCoord? {
    let cell = floor(point / 16)
    guard cell.x.isFinite, cell.y.isFinite, cell.z.isFinite,
      abs(cell.x) < 1e9, abs(cell.y) < 1e9, abs(cell.z) < 1e9
    else { return nil }
    return SectionCoord(x: Int32(cell.x), y: Int32(cell.y), z: Int32(cell.z))
  }

  // The first place in `depths` (farthest first) nearer than `depth`: an item goes after every
  // quad as far as it or farther.
  private static func split(_ depths: [Float], _ depth: Float) -> Int {
    var low = 0
    var high = depths.count
    while low < high {
      let middle = (low + high) / 2
      if depths[middle] >= depth { low = middle + 1 } else { high = middle }
    }
    return low
  }
}
