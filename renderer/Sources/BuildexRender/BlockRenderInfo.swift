import CoreGraphics
import Foundation
import simd

/// The textures the renderer has met, numbered once for the life of the app: what a vertex's
/// texture id means. Id 0 is the magenta texture of a block that cannot be drawn.
struct TextureEntry: Sendable {
  let name: String
  let width: Int
  let height: Int
  let opaque: Bool
  let translucent: Bool
  /// Frames in play order with their durations in ticks; nil for a still texture.
  let frames: [(index: Int, ticks: Int)]?
  let interpolate: Bool
  /// What the texture shows, as an agent reads it in an unsupported name: the file's name, or
  /// for a made texture what it was made for ("glyphs of text", "a banner's pattern", …).
  var label: String? = nil
  var shown: String { label ?? name }
  var animated: Bool { frames.map { $0.reduce(0) { $0 + $1.ticks } > 1 } ?? false }
}

/// One process-wide cache per Minecraft version of what the renderer reads from the assets:
/// block states, models baked into quads, the facts of each texture (no pixels), and the
/// render information of each block state. Thread-safe; built once per process. Its size is
/// bounded by the asset files, except render information, which is keyed by the names
/// captures send and is kept for at most `renderInfoLimit` states.
final class AssetCache: @unchecked Sendable {
  static let renderInfoLimit = 131_072
  static let missingTexture = "missing"

  let version: String
  private let lock = NSLock()
  private let assets: VanillaAssets
  private let baker: BlockModelBaker
  private var textureIDs: [String: UInt16] = [AssetCache.missingTexture: 0]
  private var textureList: [TextureEntry] = [
    TextureEntry(
      name: AssetCache.missingTexture, width: 1, height: 1, opaque: true, translucent: false,
      frames: nil, interpolate: false)
  ]
  private var infos: [String: BlockRenderInfo] = [:]
  // Textures made by the app (banners, glyphs, skins, maps, trims, the conduit's wind), by
  // their content, with their pixels for the GPU. Each is held by the leases of the meshers
  // that named it and let go, its id reused, when the last lease ends; their pixels together
  // stay within `derivedByteBudget`.
  private var derivedIDs: [String: UInt16] = [:]
  private(set) var derivedImages: [UInt16: (image: CGImage, animation: TextureAnimation?)] = [:]
  private var derivedHolders: [UInt16: Int] = [:]
  private var derivedSizes: [UInt16: Int] = [:]
  private var freeIDs: [UInt16] = []
  private(set) var derivedBytes = 0
  private var observers: [WeakObserver] = []
  static let derivedLimit = 32_768
  static let derivedByteBudget = 256 * 1_048_576
  private var budget = AssetCache.derivedByteBudget
  /// The bytes made textures may hold together; lowered by tests.
  var madeByteBudget: Int {
    get { lock.withLock { budget } }
    set { lock.withLock { budget = newValue } }
  }

  /// The made textures one mesher named, held until the lease ends (when the mesher and every
  /// mesh and snapshot made from it are gone).
  final class Lease: @unchecked Sendable {
    fileprivate let cache: AssetCache
    // Changed only with the cache's lock held.
    fileprivate var ids = Set<UInt16>()
    fileprivate init(cache: AssetCache) { self.cache = cache }
    deinit { cache.end(self) }
  }

  /// Told the ids of made textures let go, so their GPU copies can go too.
  protocol ReleaseObserver: AnyObject, Sendable {
    func forget(_ ids: Set<UInt16>)
  }
  private struct WeakObserver {
    weak var observer: (any ReleaseObserver)?
  }

  private init(version: String, assets: VanillaAssets) {
    self.version = version
    self.assets = assets
    baker = BlockModelBaker(assets: assets, factsOnly: true)
  }

  private static let caches = NSLock()
  nonisolated(unsafe) private static var byVersion: [String: AssetCache] = [:]

  /// The cache of a version the app has assets for.
  static func shared(version: String) throws -> AssetCache {
    try caches.withLock {
      if let found = byVersion[version] { return found }
      let made = AssetCache(version: version, assets: try VanillaAssets.installed(version: version))
      byVersion[version] = made
      return made
    }
  }

