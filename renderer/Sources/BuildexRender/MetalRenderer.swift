import CoreGraphics
import Foundation
import Metal
import Synchronization
import simd

/// Where a picture is taken from and how it projects. The camera looks down its −Z axis, +Y up,
/// as a SceneKit camera does. Its position is in world blocks with double precision; the
/// shaders work relative to the block it is in.
struct RenderCamera {
  enum Projection {
    /// Field of view in degrees, across the height.
    case perspective(fieldOfView: Float, near: Float, far: Float)
    /// Half the height seen, in blocks.
    case orthographic(scale: Float, near: Float, far: Float)
  }
  var position: SIMD3<Double>
  var orientation: simd_quatf
  var projection: Projection
  /// The field of view, across the width, the sky is seen through from an orthographic camera.
  var skyFieldOfView: Float = 60

  /// The block the camera is in, and where in it.
  var cell: SIMD3<Int32> {
    SIMD3(Int32(floor(position.x)), Int32(floor(position.y)), Int32(floor(position.z)))
  }
  var fraction: SIMD3<Float> {
    SIMD3(
      Float(position.x - floor(position.x)), Float(position.y - floor(position.y)),
      Float(position.z - floor(position.z)))
  }

  /// From positions relative to the camera to clip space, depth reversed (1 near, 0 far).
  func viewProjection(aspect: Float) -> simd_float4x4 {
    let rotation = simd_float4x4(orientation.inverse)
    let projection: simd_float4x4
    switch self.projection {
    case .perspective(let fieldOfView, let near, let far):
      let f = 1 / tan(fieldOfView * .pi / 360)
      projection = simd_float4x4(
        columns: (
          [f / aspect, 0, 0, 0], [0, f, 0, 0], [0, 0, near / (far - near), -1],
          [0, 0, near * far / (far - near), 0]
        ))
    case .orthographic(let scale, let near, let far):
      projection = simd_float4x4(
        columns: (
          [1 / (scale * aspect), 0, 0, 0], [0, 1 / scale, 0, 0], [0, 0, 1 / (far - near), 0],
          [0, 0, far / (far - near), 1]
        ))
    }
    return projection * rotation
  }

  /// Why the camera cannot take a picture, or nil: a position outside the world, an
  /// orientation that is not a rotation, a projection that sees nothing.
  var problem: String? {
    guard [position.x, position.y, position.z].allSatisfy({ $0.isFinite && abs($0) <= 31_000_000 })
    else { return "the camera is not at a place in the world" }
    let q = orientation.vector
    let length = simd_length(q)
    guard q.x.isFinite, q.y.isFinite, q.z.isFinite, q.w.isFinite, abs(length - 1) < 0.01 else {
      return "the camera's orientation is not a rotation"
    }
    switch projection {
    case .perspective(let fieldOfView, let near, let far):
      guard fieldOfView.isFinite, fieldOfView > 0.01, fieldOfView < 179,
        near.isFinite, far.isFinite, near > 0, far > near * 1.0001
      else { return "the camera's perspective sees nothing" }
    case .orthographic(let scale, let near, let far):
      guard scale.isFinite, scale > 1e-6, near.isFinite, far.isFinite, near >= 0,
        far > near + 1e-6
      else { return "the camera's projection sees nothing" }
    }
    guard skyFieldOfView.isFinite, skyFieldOfView > 0.01, skyFieldOfView < 179 else {
      return "the camera's sky view sees nothing"
    }
    return nil
  }

  /// The direction the camera looks.
  var forward: SIMD3<Float> { orientation.act([0, 0, -1]) }
  var orthographic: Bool {
    if case .orthographic = projection { return true }
    return false
  }
}

/// What fills the picture behind the blocks.
enum RenderBackground {
  /// A colour in encoded (sRGB) values.
  case color(SIMD3<Float>)
  /// The snapshot's sky at the picture's time.
  case sky
}

/// The sky's textures: the sun, the eight moon phases and the End sky, premultiplied as
/// SnapshotSky samples them.
final class SkyTextures {
  let sun: MTLTexture
  let moons: [String: MTLTexture]
  let end: MTLTexture
  /// Textures the detail and portal shaders sample filtered or projected, stored as sRGB so
  /// the GPU decodes them before filtering, as SceneKit did: the item and armor glint and the
  /// End sky behind a portal.
  let itemGlint: MTLTexture
  let armorGlint: MTLTexture
  let portalSky: MTLTexture

