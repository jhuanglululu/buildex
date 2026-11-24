import Accelerate
import Foundation
import ImageIO
import Metal
import simd

/// Why the Metal renderer could not do what it was asked: a message a caller can show or pass
/// on to an agent. Nothing in the renderer traps on a missing device, a failed allocation or a
/// GPU error.
enum RenderError: LocalizedError, Equatable {
  case noDevice
  case shaders(String)
  case allocation(String)
  /// The camera cannot take a picture: why, in the renderer's own words (`RenderCamera.problem`).
  case camera(String)
  /// The GPU was removed while drawing (`MTLCommandBufferError.deviceRemoved`).
  case deviceLost
  case gpu(String)

  var errorDescription: String? {
    switch self {
    case .noDevice: return "This Mac has no Metal device the renderer can use."
    case .shaders(let message): return "The renderer's shaders did not compile: \(message)"
    case .allocation(let what): return "The renderer could not allocate \(what)."
    case .camera(let problem): return "The camera cannot take the picture: \(problem)."
    case .deviceLost: return "The GPU was removed while drawing the picture."
    case .gpu(let message): return "The GPU could not draw the picture: \(message)"
    }
  }
}

/// The one Metal device of the process and what is made once for it: the command queue, the
/// pipelines, the texture arrays, the mesh slabs. Usable from any thread: the queue is
/// thread-safe and everything that changes is behind a lock. Not bound to the main actor.
final class RenderContext: @unchecked Sendable {
  /// How colours are worked: in linear light, as the old SceneKit renderer worked them
  /// (textures decoded to linear light, multiplied and blended there, encoded to sRGB in the
  /// target), or as the game does (encoded values multiplied and blended as they are, written
  /// to the target unconverted).
  enum Look: Sendable {
    case linear
    case game
  }

  /// The choices that decide how pictures look, each one switch. `current` is what the app
  /// draws with: the game's colour maths, mipmaps on opaque and cutout faces, translucent faces
  /// at full size, straight texels (the sampling choices measured no slower on the GPU than
  /// their other sides, the straight texels a little faster). Every other value exists so the
  /// choices can be seen side by side.
  struct LookOptions: Hashable, Sendable {
    /// Colour maths, the target's format and the clear colour (`Look`).
    var colour = Look.game
    /// Whether opaque and cutout faces sample the mip level their size on screen calls for
    /// (nearest texel of the nearest level, chosen anisotropically); off, every face samples
    /// the full-size texture.
    var mipmaps = true
    /// Whether translucent faces that do not move, scroll or glint sample the full-size level
    /// only, as the old renderer's translucent atlas had no levels; off, they are mipmapped as
    /// other faces are (when `mipmaps` is on).
    var translucentFullSize = true
    /// Whether texture levels are stored with their colour multiplied by alpha and each sample
    /// divided by its alpha, so filtered and anisotropic taps average by coverage.
    var premultiplied = false

    /// The look the app draws with: change a value here to change it everywhere.
    static let current = LookOptions()
  }

  let device: MTLDevice
  let options: LookOptions
  var look: Look { options.colour }
  /// The picture's format: encoding on write for SceneKit's look, none for the game's.
  let colorFormat: MTLPixelFormat
  let queue: MTLCommandQueue
  let textures: TextureArrays
  let slabs: MeshSlabs
  /// The pipelines for pictures in `colorFormat`.
  let standard: Pipelines
  /// The render pipelines of one picture format: what the view and offscreen pictures draw with.
  struct Pipelines {
    let colorFormat: MTLPixelFormat
    let opaque: MTLRenderPipelineState
    let translucent: MTLRenderPipelineState
    let sky: MTLRenderPipelineState
    let detail: MTLRenderPipelineState
    let detailTranslucent: MTLRenderPipelineState
    let portal: MTLRenderPipelineState
    /// Marks drawn with the blocks: annotation lines, boxes and labels, region outlines and
    /// the ground grid.
    let overlay: MTLRenderPipelineState
  }
  private let library: MTLLibrary
  private var otherPipelines: [MTLPixelFormat: Pipelines] = [:]
  /// The rebuildable meshes of every snapshot drawn, by mesh key, under a byte budget.
  let meshes: MeshCache
  let depthWrite: MTLDepthStencilState
  let depthRead: MTLDepthStencilState
  let depthNone: MTLDepthStencilState
  /// Indices 0, 1, 2, 0, 2, 3 for each quad, shared by every draw; read through
  /// `quadIndices(for:)`.
  private var quadIndices: MTLBuffer
  private let lock = NSLock()
  static let sampleCount = 4
  static let depthFormat = MTLPixelFormat.depth32Float

  private static let made = NSLock()
  nonisolated(unsafe) private static var current: Result<RenderContext, RenderError>?

