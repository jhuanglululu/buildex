import Foundation
import simd

/// One vertex of a section's terrain: block models, fluids and portals. 20 bytes.
///
/// - Position: section-local, `(p + 8) × 2048`, so −8…+24 blocks in steps of 1/2048.
/// - Texture: an id of the asset cache's texture table; 0 is the magenta texture.
/// - UV: within the texture, 0…65535 for 0…1.
/// - Colour: tint × face shade × corner shading, opacity in alpha. Never the time of day.
/// - Light: sky light × 16 and block light × 16 (0…240) of the vertex's smooth-light sample;
///   255 in both is full bright (emissive). The time of day applies them through the lightmap.
/// - Flags: `emissive`, `backFace` (the second copy of a two-sided quad, wound the other way).
struct TerrainVertex: Equatable {
  var x: UInt16
  var y: UInt16
  var z: UInt16
  var texture: UInt16
  var u: UInt16
  var v: UInt16
  var r: UInt8
  var g: UInt8
  var b: UInt8
  var a: UInt8
  var sky: UInt8
  var block: UInt8
  var flags: UInt16

  static let emissive: UInt16 = 1
  static let backFace: UInt16 = 2
  /// A portal quad's layer count is in bits 2–6.
  static let portalShift: UInt16 = 2
  static let positionScale: Float = 2048
  static let fullBright: UInt8 = 255

  /// The position in blocks from the section's first cell.
  var position: SIMD3<Float> {
    SIMD3(Float(x), Float(y), Float(z)) / Self.positionScale - 8
  }
  var uv: SIMD2<Float> { SIMD2(Float(u), Float(v)) / 65535 }
  var color: SIMD4<Float> { SIMD4(Float(r), Float(g), Float(b), Float(a)) / 255 }
  /// The smooth-light sample in light levels, or nil for full bright.
  var light: SIMD2<Float>? {
    sky == Self.fullBright ? nil : SIMD2(Float(sky), Float(block)) / 16
  }
}

/// One vertex of a detail mesh: block entities, text, entities, items and beams. 32 bytes.
struct DetailVertex: Equatable {
  var x: Float
  var y: Float
  var z: Float
  var u: Float
  var v: Float
  var texture: UInt16
  var sky: UInt8
  var block: UInt8
  var r: UInt8
  var g: UInt8
  var b: UInt8
  var a: UInt8
  var part: UInt16
  var flags: UInt16

  static let emissive: UInt16 = 1
  static let backFace: UInt16 = 2
  static let glint: UInt16 = 4
  /// The armor glint's scale (0.16) and texture rather than the item's (8).
  static let armorGlint: UInt16 = 8
  /// The shield's glint scale (0.5), with the item's glint texture.
  static let shieldGlint: UInt16 = 16

  /// The glint flags of a quad whose glint the old renderer drew at `scale`: the armor glint at
  /// 0.16, the shield's at 0.5, the item's at any other (8).
  static func glintFlags(scale: Float) -> UInt16 {
    glint | (scale == 0.16 ? armorGlint : scale == 0.5 ? shieldGlint : 0)
  }

  /// The rendering order is in bits 8–15, as a signed byte.
  static let orderShift: UInt16 = 8

  var position: SIMD3<Float> { SIMD3(x, y, z) }
  var color: SIMD4<Float> { SIMD4(Float(r), Float(g), Float(b), Float(a)) / 255 }
  var light: SIMD2<Float>? {
    sky == TerrainVertex.fullBright ? nil : SIMD2(Float(sky), Float(block)) / 16
  }
}

/// A moving or scrolling part of a detail mesh: what each vertex's `part` (one more than its
/// index; 0 is still) refers to. The motion's pivots are in the mesh's own coordinates.
struct MeshPart: Equatable {
  var motion: ModelMotion?
  var uvScroll: SIMD2<Float>?
}