  init(device: MTLDevice, root: URL, look: RenderContext.Look) throws {
    let assets = VanillaAssets(root: root)
    func load(_ name: String) throws -> MTLTexture {
      let pixels = try SnapshotSky.Pixels(assets.texture(name).image)
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba8Unorm, width: pixels.width, height: pixels.height, mipmapped: false)
      descriptor.usage = .shaderRead
      descriptor.storageMode = .shared
      guard let texture = device.makeTexture(descriptor: descriptor) else {
        throw RenderError.allocation("a sky texture")
      }
      texture.replace(
        region: MTLRegionMake2D(0, 0, pixels.width, pixels.height), mipmapLevel: 0,
        withBytes: pixels.bytes, bytesPerRow: pixels.width * 4)
      return texture
    }
    func loadSRGB(_ name: String) throws -> MTLTexture {
      // Decoded by the GPU before filtering in SceneKit's look; read as stored in the game's.
      let format: MTLPixelFormat = look == .game ? .rgba8Unorm : .rgba8Unorm_srgb
      let image = try assets.texture(name).image
      let bytes = try TextureArrays.straight(image, width: image.width, height: image.height)
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format, width: image.width, height: image.height, mipmapped: false)
      descriptor.usage = .shaderRead
      descriptor.storageMode = .shared
      guard let texture = device.makeTexture(descriptor: descriptor) else {
        throw RenderError.allocation("a detail texture")
      }
      texture.replace(
        region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
        withBytes: bytes, bytesPerRow: image.width * 4)
      return texture
    }
    itemGlint = try loadSRGB("minecraft:misc/enchanted_glint_item")
    armorGlint = try loadSRGB("minecraft:misc/enchanted_glint_armor")
    portalSky = try loadSRGB("minecraft:environment/end_sky")
    sun = try load(SkyParameters.sunTexture)
    end = try load(SkyParameters.endTexture)
    var moons: [String: MTLTexture] = [:]
    for phase in [
      "full_moon", "waning_gibbous", "third_quarter", "waning_crescent",
      "new_moon", "waxing_crescent", "first_quarter", "waxing_gibbous",
    ] {
      moons[phase] = try load(SkyParameters.moonTexture(phase))
    }
    self.moons = moons
  }
}

/// Draws uploaded snapshots into images, in SceneKit's order: the sky; detail with a negative
/// rendering order; opaque terrain, opaque detail, cutout terrain, cutout detail; end portals and
/// gateways; detail with a positive rendering order, ascending; then translucent terrain and
/// detail interleaved back to front (`TranslucentOrder`); at 4× multisampling,
/// resolved and read back. Usable from any thread; each call encodes and waits for its own
/// command buffer. A renderer keeps the translucent order of the last few snapshots it drew, so
/// a still camera, or one moving within the re-sort thresholds, sorts nothing again; two
/// renderers drawing one snapshot each keep their own.
final class OffscreenRenderer: @unchecked Sendable {
  let context: RenderContext

  /// What one picture cost to encode, for the probes.
  struct Statistics {
    var encodeSeconds: Double
    var drawCalls: Int
    var visibleSections: Int
    /// The time spent ordering the translucent pass (sorting sections again, placing items).
    var translucentSeconds: Double = 0
    var sectionsSorted: Int = 0
    var translucentIndicesWritten: Int = 0
  }
  private(set) var last = Statistics(encodeSeconds: 0, drawCalls: 0, visibleSections: 0)
  private let lock = NSLock()
  // One picture at a time: they share the kept buffers.
  private let drawing = NSLock()

  /// The slabs the translucent orders' index ranges are cut from: the context's by default.
  let indexSlabs: MeshSlabs
  /// Sorts each section's translucent quads front to back, the wrong way: only so that the
  /// parity harness can show it fails a wrong order.
  let frontToBack: Bool

  /// Where a view's renderer sorts translucent sections past a threshold: it draws the order it
  /// has meanwhile (nil: sorted in place before encoding, as a picture does).
  let deferred: TranslucentOrder.Deferred?

  init(
    context: RenderContext, indexSlabs: MeshSlabs? = nil, frontToBack: Bool = false,
    deferred: TranslucentOrder.Deferred? = nil
  ) {
    self.context = context
    self.indexSlabs = indexSlabs ?? context.slabs
    self.frontToBack = frontToBack
    self.deferred = deferred
  }

  /// Gives `new` the translucent orders this renderer kept for `old` where they draw the same
  /// meshes (a view going from a snapshot to a later one of mostly the same sections).
  func carryOrders(from old: MetalSnapshot, to new: MetalSnapshot) {
    drawing.withLock {
      let key = ObjectIdentifier(self)
      guard let previous = old.translucentOrders.withLock({ $0[key] }) else { return }
      order(for: new).adopt(from: previous, old: old, new: new)
    }
  }

  // The snapshots drawn last, most recent last, whose translucent orders this renderer keeps.
  // Each order is held by its snapshot (`MetalSnapshot.translucentOrders`), so it goes when the
  // snapshot goes, drawn again or not.
  private struct KeptOrder {
    weak var snapshot: MetalSnapshot?
  }
  private var orders: [KeptOrder] = []
  static let keptOrders = 4