  /// The process's context, made on first use; the same failure on every call when there is
  /// no device or the shaders do not compile.
  static func shared() throws -> RenderContext {
    try made.withLock {
      if let current { return try current.get() }
      let result = Result { try RenderContext() }.mapError {
        ($0 as? RenderError) ?? .gpu($0.localizedDescription)
      }
      current = result
      return try result.get()
    }
  }

  init(
    device given: MTLDevice? = MTLCreateSystemDefaultDevice(),
    options: LookOptions = .current
  ) throws {
    guard let device = given, let queue = device.makeCommandQueue() else {
      throw RenderError.noDevice
    }
    self.device = device
    self.options = options
    let look = options.colour
    let colorFormat: MTLPixelFormat = look == .game ? .rgba8Unorm : .rgba8Unorm_srgb
    self.colorFormat = colorFormat
    self.queue = queue
    do {
      library = try device.makeLibrary(source: MetalShaders.source, options: nil)
    } catch {
      throw RenderError.shaders(error.localizedDescription)
    }
    standard = try Self.makePipelines(
      device: device, library: library, options: options, colorFormat: colorFormat)
    func depthState(_ compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
      let descriptor = MTLDepthStencilDescriptor()
      descriptor.depthCompareFunction = compare
      descriptor.isDepthWriteEnabled = write
      guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
        throw RenderError.allocation("a depth state")
      }
      return state
    }
    // Reversed depth: 1 is near.
    depthWrite = try depthState(.greaterEqual, write: true)
    depthRead = try depthState(.greaterEqual, write: false)
    depthNone = try depthState(.always, write: false)
    textures = try TextureArrays(device: device, premultiplied: options.premultiplied)
    slabs = MeshSlabs(device: device)
    meshes = MeshCache()
    guard let indices = Self.makeQuadIndices(device, quads: 65_536) else {
      throw RenderError.allocation("the quad index buffer")
    }
    quadIndices = indices
  }

  /// The pipelines for pictures in `format` (the view's drawable is BGRA): made once per format.
  func pipelines(for format: MTLPixelFormat) throws -> Pipelines {
    if format == colorFormat { return standard }
    return try lock.withLock {
      if let found = otherPipelines[format] { return found }
      let made = try Self.makePipelines(
        device: device, library: library, options: options, colorFormat: format)
      otherPipelines[format] = made
      return made
    }
  }

  private static func makePipelines(
    device: MTLDevice, library: MTLLibrary, options: LookOptions, colorFormat: MTLPixelFormat
  ) throws -> Pipelines {
    func function(_ name: String, translucent: Bool) throws -> MTLFunction {
      let constants = MTLFunctionConstantValues()
      var encoded = options.colour == .game
      var translucent = translucent
      var mipmaps = options.mipmaps
      var translucentFullSize = options.translucentFullSize
      var premultiplied = options.premultiplied
      constants.setConstantValue(&encoded, type: .bool, index: 0)
      constants.setConstantValue(&translucent, type: .bool, index: 1)
      constants.setConstantValue(&mipmaps, type: .bool, index: 2)
      constants.setConstantValue(&translucentFullSize, type: .bool, index: 3)
      constants.setConstantValue(&premultiplied, type: .bool, index: 4)
      do {
        return try library.makeFunction(name: name, constantValues: constants)
      } catch {
        throw RenderError.shaders("\(name): \(error.localizedDescription)")
      }
    }
    func pipeline(
      _ vertex: String, _ fragment: String, blend: Bool, depth: Bool, translucent: Bool = false,
      alphaToCoverage: Bool = false
    ) throws -> MTLRenderPipelineState {
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = try function(vertex, translucent: translucent)
      descriptor.fragmentFunction = try function(fragment, translucent: translucent)
      descriptor.rasterSampleCount = Self.sampleCount
      descriptor.isAlphaToCoverageEnabled = alphaToCoverage
      descriptor.colorAttachments[0].pixelFormat = colorFormat
      if blend {
        let attachment = descriptor.colorAttachments[0]!
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      }
      descriptor.depthAttachmentPixelFormat = depth ? Self.depthFormat : .invalid
      do {
        return try device.makeRenderPipelineState(descriptor: descriptor)
      } catch {
        throw RenderError.shaders("\(vertex)/\(fragment): \(error.localizedDescription)")
      }
    }
    // Opaque and cutout faces blend too, as SceneKit's materials do: a cutout texel's alpha,
    // partial in the smaller levels, shows what is behind.
    let opaque = try pipeline("terrainVertex", "terrainFragment", blend: true, depth: true)
    let translucent = try pipeline(
      "terrainVertex", "terrainFragment", blend: true, depth: true, translucent: true)
    let sky = try pipeline("skyVertex", "skyFragment", blend: false, depth: true)
    let detail = try pipeline("detailVertex", "detailFragment", blend: true, depth: true)
    let detailTranslucent = try pipeline(
      "detailVertex", "detailFragment", blend: true, depth: true, translucent: true)
    let portal = try pipeline("portalVertex", "portalFragment", blend: false, depth: true)
    // A label's coverage decides which of a pixel's samples it covers, as SceneKit's text
    // geometry covered them: each covered sample takes its colour and depth, and an uncovered
    // one keeps what is behind, so a translucent face drawn later is not cut off at its edges.
    let overlay = try pipeline(
      "overlayVertex", "overlayFragment", blend: false, depth: true, alphaToCoverage: true)
    return Pipelines(
      colorFormat: colorFormat, opaque: opaque, translucent: translucent, sky: sky, detail: detail,
      detailTranslucent: detailTranslucent, portal: portal, overlay: overlay)
  }

  private static func makeQuadIndices(_ device: MTLDevice, quads: Int) -> MTLBuffer? {
    var indices = [UInt32](repeating: 0, count: quads * 6)
    for quad in 0..<quads {
      let base = UInt32(quad * 4)
      indices[quad * 6] = base
      indices[quad * 6 + 1] = base + 1
      indices[quad * 6 + 2] = base + 2
      indices[quad * 6 + 3] = base
      indices[quad * 6 + 4] = base + 2
      indices[quad * 6 + 5] = base + 3
    }
    return device.makeBuffer(
      bytes: indices, length: indices.count * 4, options: .storageModeShared)
  }

  private var skies: [URL: SkyTextures] = [:]

  /// The sky's and the glint's textures from the assets at `root`, read once.
  func skyTextures(root: URL) throws -> SkyTextures {
    try lock.withLock {
      if let found = skies[root] { return found }
      let made = try SkyTextures(device: device, root: root, look: look)
      skies[root] = made
      return made
    }
  }

  /// The shared index buffer, grown to hold `quads` quads.
  func quadIndices(for quads: Int) throws -> MTLBuffer {
    try lock.withLock {
      if quadIndices.length / 24 < quads {
        guard let grown = Self.makeQuadIndices(device, quads: max(quads, quadIndices.length / 12))
        else { throw RenderError.allocation("the quad index buffer") }
        quadIndices = grown
      }
      return quadIndices
    }
  }
}