/// Detail vertices and the parts they move with, opaque and cutout first, then translucent: one
/// draw's worth. A vertex's `part` is 16 bits, so one holds at most 65,535 parts; more parts
/// go into another.
struct DetailMesh: Equatable {
  static let partLimit = 65_535
  var vertices: [DetailVertex]
  var translucentStart: Int
  var parts: [MeshPart]
}

/// Builds detail meshes, starting another when one has all the parts it can hold.
struct DetailBuilder {
  /// What one snapshot may hold in parts, across its meshes.
  static let totalPartLimit = 1_048_576
  /// The snapshot's budget, when the builder is one of several; otherwise the limit applies to
  /// this builder's parts alone.
  var budget: DetailAccount?
  struct PartKey: Hashable {
    var owner: String
    var motion: ModelMotion?
    var uvScroll: SIMD2<Float>?
  }
  private(set) var meshes: [DetailMesh] = []
  var opaque: [DetailVertex] = []
  var translucent: [DetailVertex] = []
  private var parts: [MeshPart] = []
  private var index: [PartKey: UInt16] = [:]
  private(set) var totalParts = 0

  /// The part number of a motion or scroll in the current mesh; 0 for none. Throws past the
  /// total limit.
  mutating func part(_ key: PartKey) throws -> UInt16 {
    guard key.motion != nil || key.uvScroll != nil else { return 0 }
    if let found = index[key] { return found }
    if parts.count == DetailMesh.partLimit { finishMesh() }
    if let budget {
      try budget.spend(.parts, 1)
    } else {
      guard totalParts < Self.totalPartLimit else { throw ModelError.tooComplex }
    }
    parts.append(MeshPart(motion: key.motion, uvScroll: key.uvScroll))
    totalParts += 1
    let number = UInt16(parts.count)
    index[key] = number
    return number
  }

  private mutating func finishMesh() {
    guard !opaque.isEmpty || !translucent.isEmpty || !parts.isEmpty else { return }
    meshes.append(
      DetailMesh(vertices: opaque + translucent, translucentStart: opaque.count, parts: parts))
    opaque = []
    translucent = []
    parts = []
    index = [:]
  }

  /// Every mesh, the last one finished.
  mutating func finish() -> [DetailMesh] {
    finishMesh()
    return meshes
  }
}

/// What one section job produced: the terrain vertices (opaque and cutout, then portal, then
/// translucent) and the detail vertices of its block entities (opaque and cutout, then
/// translucent), four per quad.
struct SectionMesh {
  var coord: SectionCoord
  var key: ContentHash
  var terrain: [TerrainVertex]
  /// Where the portal quads begin in `terrain`.
  var portalStart: Int
  /// Where the translucent quads begin in `terrain`.
  var translucentStart: Int
  var details: [DetailMesh]
  /// Block types drawn as magenta cubes or with a part left out.
  var unsupported: Set<String>
  /// Blocks with a block entity, text or other detail.
  var detailBlocks: Int
  /// Holds the made textures the mesh names.
  var madeTextures: AssetCache.Lease
  /// Whether the snapshot's budget refused something of the section: what it draws then
  /// depends on the rest of the snapshot, not on its key alone.
  var limited = false
  /// What the section took of the snapshot's budget.
  var charges = DetailCharges()

  var byteCount: Int {
    terrain.count * MemoryLayout<TerrainVertex>.stride
      + details.reduce(0) { $0 + $1.vertices.count } * MemoryLayout<DetailVertex>.stride
  }
  var quadCount: Int { (terrain.count + details.reduce(0) { $0 + $1.vertices.count }) / 4 }
}

/// The detail a snapshot draws as a whole: beacon beams, which reach to the top of the capture,
/// and entities. Positions are from the snapshot's first section's first cell.
struct SnapshotEffects {
  var meshes: [DetailMesh]
  var unsupported: Set<String>
  /// Holds the made textures the meshes name.
  var madeTextures: AssetCache.Lease
  /// Whether the snapshot's budget refused something of them: what they draw then depends on
  /// what the sections spent, so they are not kept for the record.
  var limited = false
}