  private func order(for snapshot: MetalSnapshot) -> TranslucentOrder {
    let key = ObjectIdentifier(self)
    orders.removeAll { $0.snapshot == nil }
    if let at = orders.firstIndex(where: { $0.snapshot === snapshot }) {
      orders.append(orders.remove(at: at))
      if let found = snapshot.translucentOrders.withLock({ $0[key] }) { return found }
    } else {
      if orders.count >= Self.keptOrders {
        orders.removeFirst().snapshot?.translucentOrders.withLock { $0[key] = nil }
      }
      orders.append(KeptOrder(snapshot: snapshot))
    }
    let made = TranslucentOrder(slabs: indexSlabs, frontToBack: frontToBack, deferred: deferred)
    snapshot.translucentOrders.withLock { $0[key] = made }
    return made
  }

  private func forgetOrdersLocked() {
    let key = ObjectIdentifier(self)
    for kept in orders { kept.snapshot?.translucentOrders.withLock { $0[key] = nil } }
    orders = []
  }

  /// Lets go of the translucent orders kept, and their index ranges.
  func forgetOrders() { drawing.withLock { forgetOrdersLocked() } }

  deinit { forgetOrdersLocked() }

  struct Frame {
    var viewProjection: simd_float4x4
    var cameraCell: SIMD4<Int32>
    var cameraFraction: SIMD4<Float>
  }

  struct SkyUniforms {
    var inverseViewProjection: simd_float4x4
    var sunDirection: SIMD4<Float>
    var top: SIMD4<Float>
    var horizon: SIMD4<Float>
    var daylight: Float
    var rain: Float
    var dimension: UInt32
    var unused: UInt32 = 0
  }

  /// A picture of `snapshot` from `camera`, `width` × `height` pixels, lit at `time` (clear
  /// weather, full moon, as every preview), its textures at game tick `tick` and its moving
  /// parts, glint and portals `seconds` after it was first shown (`tick` / 20 when not given).
  /// The largest picture: 8192 pixels a side and 16,777,216 pixels (4096² or 8192 × 2048).
  static let maximumSide = 8192
  static let maximumPixels = 16_777_216

  /// `overlay`: marks drawn with the blocks, hidden by what is in front of them (annotations),
  /// with label images made for this picture; `overlayGeometry`, marks already on the GPU (a
  /// view's), drawn instead.
  func render(
    _ snapshot: MetalSnapshot, camera: RenderCamera, width: Int, height: Int, time: Int64,
    tick: Int = 0, seconds: Double? = nil, background: RenderBackground,
    overlay: PictureOverlay? = nil, overlayGeometry: OverlayGeometry? = nil
  ) throws -> CGImage {
    // The command buffer, the targets and the picture's bytes are autoreleased: let go per
    // picture, not when the caller's pool drains.
    try drawing.withLock {
      try autoreleasepool {
        try Self.check(width: width, height: height)
        if let problem = camera.problem { throw RenderError.camera(problem) }
        let target = try Target(
          context: context, format: context.colorFormat, width: width, height: height)
        guard let commands = context.queue.makeCommandBuffer() else {
          throw RenderError.allocation("a command buffer")
        }
        let geometry =
          try overlayGeometry
          ?? overlay.flatMap {
            try $0.isEmpty
              ? nil
              : OverlayGeometry(
                $0, context: context, camera: camera, pictureWidth: width, pictureHeight: height)
          }
        _ = try encodeLocked(
          snapshot, camera: camera, target: target, commands: commands, time: time, tick: tick,
          seconds: seconds, background: background, overlay: geometry, slot: 0)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error {
          let error = error as NSError
          if error.domain == MTLCommandBufferErrorDomain,
            error.code == Int(MTLCommandBufferError.deviceRemoved.rawValue)
          {
            throw RenderError.deviceLost
          }
          throw RenderError.gpu(error.localizedDescription)
        }
        return try Self.image(target.resolve, width: width, height: height)
      }
    }
  }

  /// Whether a picture of this size can be drawn.
  static func check(width: Int, height: Int) throws {
    guard width > 0, height > 0, width <= maximumSide, height <= maximumSide,
      width * height <= maximumPixels
    else {
      throw RenderError.allocation("a \(width) × \(height) picture")
    }
  }

  /// Where a frame is drawn: colour and depth at 4× multisampling, kept in tile memory only,
  /// resolved into `resolve` (a picture's texture or a view's drawable).
  struct Target {
    let color: MTLTexture
    let depth: MTLTexture
    let resolve: MTLTexture
    let pipelines: RenderContext.Pipelines
    var width: Int { resolve.width }
    var height: Int { resolve.height }

