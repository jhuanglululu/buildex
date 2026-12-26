import CoreGraphics
import Foundation
import simd

/// Where a picture is taken from.
public enum PictureCamera: Sendable {
  /// A named view fitted to the capture's box.
  case view(PictureView)
  /// A perspective camera at `eye` looking at `target`, absolute world coordinates, `fov`
  /// degrees across the height.
  case pose(eye: SIMD3<Double>, lookAt: SIMD3<Double>, fov: Double)
}

/// A capture read from its manifest and the section store, meshed on the GPU the first time a
/// picture of it is taken.
public final class Capture {
  /// The capture's name: the manifest's `name`, or its file name without `.json`.
  public let name: String
  let record: SnapshotRecord
  /// The meshes of the last picture and what of the capture they hold.
  fileprivate var snapshot: MetalSnapshot?
  fileprivate var meshed: MeshSelection?
  /// The last picture's particles: for which time and types, the snapshot drawing them with
  /// the meshes of `snapshot` (nil when there were none), and what they could not draw.
  fileprivate var particles: Particles?
  struct Particles {
    var time: Int64
    var types: Set<ParticleType>
    var base: MetalSnapshot
    var snapshot: MetalSnapshot?
    var unsupported: Set<String>
  }

  init(name: String, record: SnapshotRecord) {
    self.name = name
    self.record = record
  }
}

/// Takes pictures of captures, headless. One per process: the assets, the GPU context and the
/// meshes are shared by every capture it reads, so sections that several captures list are read
/// and decoded once, and meshed once where their neighbours and the box's cut agree.
public final class CapturePictures {
  /// Seconds spent so far, for timing a run.
  public struct Timings: Sendable {
    /// Making the GPU context: the device, the shader library and the pipelines.
    public var context = 0.0
    /// Reading manifests, section files and entities, and lighting them.
    public var reading = 0.0
    /// Working out the light of captures (part of `reading`).
    public var lighting = 0.0
    /// Meshing sections and uploading meshes and their textures (read from the assets as they
    /// are first named).
    public var meshing = 0.0
    /// Drawing and reading back pictures.
    public var drawing = 0.0
    /// Encoding pictures as PNG.
    public var encoding = 0.0
    /// Section files read and decoded.
    public var sectionsDecoded = 0
    /// Section meshes built (sections drawn from meshes already built are not counted).
    public var sectionsMeshed = 0
    /// Working out particles and meshing them.
    public var particles = 0.0
    /// Particles drawn in the last picture.
    public var particleCount = 0
  }
  public private(set) var timings = Timings()

  private let store: CaptureStore
  private let skins: URL?
  private let context: RenderContext
  private let assets: AssetCache
  private let renderer: OffscreenRenderer

  /// The version of Minecraft the assets were extracted from.
  public let assetsVersion: String

  public struct Failure: LocalizedError {
    public var reason: String
    public var errorDescription: String? { reason }
    public init(reason: String) { self.reason = reason }
  }