/// Shared buffers of 64 MiB that section meshes are cut from: one buffer per many sections, so
/// the pages wasted on rounding are few. A freed range joins the free ranges next to it; a slab
/// all free is let go; a mesh larger than a slab gets a buffer of its own.
final class MeshSlabs: @unchecked Sendable {
  static let defaultSlabBytes = 64 * 1_048_576
  static let alignment = 256
  /// The size of one slab; a range longer than this is a buffer of its own.
  let slabBytes: Int

  struct Range {
    let buffer: MTLBuffer
    let offset: Int
    let length: Int
  }

  private struct Slab {
    let buffer: MTLBuffer
    // Free ranges (offset, length) in order of offset, none touching another.
    var free: [(offset: Int, length: Int)]
  }

  private let device: MTLDevice
  private let lock = NSLock()
  private var slabs: [Slab] = []
  private var inUse = 0
  private var limit = Int.max
  /// The most bytes in use at once; an allocation past it throws (`Int.max` by default).
  var capacity: Int {
    get { lock.withLock { limit } }
    set { lock.withLock { limit = newValue } }
  }

  init(device: MTLDevice, slabBytes: Int = MeshSlabs.defaultSlabBytes) {
    self.device = device
    self.slabBytes = max(Self.alignment, slabBytes / Self.alignment * Self.alignment)
  }

  /// Room for `count` bytes, rounded up to the alignment, for the caller to write.
  func allocate(_ count: Int) throws -> Range {
    guard count >= 0, count <= Int.max - Self.alignment else {
      throw RenderError.allocation("\(count) bytes of mesh")
    }
    let length = max(Self.alignment, (count + Self.alignment - 1) / Self.alignment * Self.alignment)
    return try lock.withLock { () throws -> Range in
      guard inUse <= limit - length else {
        throw RenderError.allocation("\(length) bytes of mesh past the slabs' capacity")
      }
      if length > slabBytes {
        guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else {
          throw RenderError.allocation("\(length) bytes of mesh")
        }
        inUse += length
        return Range(buffer: buffer, offset: 0, length: length)
      }
      for index in slabs.indices {
        if let at = slabs[index].free.firstIndex(where: { $0.length >= length }) {
          let found = slabs[index].free[at]
          if found.length == length {
            slabs[index].free.remove(at: at)
          } else {
            slabs[index].free[at] = (found.offset + length, found.length - length)
          }
          inUse += length
          return Range(buffer: slabs[index].buffer, offset: found.offset, length: length)
        }
      }
      guard let buffer = device.makeBuffer(length: slabBytes, options: .storageModeShared)
      else { throw RenderError.allocation("a mesh slab of \(slabBytes) bytes") }
      slabs.append(
        Slab(
          buffer: buffer, free: length < slabBytes ? [(length, slabBytes - length)] : []))
      inUse += length
      return Range(buffer: buffer, offset: 0, length: length)
    }
  }