  var root: URL { assets.root }

  /// The texture behind an id.
  func texture(_ id: UInt16) -> TextureEntry {
    lock.withLock { textureList[Int(id)] }
  }

  /// Every texture known now, by id.
  var textures: [TextureEntry] { lock.withLock { textureList } }

  /// The id of a texture file, numbering it when it is new. Throws where the texture cannot be
  /// read.
  func textureID(_ name: String) throws -> UInt16 {
    try lock.withLock { try textureIDLocked(name) }
  }

  private func textureIDLocked(_ name: String) throws -> UInt16 {
    if let found = textureIDs[name] { return found }
    let facts = try assets.textureInfo(name)
    guard textureList.count < Int(UInt16.max) else { throw ModelError.tooComplex }
    let id = UInt16(textureList.count)
    textureList.append(
      TextureEntry(
        name: name, width: facts.width, height: facts.height, opaque: facts.opaque,
        translucent: facts.translucent, frames: facts.animation?.sequence,
        interpolate: facts.animation?.interpolate ?? false))
    textureIDs[name] = id
    return id
  }

  /// The id of a texture a model names: a file of the assets, or else one `assets` made or was
  /// given (a banner, a glyph, a skin), numbered by its content so the same picture is one id
  /// however often it is made.
  /// A made texture is held by `lease`. Throws, and the caller draws magenta, past the count
  /// limit or the byte budget.
  /// A made texture new to the snapshot is first counted in `budget`, which throws past its
  /// limit.
  func detailTextureID(
    _ name: String, assets: VanillaAssets, lease: Lease, budget account: DetailAccount? = nil
  ) throws -> UInt16 {
    precondition(lease.cache === self, "a lease of another cache")
    if let found = lock.withLock({ textureIDs[name] }) { return found }
    // A name the app gave a texture it made is never a file of the assets.
    if !name.hasPrefix("buildex:"), let file = try? textureID(name) { return file }
    try account?.make(name)
    let texture = try assets.texture(name)
    let frames = texture.animation?.frames ?? [texture.image]
    let key = Self.derivedKey(frames, width: texture.image.width, height: texture.image.height)
    var distinct = Set<ObjectIdentifier>()
    for frame in frames { distinct.insert(ObjectIdentifier(frame)) }
    let width = texture.image.width
    let height = texture.image.height
    let (perFrame, overflow) = width.multipliedReportingOverflow(by: height * 4)
    guard !overflow, perFrame <= madeByteBudget else { throw ModelError.tooComplex }
    let bytes = perFrame * distinct.count
    return try lock.withLock {
      if let found = derivedIDs[key] {
        hold(found, lease)
        return found
      }
      guard derivedIDs.count < Self.derivedLimit, derivedBytes + bytes <= budget
      else { throw ModelError.tooComplex }
      let entry = TextureEntry(
        name: key, width: width, height: height, opaque: texture.opaque,
        translucent: texture.translucent,
        frames: texture.animation.map { $0.frames.indices.map { (index: $0, ticks: 1) } },
        interpolate: false, label: Self.label(made: name))
      let id: UInt16
      if let free = freeIDs.popLast() {
        id = free
        textureList[Int(id)] = entry
      } else {
        guard textureList.count < Int(UInt16.max) else { throw ModelError.tooComplex }
        id = UInt16(textureList.count)
        textureList.append(entry)
      }
      derivedIDs[key] = id
      derivedImages[id] = (texture.image, texture.animation)
      derivedSizes[id] = bytes
      derivedBytes += bytes
      hold(id, lease)
      return id
    }
  }

  /// What a made texture of this name shows.
  static func label(made name: String) -> String {
    if name.hasPrefix("buildex:glyph/") { return "glyphs of text" }
    if name.hasPrefix("buildex:banner/") { return "a banner's pattern" }
    if name.hasPrefix("buildex:map") { return "a map" }
    if name.hasPrefix("buildex:skin") || name.hasPrefix("buildex:cape") { return "a skin" }
    if name.hasPrefix("buildex:") {
      return "a texture made for \(name.dropFirst(8).split(separator: "/").first ?? "")"
    }
    return "the texture \(name)"
  }

