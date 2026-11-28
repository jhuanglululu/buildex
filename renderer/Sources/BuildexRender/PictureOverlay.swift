import CoreGraphics
import CoreText
import Foundation
import Metal
import simd

/// Marks drawn into a picture with the blocks. Lines
/// and box edges are thin six-sided tubes and labels are text facing the camera, in flat colour
/// and hidden by whatever is in front, as the old renderer drew them.
///
/// Labels are set in Helvetica, the face SceneKit's text was drawn in whatever font it was
/// given, at one block per em, with the baseline where SceneKit put it (one em above the
/// mark's place) or, for a box's label, centred over its place with the lowest ink on it. The
/// text is drawn from an image made with Core Text for each picture, so its curves are smooth
/// where SceneKit cut them into straight pieces.
struct PictureOverlay: Equatable {
  struct Line: Equatable {
    var from: SIMD3<Double>
    var to: SIMD3<Double>
    var radius: Double
    /// Encoded (sRGB) bytes.
    var color: SIMD3<UInt8>
    /// How much of a pixel it covers where it is drawn (255 all of it): the ground grid is
    /// faint.
    var alpha: UInt8 = 255
  }
  struct Label: Equatable {
    var text: String
    var anchor: SIMD3<Double>
    /// Blocks per em.
    var scale: Double
    /// Centred over the anchor with its lowest ink on it, or begun at the anchor with the
    /// baseline one em above it.
    var centered: Bool
    var color: SIMD3<UInt8>
    /// A plate drawn behind the text, in encoded bytes and coverage, as the game draws behind
    /// a name tag; nil for none. A label with a plate is centred over its anchor with the
    /// plate's lower edge on it.
    var plate: SIMD4<UInt8>? = nil
  }
  var lines: [Line] = []
  var labels: [Label] = []
  var isEmpty: Bool { lines.isEmpty && labels.isEmpty }

  init() {}

  /// A vertex as the overlay shader reads it: its position from the geometry's origin block,
  /// how far along the camera's right and up it is moved (a label's corner; zero on a line),
  /// where in the label image it is (u below 0 for none), its colour in encoded bytes and how
  /// much of a pixel it covers.
  struct Vertex {
    var x, y, z: Float
    var right, up: Float
    var u, v: Float
    var color: SIMD4<UInt8>
  }

  /// A label's text as coverage, one byte a texel, top row first.
  struct LabelImage {
    var width: Int
    var height: Int
    var coverage: [UInt8]
    var first: Int
    var count: Int
    var texelsPerEm: Double
  }

  /// How many texels per em a label's image has: twice the pixels per em the picture shows it
  /// at, at least 8 so a far label stays legible, and no more than the picture can show (twice
  /// its height per em, its ink at most twice the picture's longer side and 4,096 texels).
  static func texelsPerEm(
    pixelsPerEm: Double, ink: CGSize, pictureWidth: Int, pictureHeight: Int
  ) -> Double {
    let longest = Double(max(ink.width, ink.height)) + 0.5
    let side = min(4096, 2 * Double(max(pictureWidth, pictureHeight)))
    let cap = min(2 * Double(pictureHeight), side / longest)
    return max(1, min(cap, max(8, pixelsPerEm * 2)))
  }

  /// The texels per em each label is drawn with in a picture from `camera`.
  func texelsPerEm(camera: RenderCamera, pictureWidth: Int, pictureHeight: Int) -> [Double] {
    labels.filter { !$0.text.isEmpty }.compactMap { label in
      let ink = CTLineGetImageBounds(Self.line(label.text), nil)
      guard ink.width > 0, ink.height > 0, ink.width.isFinite, ink.height.isFinite else {
        return nil
      }
      return Self.texelsPerEm(
        pixelsPerEm: Self.pixelsPerBlock(label.anchor, camera: camera, height: pictureHeight)
          * label.scale, ink: ink.size, pictureWidth: pictureWidth, pictureHeight: pictureHeight)
    }
  }

  // The picture's pixels per block at `point`.
  private static func pixelsPerBlock(_ point: SIMD3<Double>, camera: RenderCamera, height: Int)
    -> Double
  {
    switch camera.projection {
    case .perspective(let fieldOfView, _, _):
      let distance = max(0.05, simd_length(point - camera.position))
      return Double(height) / (2 * distance * tan(Double(fieldOfView) * .pi / 360))
    case .orthographic(let scale, _, _):
      return Double(height) / (2 * Double(scale))
    }
  }