  func release(_ range: Range) {
    lock.withLock {
      inUse -= range.length
      guard let index = slabs.firstIndex(where: { $0.buffer === range.buffer }) else {
        return  // A buffer of its own: it goes with the range.
      }
      var free = slabs[index].free
      let at = free.firstIndex { $0.offset > range.offset } ?? free.count
      free.insert((range.offset, range.length), at: at)
      // Join with the range after, then the one before.
      if at + 1 < free.count, free[at].offset + free[at].length == free[at + 1].offset {
        free[at].length += free[at + 1].length
        free.remove(at: at + 1)
      }
      if at > 0, free[at - 1].offset + free[at - 1].length == free[at].offset {
        free[at - 1].length += free[at].length
        free.remove(at: at)
      }
      if free.count == 1, free[0].offset == 0, free[0].length == slabBytes {
        slabs.remove(at: index)
      } else {
        slabs[index].free = free
      }
    }
  }

  var slabCount: Int { lock.withLock { slabs.count } }
  var bytesInUse: Int { lock.withLock { inUse } }
}

/// Every texture the renderer draws, in 2D array textures per pixel size (a size past 2,048
/// layers spills into another array of its size), with a table from
/// the asset cache's texture ids to array and layer, and the frame tables of animated textures.
/// A texture that cannot be uploaded (unreadable, too large, past the layer limit) draws as the
/// magenta texture and is named among the unsupported names `prepare` returns. Made textures
/// (banners, skins, glyphs) go in arrays of their own; when the asset cache lets one go its
/// layers are freed for reuse, and an array left with no layers in use is released. The arrays
/// reach the shaders through an argument buffer of 1,024 slots, one per size and kind, so the
/// sizes a picture uses are not limited by how many textures a draw can bind.
final class TextureArrays: AssetCache.ReleaseObserver, @unchecked Sendable {
  /// Array slots, file and made textures together: the argument buffer's length.
  static let maximumArrays = 1024
  static let maximumLayers = 2048
  static let maximumSize = 4096

  struct Info {
    var array: UInt32
    var layer: UInt32
    var animation: UInt32
    /// Pads the entry to 16 bytes, as the shaders read it.
    var unused: UInt32
  }

  /// An animated texture's frames, as layer offsets from its first layer, each with its ticks,
  /// and whether a frame blends into the next.
  struct Animation {
    var frames: [(layer: Int, ticks: Int)]
    var interpolate: Bool
    var ticks: Int { frames.reduce(0) { $0 + $1.ticks } }

    /// The layers to show and how far to blend at a game tick, as the old renderer's per-tick
    /// frames did.
    func state(at tick: Int) -> (a: Int, b: Int, blend: Float) {
      guard ticks > 0 else { return (0, 0, 0) }
      var remaining = ((tick % ticks) + ticks) % ticks
      for (index, frame) in frames.enumerated() {
        if remaining < frame.ticks {
          let next = frames[(index + 1) % frames.count]
          guard interpolate, remaining > 0 else { return (frame.layer, frame.layer, 0) }
          return (frame.layer, next.layer, Float(remaining) / Float(frame.ticks))
        }
        remaining -= frame.ticks
      }
      return (frames[0].layer, frames[0].layer, 0)
    }
  }

  private let device: MTLDevice
  private let lock = NSLock()
  private var arrays: [MTLTexture]
  // Per array: its size (nil for a released slot), whether it holds made textures, the layers
  // handed out from the start, the layers in use, and the freed runs (start, count).
  private var sizes: [SIMD2<Int>?]
  private var madeArray: [Bool]
  private var layersUsed: [Int]
  private var layersLive: [Int]
  private var freeRuns: [[(start: Int, count: Int)]]
  private var infos: [UInt16: Info] = [:]
  // Where each made texture is, to free it.
  private var placements: [UInt16: (array: Int, layer: Int, count: Int, animation: Int?)] = [:]
  private var animations: [Animation] = []
  private var freeAnimations: [Int] = []
  // The textures that could not be uploaded, by id, with their names.
  private var failed: [UInt16: String] = [:]
  private var infoBuffer: MTLBuffer?
  private var infoCount = 0
  private var uploaded = 0
  /// Bytes of texels uploaded, mip levels included.
  var uploadedBytes: Int { lock.withLock { uploaded } }
  private let encoder: MTLArgumentEncoder
  // The arguments the shaders read, made again (never rewritten) when an array changes, so a
  // picture being drawn keeps the one it was given.
  private var arguments: MTLBuffer?