  /// A lease for the made textures a mesher names.
  func lease() -> Lease { Lease(cache: self) }

  /// Tells `observer` of every made texture let go from now on.
  func observe(_ observer: any ReleaseObserver) {
    lock.withLock {
      observers.removeAll { $0.observer == nil }
      guard !observers.contains(where: { $0.observer === observer }) else { return }
      observers.append(WeakObserver(observer: observer))
    }
  }

  // With the lock held.
  private func hold(_ id: UInt16, _ lease: Lease) {
    guard lease.ids.insert(id).inserted else { return }
    derivedHolders[id, default: 0] += 1
  }

  fileprivate func end(_ lease: Lease) {
    let (freed, told) = lock.withLock { () -> (Set<UInt16>, [any ReleaseObserver]) in
      var freed = Set<UInt16>()
      for id in lease.ids {
        let left = (derivedHolders[id] ?? 1) - 1
        guard left <= 0 else {
          derivedHolders[id] = left
          continue
        }
        derivedHolders[id] = nil
        derivedIDs[textureList[Int(id)].name] = nil
        derivedImages[id] = nil
        derivedBytes -= derivedSizes.removeValue(forKey: id) ?? 0
        textureList[Int(id)] = TextureEntry(
          name: "\(Self.missingTexture):\(id)", width: 1, height: 1, opaque: true,
          translucent: false, frames: nil, interpolate: false)
        freed.insert(id)
      }
      lease.ids = []
      return (freed, observers.compactMap(\.observer))
    }
    guard !freed.isEmpty else { return }
    // The GPU copies go before the ids can name another texture.
    for observer in told { observer.forget(freed) }
    lock.withLock { freeIDs += freed.sorted() }
  }

  /// The pixels of a texture the app made, nil for a file texture.
  func madeTexture(_ id: UInt16) -> (image: CGImage, animation: TextureAnimation?)? {
    lock.withLock { derivedImages[id] }
  }

  /// The file a texture of the assets is read from.
  func textureURL(_ name: String) throws -> URL {
    try lock.withLock { try assets.url(name, category: "textures", suffix: "png") }
  }

  /// A made texture's name: `derived:` and the first 128 bits of SHA-256 over its size, its
  /// frame count and every frame's pixels in play order, one frame per tick.
  static func derivedKey(_ frames: [CGImage], width: Int, height: Int) -> String {
    var header = [UInt8]()
    for value in [width, height, frames.count] {
      withUnsafeBytes(of: Int64(value).littleEndian) { header += $0 }
    }
    var hasher = ContentHasher()
    hasher.update(header)
    // A frame repeated over several ticks is drawn once.
    var drawn: [ObjectIdentifier: [UInt8]] = [:]
    for frame in frames {
      let identity = ObjectIdentifier(frame)
      if drawn[identity] == nil {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
          guard
            let context = CGContext(
              data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
          else { return }
          context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        drawn[identity] = pixels
      }
      hasher.update(drawn[identity]!)
    }
    return "derived:\(hasher.finish())"
  }

  /// The render information of a block state, made on first use.
  func renderInfo(_ state: String) -> BlockRenderInfo {
    lock.withLock {
      if let found = infos[state] { return found }
      let made = BlockRenderInfo(state: state, cache: self)
      if infos.count < Self.renderInfoLimit { infos[state] = made }
      return made
    }
  }

  // Called with the lock held, from BlockRenderInfo.init.
  fileprivate func bakeLocked(_ variant: BlockVariant) throws -> [BakedBlockQuad] {
    try baker.bake(variant)
  }
  fileprivate func stateLocked(_ type: String) throws -> BlockStateDefinition {
    try assets.state(type)
  }
  fileprivate func factsLocked(_ name: String) throws -> TextureEntry {
    textureList[Int(try textureIDLocked(name))]
  }
  fileprivate func idLocked(_ name: String) throws -> UInt16 { try textureIDLocked(name) }

  /// Entries held, for the report on its size.
  var counts: (textures: Int, renderInfo: Int, derived: Int) {
    lock.withLock { (textureList.count - freeIDs.count, infos.count, derivedIDs.count) }
  }
  var madeBytes: Int { lock.withLock { derivedBytes } }

}

/// A model quad as the mesher places it: the baked quad, its texture id, and what the mesher
/// asks of it for every block, found once.
struct RenderQuad {
  let quad: BakedBlockQuad
  let texture: UInt16
  /// The fluid whose texture it shows, which lighting and tint treat apart.
  let fluidTexture: FluidKind?
}

/// What a block state draws, found once per state: the weighted model variants, whether it
/// hides its neighbours' faces, how it covers fluid, its fluid, its tint.
final class BlockRenderInfo: @unchecked Sendable {
  enum Kind {
    case air, model, fluidOnly, special, missing
  }
  struct Choice {
    let quads: [RenderQuad]
    let weight: Int
  }
  /// Where a tinted quad's colour comes from.
  /// The colour a tinted face takes where vanilla's `BlockColors` gives the block one; `none`
  /// draws tinted faces untinted, as vanilla does for blocks it does not register (cherry and
  /// pale oak leaves, bamboo, the stonecutter, the powder snow cauldron).
  enum BiomeTint {
    case none, grass, foliage, dryFoliage, water
  }