  /// The block the marks are placed from: the first mark's.
  var origin: SIMD3<Int32> {
    let first = lines.first?.from ?? labels.first?.anchor ?? .zero
    let cell = floor(first)
    guard cell.x.isFinite, cell.y.isFinite, cell.z.isFinite,
      abs(cell.x) < 1e8, abs(cell.y) < 1e8, abs(cell.z) < 1e8
    else { return .zero }
    return SIMD3(Int32(cell.x), Int32(cell.y), Int32(cell.z))
  }

  /// The triangles of the marks, from `origin`, with label images made for a picture from
  /// `camera` `pictureWidth` × `pictureHeight` pixels: the lines' first, then each label's two
  /// over its image. Labels face the camera in the shader, so the vertices hold for every
  /// camera; only the images' texels suit one picture size and distance.
  func triangles(camera: RenderCamera, pictureWidth: Int, pictureHeight: Int) -> (
    vertices: [Vertex], lineVertices: Int, labels: [LabelImage]
  ) {
    var vertices: [Vertex] = []
    let base = SIMD3<Double>(origin)
    func add(
      _ point: SIMD3<Double>, _ shift: SIMD2<Double>, _ uv: SIMD2<Float>, _ color: SIMD4<UInt8>
    ) {
      let p = SIMD3<Float>(point - base)
      vertices.append(
        Vertex(
          x: p.x, y: p.y, z: p.z, right: Float(shift.x), up: Float(shift.y), u: uv.x, v: uv.y,
          color: color))
    }
    let none = SIMD2<Float>(-1, -1)
    for line in lines {
      let delta = line.to - line.from
      let length = simd_length(delta)
      guard length > 0, length.isFinite else { continue }
      let color = SIMD4(line.color, line.alpha)
      let turn = simd_quatd(from: [0, 1, 0], to: delta / length)
      let ring = (0..<6).map { k -> SIMD3<Double> in
        let angle = Double(k) * .pi / 3
        return turn.act(SIMD3(cos(angle), 0, sin(angle)) * line.radius)
      }
      for k in 0..<6 {
        let a = ring[k]
        let b = ring[(k + 1) % 6]
        for corner in [
          line.from + a, line.to + a, line.to + b, line.from + a, line.to + b, line.from + b,
        ] {
          add(corner, .zero, none, color)
        }
      }
      for end in [line.from, line.to] {
        for k in 1..<5 {
          for corner in [end + ring[0], end + ring[k], end + ring[k + 1]] {
            add(corner, .zero, none, color)
          }
        }
      }
    }
    let lineVertices = vertices.count
    var images: [LabelImage] = []
    for label in labels where !label.text.isEmpty {
      let line = Self.line(label.text)
      let ink = CTLineGetImageBounds(line, nil)
      guard ink.width > 0, ink.height > 0, ink.width.isFinite, ink.height.isFinite else { continue }
      let perEm = Self.texelsPerEm(
        pixelsPerEm: Self.pixelsPerBlock(label.anchor, camera: camera, height: pictureHeight)
          * label.scale, ink: ink.size, pictureWidth: pictureWidth, pictureHeight: pictureHeight)
      let pad = 2 / perEm
      let box = CGRect(
        x: ink.minX - pad, y: ink.minY - pad, width: ink.width + 2 * pad,
        height: ink.height + 2 * pad)
      let imageWidth = max(1, Int((box.width * perEm).rounded(.up)))
      let imageHeight = max(1, Int((box.height * perEm).rounded(.up)))
      var coverage = [UInt8](repeating: 0, count: imageWidth * imageHeight)
      coverage.withUnsafeMutableBytes { bytes in
        guard
          let context = CGContext(
            data: bytes.baseAddress, width: imageWidth, height: imageHeight, bitsPerComponent: 8,
            bytesPerRow: imageWidth, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return }
        context.setShouldSmoothFonts(false)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setFillColor(gray: 1, alpha: 1)
        context.scaleBy(x: perEm, y: perEm)
        context.textPosition = CGPoint(x: -box.minX, y: -box.minY)
        CTLineDraw(line, context)
      }
      // The label's place in its own plane, in ems: SceneKit's text has its baseline one em up.
      let offset: SIMD2<Double> =
        label.plate != nil
        ? SIMD2(-Double(ink.midX), Self.plateBelow)
        : label.centered ? SIMD2(-Double(ink.midX), -Double(ink.minY)) : SIMD2(0, 1)
      let x0 = Double(box.minX)
      let x1 = x0 + Double(imageWidth) / perEm
      let y0 = Double(box.minY)
      let y1 = y0 + Double(imageHeight) / perEm
      let first = vertices.count
      if let plate = label.plate {
        // From the descender to above the capitals, and a little past the ink at the sides,
        // whatever the letters: plates of names stand level with each other.
        let px0 = Double(ink.minX) - 0.15
        let px1 = Double(ink.maxX) + 0.15
        let py0 = -Self.plateBelow
        let py1 = Self.plateAbove
        let corners: [(Double, Double)] = [
          (px0, py0), (px1, py0), (px1, py1), (px0, py0), (px1, py1), (px0, py1),
        ]
        for (x, y) in corners {
          add(label.anchor, (SIMD2(x, y) + offset) * label.scale, none, plate)
        }
      }
      let corners: [(Double, Double, SIMD2<Float>)] = [
        (x0, y0, [0, 1]), (x1, y0, [1, 1]), (x1, y1, [1, 0]),
        (x0, y0, [0, 1]), (x1, y1, [1, 0]), (x0, y1, [0, 0]),
      ]
      for (x, y, uv) in corners {
        add(label.anchor, (SIMD2(x, y) + offset) * label.scale, uv, SIMD4(label.color, 255))
      }
      images.append(
        LabelImage(
          width: imageWidth, height: imageHeight, coverage: coverage, first: first,
          count: vertices.count - first, texelsPerEm: perEm))
    }
    return (vertices, lineVertices, images)
  }