  /// Whether levels are stored with colour multiplied by alpha (`LookOptions.premultiplied`).
  let premultiplied: Bool

  init(device: MTLDevice, premultiplied: Bool = false) throws {
    self.device = device
    self.premultiplied = premultiplied
    let argument = MTLArgumentDescriptor()
    argument.dataType = .texture
    argument.textureType = .type2DArray
    argument.index = 0
    argument.arrayLength = Self.maximumArrays
    argument.access = .readOnly
    guard let encoder = device.makeArgumentEncoder(arguments: [argument]) else {
      throw RenderError.allocation("the texture argument encoder")
    }
    self.encoder = encoder
    // Slot 0 is the 1 × 1 array; a released slot binds it until a size uses it again.
    arrays = [try Self.makeArray(SIMD2(1, 1), layers: 16, device: device)]
    sizes = [SIMD2(1, 1)]
    madeArray = [false]
    layersUsed = [0]
    layersLive = [0]
    freeRuns = [[]]
    // The magenta texture of a block that cannot be drawn, id 0, layer 0 of the 1 × 1 array.
    _ = try lock.withLock {
      try store(
        id: 0, frames: [[[255, 0, 255, 255]]], width: 1, height: 1, animation: nil, made: false)
    }
  }

  /// The table the shaders read, one entry per id, and the names of those of the ids asked for
  /// that could not be uploaded and draw magenta.
  struct Prepared {
    let table: MTLBuffer
    let unsupported: Set<String>
  }

  /// Uploads the textures `ids` names that are not there yet, from the asset files or the asset
  /// cache's made textures.
  func prepare(_ ids: Set<UInt16>, assets: AssetCache) throws -> Prepared {
    assets.observe(self)
    // The pixels and mip levels of the textures not there yet are made on several threads
    // outside the lock; storing them is in id order under it.
    let missing = lock.withLock { ids.sorted().filter { infos[$0] == nil } }
    var sources = [Result<Source, Error>?](repeating: nil, count: missing.count)
    let entries = missing.map { assets.texture($0) }
    sources.withUnsafeMutableBufferPointer { output in
      let output = output
      DispatchQueue.concurrentPerform(iterations: missing.count) { index in
        output[index] = Result {
          try Self.leveled(pixels(id: missing[index], entry: entries[index], assets: assets))
        }
      }
    }
    return try lock.withLock {
      var changed = false
      for (index, id) in missing.enumerated() where infos[id] == nil {
        changed = true
        do {
          let source = try sources[index]!.get()
          try store(
            id: id, frames: source.frames, width: source.width, height: source.height,
            animation: source.animation, made: source.made)
        } catch {
          // Named with what it shows and why it could not be uploaded.
          let reason =
            (error as? LocalizedError)?.errorDescription ?? "it could not be read"
          failed[id] = "\(entries[index].shown): \(reason)"
          infos[id] = infos[0]
        }
      }
      let count = Int((infos.keys.max() ?? 0)) + 1
      if changed || infoBuffer == nil || infoCount != count {
        var table = [Info](
          repeating: infos[0]!, count: max(count, 1))
        for (id, info) in infos { table[Int(id)] = info }
        guard
          let buffer = device.makeBuffer(
            bytes: table, length: table.count * MemoryLayout<Info>.stride,
            options: .storageModeShared)
        else { throw RenderError.allocation("the texture table") }
        infoBuffer = buffer
        infoCount = table.count
      }
      return Prepared(table: infoBuffer!, unsupported: Set(ids.compactMap { failed[$0] }))
    }
  }

  /// The frame states of every animated texture at a game tick: work per texture, not per
  /// vertex.
  func animationStates(at tick: Int) -> [SIMD4<UInt32>] {
    lock.withLock {
      animations.map { animation in
        let state = animation.state(at: tick)
        return SIMD4(
          UInt32(state.a), UInt32(state.b), state.blend.bitPattern, 0)
      }
    }
  }

  /// Frees the GPU copies of made textures the asset cache let go.
  func forget(_ ids: Set<UInt16>) {
    lock.withLock {
      for id in ids {
        guard let placed = placements.removeValue(forKey: id) else {
          // A made texture that could not be uploaded drew magenta.
          if id != 0 {
            infos[id] = nil
            failed[id] = nil
          }
          continue
        }
        infos[id] = nil
        if let animation = placed.animation {
          animations[animation] = Animation(frames: [(0, 1)], interpolate: false)
          freeAnimations.append(animation)
        }
        let array = placed.array
        layersLive[array] -= placed.count
        if layersLive[array] == 0 {
          // Released: the slot binds the 1 × 1 array until a size uses it again.
          arrays[array] = arrays[0]
          sizes[array] = nil
          layersUsed[array] = 0
          freeRuns[array] = []
          arguments = nil
        } else {
          freeRuns[array].append((placed.layer, placed.count))
        }
      }
      infoBuffer = nil
    }
  }