  static let grassTinted: Set<String> = [
    "minecraft:grass_block", "minecraft:short_grass", "minecraft:tall_grass", "minecraft:fern",
    "minecraft:large_fern", "minecraft:potted_fern", "minecraft:bush", "minecraft:pink_petals",
    "minecraft:wildflowers", "minecraft:sugar_cane",
  ]
  static let foliageTinted: Set<String> = [
    "minecraft:oak_leaves", "minecraft:jungle_leaves", "minecraft:acacia_leaves",
    "minecraft:dark_oak_leaves", "minecraft:mangrove_leaves", "minecraft:vine",
  ]

  let state: String
  let block: Block
  let kind: Kind
  /// Groups of weighted choices; one choice of each group is drawn.
  let groups: [[Choice]]
  /// Six full opaque faces: a cube that hides its neighbours' faces.
  let opaqueCube: Bool
  let fluidMask: FluidOcclusion?
  let fluid: FluidCell?
  /// A fixed tint that overrides the biome's.
  let fixedTint: SIMD3<Float>?
  /// Tint index 0 is not tinted (pink petals, wildflowers).
  let untintedIndexZero: Bool
  let biomeTint: BiomeTint
  let isLava: Bool
  let isLavaCauldron: Bool
  /// Drawn with more than the model: a block entity, text, a beam, a portal or a banner, which
  /// detail meshes draw.
  let special: Bool
  /// The block type is not drawn as the game draws it: it shows as a magenta cube.
  let unsupported: Bool
  let animated: Bool