  /// How far a label's plate reaches below the baseline and above it, in ems.
  static let plateBelow = 0.3
  static let plateAbove = 0.95

  /// The text laid out in Helvetica at one unit per em.
  static func line(_ text: String) -> CTLine {
    let font = CTFontCreateWithName("Helvetica" as CFString, 1, nil)
    // Drawn in the context's fill colour: the image is coverage.
    let attributes: [NSAttributedString.Key: Any] = [
      kCTFontAttributeName as NSAttributedString.Key: font,
      kCTForegroundColorFromContextAttributeName as NSAttributedString.Key: true,
    ]
    return CTLineCreateWithAttributedString(
      NSAttributedString(string: text, attributes: attributes))
  }
}

/// Marks on the GPU, ready to draw from any camera: lines as tubes and labels as quads the
/// shader turns to face the camera, each over its coverage image. A view keeps one while its
/// marks stay the same and its labels' images suit what it shows (`suits`); a picture makes its
/// own.
final class OverlayGeometry: @unchecked Sendable {
  let marks: PictureOverlay
  let origin: SIMD3<Int32>
  let buffer: MTLBuffer?
  let lineVertices: Int
  let labels: [(texture: MTLTexture, first: Int, count: Int, texelsPerEm: Double)]

  /// The marks with label images for a picture from `camera`, `pictureWidth` ×
  /// `pictureHeight` pixels. Counted as one picture buffer.
  init(
    _ marks: PictureOverlay, context: RenderContext, camera: RenderCamera, pictureWidth: Int,
    pictureHeight: Int
  ) throws {
    self.marks = marks
    origin = marks.origin
    let made = marks.triangles(
      camera: camera, pictureWidth: pictureWidth, pictureHeight: pictureHeight)
    lineVertices = made.lineVertices
    let device = context.device
    if made.vertices.isEmpty {
      buffer = nil
    } else {
      guard
        let buffer = made.vertices.withUnsafeBytes({
          device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        })
      else { throw RenderError.allocation("the annotations") }
      RendererCounters.counted(.pictureBuffers)
      self.buffer = buffer
    }
    labels = try made.labels.map { label in
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .r8Unorm, width: label.width, height: label.height, mipmapped: false)
      descriptor.usage = .shaderRead
      descriptor.storageMode = .shared
      guard let texture = device.makeTexture(descriptor: descriptor) else {
        throw RenderError.allocation("an annotation label")
      }
      label.coverage.withUnsafeBytes {
        texture.replace(
          region: MTLRegionMake2D(0, 0, label.width, label.height), mipmapLevel: 0,
          withBytes: $0.baseAddress!, bytesPerRow: label.width)
      }
      return (texture, label.first, label.count, label.texelsPerEm)
    }
  }

  /// Whether the label images still suit a picture from `camera`: none needs more than half
  /// again or less than two thirds of the texels per em it has.
  func suits(camera: RenderCamera, pictureWidth: Int, pictureHeight: Int) -> Bool {
    guard !labels.isEmpty else { return true }
    let wanted = marks.texelsPerEm(
      camera: camera, pictureWidth: pictureWidth, pictureHeight: pictureHeight)
    guard wanted.count == labels.count else { return false }
    return zip(wanted, labels).allSatisfy { want, have in
      want <= have.texelsPerEm * 1.5 && want >= have.texelsPerEm / 1.5
    }
  }
}