  /// Layers of made textures in use, and the bytes of the arrays that hold them.
  var madeUsage: (layers: Int, bytes: Int) {
    lock.withLock {
      var layers = 0
      var bytes = 0
      for index in arrays.indices where madeArray[index] && sizes[index] != nil {
        layers += layersLive[index]
        bytes += arrays[index].allocatedSize
      }
      return (layers, bytes)
    }
  }

  private struct Source {
    var width: Int
    var height: Int
    /// Each frame's levels, the full size first.
    var frames: [[[UInt8]]]
    var animation: Animation?
    var made = false
  }

  /// The number of mip levels of an array of this size.
  static func levelCount(_ size: SIMD2<Int>) -> Int {
    Int(log2(Double(max(size.x, size.y)))) + 1
  }

  // Each frame with its smaller levels, as the arrays hold them.
  private static func leveled(_ source: Source) throws -> Source {
    guard source.width > 0, source.height > 0, source.width <= maximumSize,
      source.height <= maximumSize
    else {
      throw ModelError.overBudget(
        "its size, \(source.width) × \(source.height), is not 1 to \(maximumSize) a side")
    }
    var result = source
    let count = levelCount(SIMD2(source.width, source.height))
    result.frames = source.frames.map { frame in
      var levels = [frame[0]]
      var size = SIMD2(source.width, source.height)
      while levels.count < count {
        let (next, nextSize) = half(levels[levels.count - 1], size)
        levels.append(next)
        size = nextSize
      }
      return levels
    }
    return result
  }

  private func pixels(id: UInt16, entry: TextureEntry, assets: AssetCache) throws -> Source {
    if let made = assets.madeTexture(id) {
      let frames = made.animation?.frames ?? [made.image]
      return Source(
        width: made.image.width, height: made.image.height,
        frames: try frames.map {
          [try Self.straight($0, width: made.image.width, height: made.image.height)]
        },
        animation: frames.count > 1
          ? Animation(frames: frames.indices.map { ($0, 1) }, interpolate: false) : nil,
        made: true)
    }
    let url = try assets.textureURL(entry.name)
    guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
      let sheet = CGImageSourceCreateImageAtIndex(file, 0, nil)
    else { throw ModelError.invalidAsset(entry.name) }
    let width = entry.width
    let height = entry.height
    guard width > 0, height > 0, sheet.width % width == 0, sheet.height % height == 0 else {
      throw ModelError.invalidAsset(entry.name)
    }
    let all = try Self.straight(sheet, width: sheet.width, height: sheet.height)
    let columns = sheet.width / width
    let count = columns * (sheet.height / height)
    var frames: [[UInt8]] = []
    for index in 0..<count {
      let left = index % columns * width
      let top = index / columns * height
      var frame = [UInt8](repeating: 0, count: width * height * 4)
      for y in 0..<height {
        let from = ((top + y) * sheet.width + left) * 4
        frame.replaceSubrange(
          y * width * 4..<(y + 1) * width * 4, with: all[from..<from + width * 4])
      }
      frames.append(frame)
    }
    let animation = entry.frames.map {
      Animation(frames: $0.map { ($0.index, $0.ticks) }, interpolate: entry.interpolate)
    }
    return Source(
      width: width, height: height, frames: (animation == nil ? [frames[0]] : frames).map { [$0] },
      animation: animation)
  }

  /// A level's bytes with each colour multiplied by its alpha, rounded.
  static func premultiply(_ level: [UInt8]) -> [UInt8] {
    var out = level
    for i in stride(from: 0, to: out.count, by: 4) {
      let a = Int(out[i + 3])
      guard a < 255 else { continue }
      for c in 0..<3 { out[i + c] = UInt8((Int(out[i + c]) * a + 127) / 255) }
    }
    return out
  }