  /// Pictures from the vanilla assets in `assets` (the layout `extract-assets.py` writes) and the
  /// section store `sections`. Skins are read from `skins` (`<hex>.png` for a texture URL ending
  /// in `<hex>`); a skin not there, and every skin when `skins` is nil, is the default skin.
  public init(assets: URL, sections: URL, skins: URL? = nil) throws {
    let manifest = assets.appendingPathComponent("manifest.json")
    guard let data = FileManager.default.contents(atPath: manifest.path),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let version = json["version"] as? String
    else {
      throw Failure(
        reason: "\(assets.path) holds no extracted Minecraft assets (no manifest.json with a version).")
    }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: sections.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw Failure(reason: "The section store \(sections.path) is not a folder.") }
    assetsVersion = version
    VanillaAssets.directory = assets
    store = CaptureStore(directory: sections)
    self.skins = skins
    let started = Date()
    context = try RenderContext.shared()
    renderer = OffscreenRenderer(context: context)
    self.assets = try AssetCache.shared(version: version)
    timings.context = Date().timeIntervalSince(started)
  }

  /// The capture of the manifest at `url`, without what `cut` leaves out.
  public func capture(_ url: URL, cut: PictureCut = .none) throws -> Capture {
    let started = Date()
    defer { timings.reading += Date().timeIntervalSince(started) }
    let manifest = try CaptureManifest.read(url)
    guard manifest.minecraftVersion == assetsVersion else {
      throw Failure(
        reason:
          "The capture \(url.path) is of Minecraft \(manifest.minecraftVersion), but the assets are of \(assetsVersion)."
      )
    }
    let name = manifest.name ?? url.deletingPathExtension().lastPathComponent
    guard !name.isEmpty, !name.contains("/") else {
      throw Failure(reason: "The capture name \"\(name)\" of \(url.path) cannot name a file.")
    }
    let record = try store.record(manifest, name: name, path: url.path, cut: cut)
    timings.sectionsDecoded = store.decodedCount
    timings.lighting = store.lightSeconds
    return Capture(name: name, record: record)
  }

  /// A picture of `capture` from `camera`, `width` × `height` pixels, as PNG, lit for the time
  /// of day `time` in ticks (0 to 23999; the moon is always full), drawing what `show` selects.
  /// Pictures of one capture with different selections share its section meshes; only its
  /// entities are meshed again when the selection of blocks or entity types changes.
  public func picture(
    _ capture: Capture, camera: PictureCamera, width: Int, height: Int,
    time: Int64 = PictureTime.noon, show: PictureShow = .standard
  ) throws -> Data
  {
    try OffscreenRenderer.check(width: width, height: height)
    let meshing = show.meshing
    if capture.snapshot == nil || capture.meshed != meshing {
      let started = Date()
      let before = RendererCounters.snapshot()
      let prepared = try VanillaAssets.installed(version: assetsVersion)
      SkinLibrary.prepare(SkinLibrary.needs(capture.record), folder: skins, assets: prepared)
      capture.snapshot = try MetalSnapshot.build(
        record: capture.record, selection: meshing, skins: prepared, context: context,
        assets: assets)
      capture.meshed = meshing
      timings.meshing += Date().timeIntervalSince(started)
      timings.sectionsMeshed += RendererCounters.since(before)[.sectionMeshJobs] ?? 0
    }
    let render: RenderCamera
    switch camera {
    case .view(let view):
      render = view.pose(box: capture.record.coreBounds, aspect: Double(width) / Double(height))
        .camera(fov: PictureView.fieldOfView)
    case .pose(let eye, let target, let fov):
      guard fov.isFinite, fov > 0, fov < 180 else {
        throw Failure(reason: "The field of view \(fov) is not between 0 and 180 degrees.")
      }
      guard simd_length(target - eye) > 1e-6 else {
        throw Failure(reason: "The eye and the point it looks at are the same.")
      }
      render = CameraPose(eye: eye, lookingAt: target).camera(fov: fov)
    }
    let snapshot = try particleSnapshot(capture, time: time, types: show.particles)
    let background: RenderBackground
    if show.sky {
      background = .sky
    } else {
      // The horizon's colour at `time`, as the sky draws it below the horizon.
      let horizon = SkyParameters(
        record: capture.record, conditions: snapshot.environment.atTime(time).conditions,
        skyColor: snapshot.skyColor
      ).horizon
      background = .color((simd_clamp(horizon, .zero, .one) * 255).rounded(.down) / 255)
    }
    var started = Date()
    let image = try renderer.render(
      snapshot, camera: render, width: width, height: height, time: time,
      background: background,
      overlay: NameLabels.overlay(capture.record, camera: render, height: height, show: show))
    timings.drawing += Date().timeIntervalSince(started)
    started = Date()
    defer { timings.encoding += Date().timeIntervalSince(started) }
    return try PNGWriter.png(image)
  }

  /// The texture URLs of every skin and cape the captures of `manifests` need (players,
  /// mannequins, player heads, head items), each once, sorted, as written in their textures
  /// properties. Reads the manifests, their sections and entities from `sections`; no assets.
  public static func skinURLs(sections: URL, manifests: [URL]) throws -> [String] {
    let store = CaptureStore(directory: sections, light: FullSkyLight())
    var urls = Set<String>()
    for url in manifests {
      let manifest = try CaptureManifest.read(url)
      let record = try store.record(
        manifest, name: manifest.name ?? url.deletingPathExtension().lastPathComponent,
        path: url.path)
      urls.formUnion(SkinLibrary.needs(record).urls)
    }
    return urls.sorted()
  }

  /// Blocks and entities a capture's pictures could not draw whole (drawn magenta or left out),
  /// and particles left out.
  public func unsupported(_ capture: Capture) -> [String] {
    (capture.snapshot?.unsupported ?? []).union(capture.particles?.unsupported ?? []).sorted()
  }

  /// Why the last picture of `capture` drew no particles though they were selected, when that
  /// is the assets' doing; nil otherwise.
  public func particleNote(_ capture: Capture) -> String? {
    capture.particles?.unsupported.first { $0.hasPrefix(BlockParticles.noDefinitions) }
  }

  // The capture's snapshot with its particles at `time` of `types`; the capture's own snapshot
  // when no particle is selected or none is alive.
  private func particleSnapshot(_ capture: Capture, time: Int64, types: Set<ParticleType>) throws
    -> MetalSnapshot
  {
    let base = capture.snapshot!
    guard !types.isEmpty else {
      capture.particles = nil
      timings.particleCount = 0
      return base
    }
    // Only firefly bushes depend on the time of day; the time is part of the key all the same.
    if let kept = capture.particles, kept.time == time, kept.types == types,
      kept.base === base
    {
      return kept.snapshot ?? base
    }
    let started = Date()
    defer { timings.particles += Date().timeIntervalSince(started) }
    let prepared = try VanillaAssets.installed(version: assetsVersion)
    let made = BlockParticles.generate(capture.record, time: time, types: types, assets: prepared)
    var snapshot: MetalSnapshot?
    var unsupported = made.unsupported
    if !made.instances.isEmpty {
      let effects = ParticleMesh.effects(made, record: capture.record, assets: assets)
      unsupported = effects.unsupported
      let entry = try MeshUpload(context: context, assets: assets).entry(
        effects, record: capture.record, key: nil)
      snapshot = try MetalSnapshot(
        record: capture.record, entries: base.entries + [entry], context: context,
        assets: assets, shared: base.shared)
    }
    timings.particleCount = made.instances.count
    capture.particles = Capture.Particles(
      time: time, types: types, base: base, snapshot: snapshot,
      unsupported: unsupported)
    return snapshot ?? base
  }
}