    /// Targets for a picture of `format`, resolved into a texture the CPU can read.
    init(context: RenderContext, format: MTLPixelFormat, width: Int, height: Int) throws {
      let resolve = try Self.texture(
        context.device, format, width: width, height: height, samples: 1, storage: .shared)
      try self.init(context: context, resolve: resolve)
    }

    /// Targets resolved into `resolve`, of its size and format.
    init(context: RenderContext, resolve: MTLTexture) throws {
      let width = resolve.width
      let height = resolve.height
      self.resolve = resolve
      pipelines = try context.pipelines(for: resolve.pixelFormat)
      color = try Self.texture(
        context.device, resolve.pixelFormat, width: width, height: height,
        samples: RenderContext.sampleCount, storage: .memoryless)
      depth = try Self.texture(
        context.device, RenderContext.depthFormat, width: width, height: height,
        samples: RenderContext.sampleCount, storage: .memoryless)
    }

    /// The same multisampled targets resolved into `resolve`, which is of their size.
    func resolving(into resolve: MTLTexture) -> Target? {
      guard resolve.width == width, resolve.height == height,
        resolve.pixelFormat == pipelines.colorFormat
      else { return nil }
      return Target(color: color, depth: depth, resolve: resolve, pipelines: pipelines)
    }

    private init(
      color: MTLTexture, depth: MTLTexture, resolve: MTLTexture,
      pipelines: RenderContext.Pipelines
    ) {
      self.color = color
      self.depth = depth
      self.resolve = resolve
      self.pipelines = pipelines
    }