  /// A texture's pixels as bytes, red first, alpha not premultiplied, values as stored.
  static func straight(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
    guard
      let format = vImage_CGImageFormat(
        bitsPerComponent: 8, bitsPerPixel: 32,
        colorSpace: image.colorSpace?.model == .rgb
          ? image.colorSpace! : CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue))
    else { throw ModelError.invalidAsset("texture format") }
    let buffer = try vImage_Buffer(cgImage: image, format: format)
    defer { buffer.free() }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let rowBytes = min(width * 4, Int(buffer.width) * 4)
    bytes.withUnsafeMutableBytes { target in
      for y in 0..<min(height, Int(buffer.height)) {
        target.baseAddress!.advanced(by: y * width * 4).copyMemory(
          from: buffer.data.advanced(by: y * buffer.rowBytes), byteCount: rowBytes)
      }
    }
    return bytes
  }

  /// Stores a texture's frames, each given with its levels or with its full size alone (the
  /// levels then made here).
  private func store(
    id: UInt16, frames: [[[UInt8]]], width: Int, height: Int, animation: Animation?, made: Bool
  ) throws {
    guard width > 0, height > 0, width <= Self.maximumSize, height <= Self.maximumSize,
      !frames.isEmpty
    else {
      throw ModelError.overBudget(
        "its size, \(width) × \(height), is not 1 to \(Self.maximumSize) a side")
    }
    let size = SIMD2(width, height)
    let array: Int
    // An array of the size and kind with a freed run of the length or room at its end; past
    // 2,048 layers a size spills into another array.
    if let found = sizes.indices.first(where: {
      sizes[$0] == size && madeArray[$0] == made
        && (freeRuns[$0].contains { $0.count == frames.count }
          || layersUsed[$0] + frames.count <= Self.maximumLayers)
    }) {
      array = found
    } else {
      guard frames.count <= Self.maximumLayers else {
        throw ModelError.overBudget("more than \(Self.maximumLayers) frames")
      }
      // A made texture's array starts with room for it alone and doubles as more of its size
      // come (most sizes of made texture are met once or twice); file textures start at 16.
      let texture = try makeArray(
        size, layers: made ? min(Self.maximumLayers, frames.count) : 16)
      if let slot = sizes.indices.first(where: { sizes[$0] == nil }) {
        arrays[slot] = texture
        sizes[slot] = size
        madeArray[slot] = made
        array = slot
      } else {
        guard arrays.count < Self.maximumArrays else {
          throw ModelError.overBudget("no room left in the texture arrays")
        }
        arrays.append(texture)
        sizes.append(size)
        madeArray.append(made)
        layersUsed.append(0)
        layersLive.append(0)
        freeRuns.append([])
        array = arrays.count - 1
      }
      arguments = nil
    }
    let first: Int
    if let run = freeRuns[array].firstIndex(where: { $0.count == frames.count }) {
      first = freeRuns[array].remove(at: run).start
    } else {
      first = layersUsed[array]
      guard first + frames.count <= Self.maximumLayers else { throw ModelError.tooComplex }
      if first + frames.count > arrays[array].arrayLength {
        try grow(
          array,
          to: min(Self.maximumLayers, max(first + frames.count, arrays[array].arrayLength * 2)))
      }
      layersUsed[array] = first + frames.count
    }
    for (offset, levels) in frames.enumerated() {
      var level = levels[0]
      var size = SIMD2(width, height)
      for mip in 0..<arrays[array].mipmapLevelCount {
        arrays[array].replace(
          region: MTLRegionMake2D(0, 0, size.x, size.y), mipmapLevel: mip, slice: first + offset,
          withBytes: premultiplied ? Self.premultiply(level) : level, bytesPerRow: size.x * 4,
          bytesPerImage: size.x * size.y * 4)
        uploaded += level.count
        if mip + 1 < arrays[array].mipmapLevelCount {
          if mip + 1 < levels.count {
            level = levels[mip + 1]
            size = SIMD2(max(1, size.x / 2), max(1, size.y / 2))
          } else {
            (level, size) = Self.half(level, size)
          }
        }
      }
    }
    layersLive[array] += frames.count
    var animationIndex = UInt32.max
    if let animation {
      if let slot = freeAnimations.popLast() {
        animations[slot] = animation
        animationIndex = UInt32(slot)
      } else {
        animations.append(animation)
        animationIndex = UInt32(animations.count - 1)
      }
    }
    infos[id] = Info(
      array: UInt32(array), layer: UInt32(first), animation: animationIndex, unused: 0)
    if made {
      placements[id] = (
        array, first, frames.count, animation == nil ? nil : Int(animationIndex)
      )
    }
  }

  // The next smaller level of a texture: each 2 × 2 block averaged in linear light, weighted by
  // alpha, so transparent texels add no colour.
  static func half(_ pixels: [UInt8], _ size: SIMD2<Int>) -> ([UInt8], SIMD2<Int>) {
    let next = SIMD2(max(1, size.x / 2), max(1, size.y / 2))
    var result = [UInt8](repeating: 0, count: next.x * next.y * 4)
    guard pixels.count >= size.x * size.y * 4 else { return (result, next) }
    // Plain scalars and pointers, in the order of the vector maths it replaced (the same
    // bytes), so that making the levels of many small made textures stays cheap.
    linearTable.withUnsafeBufferPointer { table in
      pixels.withUnsafeBufferPointer { pixels in
        result.withUnsafeMutableBufferPointer { result in
          let width = size.x
          for y in 0..<next.y {
            let row0 = min(size.y - 1, y * 2) * width
            let row1 = min(size.y - 1, y * 2 + 1) * width
            for x in 0..<next.x {
              let column0 = min(width - 1, x * 2)
              let column1 = min(width - 1, x * 2 + 1)
              // Four clear texels make a clear one, already zero.
              if pixels[(row0 + column0) * 4 + 3] == 0, pixels[(row0 + column1) * 4 + 3] == 0,
                pixels[(row1 + column0) * 4 + 3] == 0, pixels[(row1 + column1) * 4 + 3] == 0
              {
                continue
              }
              var red: Float = 0
              var green: Float = 0
              var blue: Float = 0
              var alpha: Float = 0
              var tap = 0
              while tap < 4 {
                let i =
                  ((tap < 2 ? row0 : row1) + (tap & 1 == 0 ? column0 : column1)) * 4
                let a = Float(pixels[i + 3]) / 255
                red += table[Int(pixels[i])] * a
                green += table[Int(pixels[i + 1])] * a
                blue += table[Int(pixels[i + 2])] * a
                alpha += a
                tap += 1
              }
              let o = (y * next.x + x) * 4
              if alpha > 0 {
                result[o] = Self.encode(red / alpha)
                result[o + 1] = Self.encode(green / alpha)
                result[o + 2] = Self.encode(blue / alpha)
              }
              result[o + 3] = UInt8(max(0, min(255, (alpha / 4 * 255).rounded())))
            }
          }
        }
      }
    }
    return (result, next)
  }

  private static func encode(_ v: Float) -> UInt8 {
    let encoded = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    return UInt8(max(0, min(255, (encoded * 255).rounded())))
  }

  /// Each byte value decoded to linear light, as `OffscreenRenderer.linear` decodes it.
  private static let linearTable: [Float] = (0..<256).map {
    OffscreenRenderer.linear(SIMD3(repeating: Float($0)) / 255).x
  }

  private func makeArray(_ size: SIMD2<Int>, layers: Int) throws -> MTLTexture {
    try Self.makeArray(size, layers: layers, device: device)
  }

  private static func makeArray(_ size: SIMD2<Int>, layers: Int, device: MTLDevice) throws
    -> MTLTexture
  {
    let descriptor = MTLTextureDescriptor()
    descriptor.textureType = .type2DArray
    descriptor.pixelFormat = .rgba8Unorm
    descriptor.width = size.x
    descriptor.height = size.y
    descriptor.arrayLength = layers
    // Mipmapped, as SceneKit mipmaps its materials' textures by default; sampled nearest in
    // the nearest level.
    descriptor.mipmapLevelCount = levelCount(size)
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: descriptor) else {
      throw RenderError.allocation("a \(size.x) × \(size.y) texture array")
    }
    return texture
  }

  // A larger array with the layers of the old one copied in, on the CPU (the arrays are in
  // shared memory): no command queue, no wait for the GPU.
  private func grow(_ index: Int, to layers: Int) throws {
    let old = arrays[index]
    guard let size = sizes[index] else { throw RenderError.allocation("a released array") }
    let grown = try makeArray(size, layers: layers)
    var bytes = [UInt8](repeating: 0, count: size.x * size.y * 4)
    for slice in 0..<layersUsed[index] {
      var level = size
      for mip in 0..<old.mipmapLevelCount {
        let region = MTLRegionMake2D(0, 0, level.x, level.y)
        old.getBytes(
          &bytes, bytesPerRow: level.x * 4, bytesPerImage: level.x * level.y * 4, from: region,
          mipmapLevel: mip, slice: slice)
        grown.replace(
          region: region, mipmapLevel: mip, slice: slice, withBytes: bytes,
          bytesPerRow: level.x * 4, bytesPerImage: level.x * level.y * 4)
        level = SIMD2(max(1, level.x / 2), max(1, level.y / 2))
      }
    }
    arrays[index] = grown
    arguments = nil
  }

  /// The argument buffer of every array, slot by slot, and the arrays a draw must declare it
  /// uses.
  func binding() throws -> (arguments: MTLBuffer, arrays: [MTLTexture]) {
    try lock.withLock {
      if let arguments { return (arguments, arrays) }
      guard
        let buffer = device.makeBuffer(length: encoder.encodedLength, options: .storageModeShared)
      else { throw RenderError.allocation("the texture arguments") }
      encoder.setArgumentBuffer(buffer, offset: 0)
      var all = arrays
      all += Array(repeating: arrays[0], count: Self.maximumArrays - arrays.count)
      encoder.setTextures(all, range: 0..<Self.maximumArrays)
      arguments = buffer
      return (buffer, arrays)
    }
  }

  var layerCounts: [(size: SIMD2<Int>, layers: Int, capacity: Int)] {
    lock.withLock {
      sizes.indices.compactMap { index in
        sizes[index].map { ($0, layersLive[index], arrays[index].arrayLength) }
      }
    }
  }
}