  fileprivate init(state: String, cache: AssetCache) {
    self.state = state
    let block = Block(x: 0, y: 0, z: 0, material: "stone", rawState: state)
    self.block = block
    let type = block.blockType
    fluid = FluidCell(block)
    isLava = type == "minecraft:lava"
    isLavaCauldron = type == "minecraft:lava_cauldron"
    let tintFixed: SIMD3<Float>?
    if type == "minecraft:birch_leaves" {
      tintFixed = BiomeColors.rgb(-8_345_771)
    } else if type == "minecraft:spruce_leaves" {
      tintFixed = BiomeColors.rgb(-10_380_959)
    } else if type == "minecraft:lily_pad" {
      tintFixed = BiomeColors.rgb(-14_647_248)
    } else if type.contains("attached_") && type.hasSuffix("_stem") {
      tintFixed = BiomeColors.rgb(-2_046_180)
    } else if type.hasSuffix("_stem") {
      let age = min(7, max(0, Int(block.blockState["age"] ?? "0") ?? 0))
      tintFixed = SIMD3(Float(age * 32), Float(255 - age * 8), Float(age * 4)) / 255
    } else if type == "minecraft:redstone_wire" {
      let power = Float(min(15, max(0, Int(block.blockState["power"] ?? "0") ?? 0))) / 15
      tintFixed = SIMD3(
        power * 0.6 + (power > 0 ? 0.4 : 0.3), max(0, power * power * 0.7 - 0.5),
        max(0, power * power * 0.6 - 0.7))
    } else {
      tintFixed = nil
    }
    fixedTint = tintFixed
    untintedIndexZero = ["minecraft:pink_petals", "minecraft:wildflowers"].contains(type)
    biomeTint =
      type == "minecraft:water_cauldron"
      ? .water
      : type == "minecraft:leaf_litter"
        ? .dryFoliage
        : Self.foliageTinted.contains(type)
          ? .foliage : Self.grassTinted.contains(type) ? .grass : .none
    special =
      SpecialBlockModels.replacesModel(block) || BannerModel.baseColor(block) != nil
      || type.hasSuffix("_shelf") || type == "minecraft:bell" || type.hasSuffix("_sign")
      || type == "minecraft:enchanting_table" || type == "minecraft:lectern"
      || type == "minecraft:beacon"

    if PaletteDomain.airNames.contains(state) || state == PaletteDomain.uncaptured {
      (kind, groups, opaqueCube, fluidMask, unsupported, animated) = (
        .air, [], false, nil, false, false
      )
      return
    }
    if fluid?.isPure == true || BannerModel.baseColor(block) != nil
      || SpecialBlockModels.replacesModel(block)
    {
      kind = fluid?.isPure == true ? .fluidOnly : .special
      groups = []
      opaqueCube = false
      fluidMask = nil
      unsupported = false
      animated = false
      return
    }
    func quads(_ baked: [BakedBlockQuad]) throws -> [RenderQuad] {
      try baked.map { quad in
        RenderQuad(
          quad: quad, texture: try cache.idLocked(quad.texture),
          fluidTexture: quad.texture.hasPrefix("minecraft:block/water_")
            ? .water : quad.texture.hasPrefix("minecraft:block/lava_") ? .lava : nil)
      }
    }
    let resolved: (Kind, [[Choice]], Bool, FluidOcclusion?, Bool, Bool)
    do {
      let options = try cache.stateLocked(type).matching(block.blockState)
      let groups = try options.map { option in
        try option.values.map { variant -> Choice in
          guard (variant.weight ?? 1) > 0, (variant.weight ?? 1) < 1_000_000 else {
            throw ModelError.invalidAsset(state)
          }
          return Choice(
            quads: try quads(cache.bakeLocked(variant)), weight: variant.weight ?? 1)
        }
      }
      let all = groups.flatMap { $0.flatMap(\.quads) }
      let invisible: Set<String> = [
        "minecraft:barrier", "minecraft:light", "minecraft:structure_void",
      ]
      guard !all.isEmpty || invisible.contains(type) else { throw ModelError.invalidAsset(state) }
      let firstChoices = groups.flatMap { $0.first?.quads.map(\.quad) ?? [] }
      let mask = FluidOcclusion(quads: firstChoices) {
        (try? cache.factsLocked($0).opaque) == true
      }
      let cube =
        try groups.count == 1
        && groups[0].allSatisfy { choice in
          try choice.quads.count == 6
            && choice.quads.allSatisfy { placed in
              let quad = placed.quad
              guard let face = quad.cull, !quad.translucent else { return false }
              let expected = face.corners(.zero, SIMD3(repeating: 1))
              guard
                quad.vertices.allSatisfy({ p in
                  expected.contains { simd_distance(p, $0) < 0.0001 }
                })
              else { return false }
              return try cache.factsLocked(quad.texture).opaque
            }
        }
      let moving = try all.contains { try cache.factsLocked($0.quad.texture).animated }
      resolved = (special ? .special : .model, groups, cube, mask, false, moving)
    } catch {
      let cube = [
        Choice(
          quads: BlockFace.allCases.map { face in
            RenderQuad(
              quad: BakedBlockQuad(
                vertices: face.corners(.zero, SIMD3(repeating: 1)),
                uv: [[0, 0], [0, 1], [1, 1], [1, 0]], texture: AssetCache.missingTexture,
                cull: face, shade: 1, tinted: false, translucent: false),
              texture: 0, fluidTexture: nil)
          }, weight: 1)
      ]
      resolved = (.missing, [cube], false, nil, true, false)
    }
    (kind, groups, opaqueCube, fluidMask, unsupported, animated) = resolved
  }
}