    static func texture(
      _ device: MTLDevice, _ format: MTLPixelFormat, width: Int, height: Int, samples: Int,
      storage: MTLStorageMode
    ) throws -> MTLTexture {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format, width: width, height: height, mipmapped: false)
      descriptor.textureType = samples > 1 ? .type2DMultisample : .type2D
      descriptor.sampleCount = samples
      descriptor.usage = samples > 1 ? .renderTarget : [.renderTarget, .shaderRead]
      descriptor.storageMode = storage
      guard let texture = device.makeTexture(descriptor: descriptor) else {
        throw RenderError.allocation("a \(width) × \(height) render target")
      }
      return texture
    }
  }

  /// What one frame showed, for a view deciding when to draw again.
  struct FrameReport {
    /// How the meshes in view change while nothing else does.
    var animation: MeshAnimation
    /// Translucent sections whose order is being worked out for the frame's camera.
    var pendingSorts: Int
    /// Index ranges replaced by sorts this frame swapped in: released once its commands
    /// complete.
    var retired: [MeshSlabs.Range] = []
    /// What the frame reads that the renderer may let go of meanwhile (its translucent order,
    /// with the index ranges): to be held until the frame's commands complete.
    var holds: [AnyObject] = []
  }

  /// Encodes a frame of `snapshot` into `target` on `commands`, which the caller commits. A view
  /// with frames in flight gives each its own `slot` (0 to `slots` − 1) for the per-frame
  /// buffers. The camera and size are checked first.
  func encode(
    _ snapshot: MetalSnapshot, camera: RenderCamera, target: Target, commands: MTLCommandBuffer,
    time: Int64, tick: Int = 0, seconds: Double? = nil, background: RenderBackground,
    overlay: OverlayGeometry? = nil, slot: Int = 0
  ) throws -> FrameReport {
    try drawing.withLock {
      try Self.check(width: target.width, height: target.height)
      if let problem = camera.problem { throw RenderError.camera(problem) }
      return try encodeLocked(
        snapshot, camera: camera, target: target, commands: commands, time: time, tick: tick,
        seconds: seconds, background: background, overlay: overlay, slot: slot)
    }
  }

  /// Per-frame buffers kept for this many frames in flight.
  static let slots = 3

  private func encodeLocked(
    _ snapshot: MetalSnapshot, camera: RenderCamera, target: Target, commands: MTLCommandBuffer,
    time: Int64, tick: Int, seconds: Double?, background: RenderBackground,
    overlay: OverlayGeometry?, slot: Int
  ) throws -> FrameReport {
    let seconds = seconds.flatMap { $0.isFinite ? max(0, $0) : nil } ?? Double(max(0, tick)) / 20
    let slot = min(max(0, slot), Self.slots - 1)
    let pipelines = target.pipelines
    let width = target.width
    let height = target.height
    let started = Date()
    let aspect = Float(width) / Float(height)
    let viewProjection = camera.viewProjection(aspect: aspect)
    let cell = camera.cell
    var frame = Frame(
      viewProjection: viewProjection, cameraCell: SIMD4(cell, 0),
      cameraFraction: SIMD4(camera.fraction, 0))
    let environment = snapshot.environment.atTime(time)
    let lightmap = (0..<256).map { SIMD4(environment.light(sky: $0 >> 4, block: $0 & 15), 1) }
    let states = context.textures.animationStates(at: tick)
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target.color
    pass.colorAttachments[0].resolveTexture = target.resolve
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .multisampleResolve
    if case .color(let value) = background {
      // In the game's look the clear colour is written as given; in SceneKit's the target
      // encodes it.
      let linear = context.look == .game ? value : Self.linear(value)
      pass.colorAttachments[0].clearColor = MTLClearColor(
        red: Double(linear.x), green: Double(linear.y), blue: Double(linear.z), alpha: 1)
    }
    pass.depthAttachment.texture = target.depth
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 0
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
      throw RenderError.allocation("a command encoder")
    }
    var draws = 0
    // The buffer bound at vertex index 0: meshes in one slab only move its offset.
    var bound: MTLBuffer?
    func bind(_ range: MeshSlabs.Range) {
      if bound === range.buffer {
        encoder.setVertexBufferOffset(range.offset, index: 0)
      } else {
        encoder.setVertexBuffer(range.buffer, offset: range.offset, index: 0)
        bound = range.buffer
      }
    }
    // The sky, behind everything.
    if case .sky = background {
      let parameters = SkyParameters(
        record: snapshot.record, conditions: environment.conditions, skyColor: snapshot.skyColor)
      // The sky is seen through a perspective even from an orthographic camera, as SceneKit
      // draws its background: its field of view across the width.
      var skyCamera = camera
      if case .orthographic(_, let near, let far) = camera.projection {
        let across = camera.skyFieldOfView * .pi / 360
        skyCamera.projection = .perspective(
          fieldOfView: atan(tan(across) / aspect) * 360 / .pi, near: near, far: far)
      }
      var sky = SkyUniforms(
        inverseViewProjection: skyCamera.viewProjection(aspect: aspect).inverse,
        sunDirection: SIMD4(parameters.sunDirection, 0), top: SIMD4(parameters.top, 0),
        horizon: SIMD4(parameters.horizon, 0), daylight: parameters.daylight,
        rain: parameters.rain, dimension: parameters.nether ? 1 : parameters.end ? 2 : 0)
      encoder.setRenderPipelineState(pipelines.sky)
      encoder.setDepthStencilState(context.depthNone)
      encoder.setFragmentBytes(&sky, length: MemoryLayout<SkyUniforms>.stride, index: 0)
      encoder.setFragmentTexture(snapshot.sunAndMoon.sun, index: 0)
      encoder.setFragmentTexture(
        snapshot.sunAndMoon.moons[parameters.moonPhase] ?? snapshot.sunAndMoon.sun, index: 1)
      encoder.setFragmentTexture(snapshot.sunAndMoon.end, index: 2)
      encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      draws += 1
    }
    encoder.setCullMode(.back)
    encoder.setFrontFacing(.counterClockwise)
    encoder.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
    lightmap.withUnsafeBytes {
      encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 3)
    }
    encoder.setFragmentBuffer(snapshot.textureTable, offset: 0, index: 0)
    if states.isEmpty {
      var none = SIMD4<UInt32>.zero
      encoder.setFragmentBytes(&none, length: 16, index: 1)
    } else {
      let buffer = try states.withUnsafeBytes {
        try kept(.states, $0, "the animation states", slot: slot)
      }
      encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
    }
    let textureBinding = try context.textures.binding()
    encoder.setFragmentBuffer(textureBinding.arguments, offset: 0, index: 4)
    encoder.useResources(textureBinding.arrays, usage: .read, stages: .fragment)
    // Sections the camera can see.
    let visibleIndices = snapshot.sections.indices.filter {
      Self.inside(snapshot.sections[$0].coord, camera: camera, viewProjection)
    }
    let visible = visibleIndices.map { snapshot.sections[$0] }
    let indices = try context.quadIndices(
      for: snapshot.sections.map { $0.translucentStart }.max() ?? 1)
    encoder.setRenderPipelineState(pipelines.opaque)
    encoder.setDepthStencilState(context.depthWrite)
    // Opaque textures first, then cutout textures, nearest sections last.
    let distances = visible.map { Self.depth(Self.center($0.coord), camera) }
    let byDistance = visible.indices.sorted {
      distances[$0] != distances[$1] ? distances[$0] > distances[$1] : $0 < $1
    }.map { visible[$0] }
    // Detail meshes in view and their parts' poses this picture.
    let visibleDetailIndices = snapshot.details.indices.filter {
      let detail = snapshot.details[$0]
      return Self.inside(
        low: SIMD3<Double>(detail.origin) + SIMD3<Double>(detail.low),
        high: SIMD3<Double>(detail.origin) + SIMD3<Double>(detail.high), camera: camera,
        viewProjection)
    }
    let visibleDetails = visibleDetailIndices.map { snapshot.details[$0] }
    var partBases: [Int] = []
    var poses: [PartPoses.State] = []
    for detail in visibleDetails {
      partBases.append(poses.count)
      for part in detail.parts {
        poses.append(
          PartPoses.state(part, seconds: seconds, cameraOrientation: camera.orientation))
      }
      // Each mesh's parts start on a 256-byte boundary (16 states of 80 bytes is 1280).
      while poses.count % 16 != 0 { poses.append(PartPoses.still) }
    }
    if poses.isEmpty { poses.append(PartPoses.still) }
    let stateSize = MemoryLayout<PartPoses.State>.stride
    let partBuffer = try poses.withUnsafeBytes {
      try kept(.parts, $0, "the part poses", slot: slot)
    }
    let detailIndices = try context.quadIndices(
      for: snapshot.details.map { $0.translucentStart }.max() ?? 1)
    var detailUniforms = SIMD4<Float>(
      Float(PartPoses.local(seconds, period: 82.5, repeats: true)), 0, 0, 0)
    // The detail runs whose rendering order and kind `select` picks, mesh by mesh.
    func drawDetails(_ select: (MetalSnapshot.Detail.Run) -> Bool) {
      var bound = false
      for (index, detail) in visibleDetails.enumerated() {
        let runs = detail.runs.filter(select)
        guard !runs.isEmpty else { continue }
        if !bound {
          encoder.setRenderPipelineState(pipelines.detail)
          encoder.setDepthStencilState(context.depthWrite)
          encoder.setFragmentBytes(&detailUniforms, length: 16, index: 2)
          encoder.setFragmentTexture(snapshot.sunAndMoon.itemGlint, index: 32)
          encoder.setFragmentTexture(snapshot.sunAndMoon.armorGlint, index: 33)
          bound = true
        }
        var origin = SIMD4<Int32>(detail.origin, 0)
        bind(detail.range)
        encoder.setVertexBytes(&origin, length: 16, index: 2)
        encoder.setVertexBuffer(partBuffer, offset: partBases[index] * stateSize, index: 4)
        for run in runs {
          encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: run.count * 6, indexType: .uint32,
            indexBuffer: detailIndices, indexBufferOffset: run.start * 24)
          draws += 1
        }
      }
      if bound {
        encoder.setRenderPipelineState(pipelines.opaque)
        encoder.setDepthStencilState(context.depthWrite)
      }
    }
    // As SceneKit drew them: by rendering order, and within an order opaque textures before
    // cutout ones (across every mesh), terrain before detail.
    let orders = Set(visibleDetails.flatMap { detail in detail.runs.map(\.order) }).sorted()
    for order in orders where order < 0 {
      drawDetails { $0.order == order && !$0.cutout }
      drawDetails { $0.order == order && $0.cutout }
    }
    for cutout in [false, true] {
      for section in byDistance {
        let quads = cutout ? section.cutoutQuads : section.opaqueQuads
        guard quads > 0 else { continue }
        var origin = SIMD4<Int32>(
          section.coord.x * 16, section.coord.y * 16, section.coord.z * 16, 0)
        bind(section.range)
        encoder.setVertexBytes(&origin, length: 16, index: 2)
        encoder.drawIndexedPrimitives(
          type: .triangle, indexCount: quads * 6, indexType: .uint32, indexBuffer: indices,
          indexBufferOffset: cutout ? section.opaqueQuads * 24 : 0)
        draws += 1
      }
      drawDetails { $0.order == 0 && $0.cutout == cutout }
    }
    // End portals and gateways.
    let portals = byDistance.filter { $0.portalQuads > 0 }
    if !portals.isEmpty {
      encoder.setRenderPipelineState(pipelines.portal)
      var portalTime = Float(PartPoses.local(seconds, period: 1200, repeats: true))
      encoder.setFragmentBytes(&portalTime, length: 4, index: 2)
      encoder.setFragmentTexture(snapshot.sunAndMoon.portalSky, index: 32)
      for section in portals {
        var origin = SIMD4<Int32>(
          section.coord.x * 16, section.coord.y * 16, section.coord.z * 16, 0)
        bind(section.range)
        encoder.setVertexBytes(&origin, length: 16, index: 2)
        encoder.drawIndexedPrimitives(
          type: .triangle, indexCount: section.portalQuads * 6, indexType: .uint32,
          indexBuffer: indices, indexBufferOffset: (section.opaqueQuads + section.cutoutQuads) * 24)
        draws += 1
      }
      encoder.setRenderPipelineState(pipelines.opaque)
    }
    for order in orders where order > 0 {
      drawDetails { $0.order == order && !$0.cutout }
      drawDetails { $0.order == order && $0.cutout }
    }
    // Marks, drawn as SceneKit drew the annotation nodes: flat, opaque, before the
    // translucent pass.
    if let overlay {
      draws += try drawOverlay(overlay, camera: camera, pipelines: pipelines, encoder: encoder)
      bound = nil
    }
    // The translucent pass: sections back to front, each one's quads in the order kept for
    // them, the translucent detail items between and inside them by depth.
    let ordering = Date()
    let order = order(for: snapshot)
    let plan = try order.plan(
      snapshot, camera: camera, sections: visibleIndices, details: visibleDetailIndices,
      partBases: partBases, poses: poses)
    let translucentSeconds = Date().timeIntervalSince(ordering)
    if !plan.draws.isEmpty {
      encoder.setDepthStencilState(context.depthRead)
      encoder.setFragmentBytes(&detailUniforms, length: 16, index: 2)
      encoder.setFragmentTexture(snapshot.sunAndMoon.itemGlint, index: 32)
      encoder.setFragmentTexture(snapshot.sunAndMoon.armorGlint, index: 33)
      let detailOrder =
        plan.detailIndices.isEmpty
        ? nil
        : try plan.detailIndices.withUnsafeBytes {
          try kept(.detailOrder, $0, "the translucent order", slot: slot)
        }
      var position: [Int: Int] = [:]
      for (at, index) in visibleDetailIndices.enumerated() { position[index] = at }
      var terrainBound: Bool?
      for draw in plan.draws {
        switch draw {
        case .section(let index, let start, let count):
          guard let range = order.indexRange(index) else { continue }
          let section = snapshot.sections[index]
          if terrainBound != true {
            encoder.setRenderPipelineState(pipelines.translucent)
            terrainBound = true
          }
          var origin = SIMD4<Int32>(
            section.coord.x * 16, section.coord.y * 16, section.coord.z * 16, 0)
          bind(section.range)
          encoder.setVertexBytes(&origin, length: 16, index: 2)
          encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: count, indexType: .uint32, indexBuffer: range.buffer,
            indexBufferOffset: range.offset + start * 4)
        case .detail(let index, let start, let count):
          guard let detailOrder, let at = position[index] else { continue }
          let detail = snapshot.details[index]
          if terrainBound != false {
            encoder.setRenderPipelineState(pipelines.detailTranslucent)
            terrainBound = false
          }
          var origin = SIMD4<Int32>(detail.origin, 0)
          bind(detail.range)
          encoder.setVertexBytes(&origin, length: 16, index: 2)
          encoder.setVertexBuffer(partBuffer, offset: partBases[at] * stateSize, index: 4)
          encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: count, indexType: .uint32, indexBuffer: detailOrder,
            indexBufferOffset: start * 4)
        }
        draws += 1
      }
    }
    encoder.endEncoding()
    let encoded = Date().timeIntervalSince(started)
    lock.withLock {
      last = Statistics(
        encodeSeconds: encoded, drawCalls: draws, visibleSections: visible.count,
        translucentSeconds: translucentSeconds,
        sectionsSorted: plan.sectionsSorted, translucentIndicesWritten: plan.indicesWritten)
    }
    return FrameReport(
      animation: snapshot.animation(sections: visibleIndices, details: visibleDetailIndices),
      pendingSorts: plan.pendingSorts, retired: plan.retired, holds: [order])
  }

  var statistics: Statistics { lock.withLock { last } }

  struct OverlayFrame {
    var origin: SIMD4<Int32>
    var right: SIMD4<Float>
    var up: SIMD4<Float>
  }

  // Draws the marks' lines, then each label over its image. Returns the draw calls.
  private func drawOverlay(
    _ overlay: OverlayGeometry, camera: RenderCamera, pipelines: RenderContext.Pipelines,
    encoder: MTLRenderCommandEncoder
  ) throws -> Int {
    guard let buffer = overlay.buffer else { return 0 }
    var draws = 0
    var marks = OverlayFrame(
      origin: SIMD4(overlay.origin, 0), right: SIMD4(camera.orientation.act([1, 0, 0]), 0),
      up: SIMD4(camera.orientation.act([0, 1, 0]), 0))
    encoder.setRenderPipelineState(pipelines.overlay)
    encoder.setDepthStencilState(context.depthWrite)
    encoder.setCullMode(.none)
    encoder.setVertexBuffer(buffer, offset: 0, index: 0)
    encoder.setVertexBytes(&marks, length: MemoryLayout<OverlayFrame>.stride, index: 2)
    if overlay.lineVertices > 0 {
      // The lines read no label; one is bound so the shader's texture is never missing.
      encoder.setFragmentTexture(try blankLabel(), index: 0)
      encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: overlay.lineVertices)
      draws += 1
    }
    for label in overlay.labels {
      encoder.setFragmentTexture(label.texture, index: 0)
      encoder.drawPrimitives(type: .triangle, vertexStart: label.first, vertexCount: label.count)
      draws += 1
    }
    encoder.setCullMode(.back)
    encoder.setRenderPipelineState(pipelines.opaque)
    return draws
  }

  private var blank: MTLTexture?
  // A 1 × 1 label of no coverage, made once.
  private func blankLabel() throws -> MTLTexture {
    if let blank { return blank }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    guard let texture = context.device.makeTexture(descriptor: descriptor) else {
      throw RenderError.allocation("an annotation label")
    }
    var zero: UInt8 = 0
    texture.replace(
      region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 1)
    blank = texture
    return texture
  }

  // Buffers for per-picture data, kept from picture to picture and made larger when needed.
  // Only the picture being drawn uses them: pictures are drawn one at a time.
  private enum Kept: Int, CaseIterable {
    case states, parts, detailOrder
  }
  private var keptBuffers = [MTLBuffer?](
    repeating: nil, count: Kept.allCases.count * OffscreenRenderer.slots)

  private func kept(
    _ role: Kept, _ bytes: UnsafeRawBufferPointer, _ what: String, slot: Int
  ) throws -> MTLBuffer {
    let length = max(16, bytes.count)
    let place = slot * Kept.allCases.count + role.rawValue
    if let found = keptBuffers[place], found.length >= length {
      if let base = bytes.baseAddress {
        found.contents().copyMemory(from: base, byteCount: bytes.count)
      }
      return found
    }
    var size = 4096
    while size < length { size *= 2 }
    guard let made = context.device.makeBuffer(length: size, options: .storageModeShared) else {
      throw RenderError.allocation(what)
    }
    RendererCounters.counted(.pictureBuffers)
    if let base = bytes.baseAddress {
      made.contents().copyMemory(from: base, byteCount: bytes.count)
    }
    keptBuffers[place] = made
    return made
  }

  static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(
      c.x <= 0.04045 ? c.x / 12.92 : pow((c.x + 0.055) / 1.055, 2.4),
      c.y <= 0.04045 ? c.y / 12.92 : pow((c.y + 0.055) / 1.055, 2.4),
      c.z <= 0.04045 ? c.z / 12.92 : pow((c.z + 0.055) / 1.055, 2.4))
  }

  private static func center(_ coord: SectionCoord) -> SIMD3<Double> {
    SIMD3(Double(coord.x) * 16 + 8, Double(coord.y) * 16 + 8, Double(coord.z) * 16 + 8)
  }

  // How far a point is, to order translucent quads as the old renderer did: squared distance
  // in perspective, along the view in orthographic.
  private static func depth(_ point: SIMD3<Double>, _ camera: RenderCamera) -> Float {
    let delta = SIMD3<Float>(point - camera.position)
    return camera.orthographic ? simd_dot(delta, camera.forward) : simd_length_squared(delta)
  }

  // Whether any of a section's box (with the 8-block reach of its vertices) is in view.
  private static func inside(
    _ coord: SectionCoord, camera: RenderCamera, _ viewProjection: simd_float4x4
  ) -> Bool {
    let low = SIMD3(Double(coord.x) * 16, Double(coord.y) * 16, Double(coord.z) * 16) - 8
    return inside(low: low, high: low + 32, camera: camera, viewProjection)
  }

  // Whether any of a box, in block positions, is in view.
  private static func inside(
    low world: SIMD3<Double>, high worldHigh: SIMD3<Double>, camera: RenderCamera,
    _ viewProjection: simd_float4x4
  ) -> Bool {
    let low = SIMD3<Float>(world - camera.position)
    let high = SIMD3<Float>(worldHigh - camera.position)
    // A bit per clip plane, cleared when a corner is inside it.
    var outside = 0b111111
    for corner in 0..<8 {
      let p = SIMD3<Float>(
        corner & 1 == 0 ? low.x : high.x, corner & 2 == 0 ? low.y : high.y,
        corner & 4 == 0 ? low.z : high.z)
      let clip = viewProjection * SIMD4(p, 1)
      if clip.x >= -clip.w { outside &= ~1 }
      if clip.x <= clip.w { outside &= ~2 }
      if clip.y >= -clip.w { outside &= ~4 }
      if clip.y <= clip.w { outside &= ~8 }
      if clip.z >= 0 { outside &= ~16 }
      if clip.z <= clip.w { outside &= ~32 }
    }
    return outside == 0
  }

  private static func image(_ texture: MTLTexture, width: Int, height: Int) throws -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    texture.getBytes(
      &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    for i in stride(from: 3, to: bytes.count, by: 4) { bytes[i] = 255 }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw RenderError.allocation("the picture") }
    return image
  }
}
