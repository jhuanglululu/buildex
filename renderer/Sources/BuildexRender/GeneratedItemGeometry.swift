import CoreGraphics
import simd

enum GeneratedItemGeometry {
  private struct Edge: Hashable {
    var x: Int, y: Int, side: Int
  }

  static func quads(texture: String, layer: Int, images: [CGImage]) throws -> [BakedBlockQuad] {
    guard let first = images.first, first.width <= 1024, first.height <= 1024 else {
      throw ModelError.tooComplex
    }
    let width = first.width
    let height = first.height
    var edges = Set<Edge>()
    for image in images {
      guard image.width == width, image.height == height else {
        throw ModelError.invalidAsset(texture)
      }
      var pixels = [UInt8](repeating: 0, count: width * height * 4)
      let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard
          let context = CGContext(
            data: buffer.baseAddress, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
      }
      guard rendered else { throw ModelError.invalidAsset(texture) }
      func opaque(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height && pixels[(y * width + x) * 4 + 3] != 0
      }
      // ItemModelGenerator unions transitions across all sprite animation frames.
      for y in 0..<height {
        for x in 0..<width where opaque(x, y) {
          for (side, offset) in [(0, (0, -1)), (1, (0, 1)), (2, (-1, 0)), (3, (1, 0))] {
            if !opaque(x + offset.0, y + offset.1) { edges.insert(Edge(x: x, y: y, side: side)) }
          }
        }
      }
      guard edges.count <= 100_000 else { throw ModelError.tooComplex }
    }
    // Vanilla layers share z=7.5..8.5 model pixels; no artificial layer offsets.
    var result = [BlockFace.north, .south].map { face in
      BakedBlockQuad(
        vertices: face.corners([-0.5, -0.5, -0.03125], [0.5, 0.5, 0.03125]),
        uv: face == .north
          ? [[1, 0], [1, 1], [0, 1], [0, 0]] : [[0, 0], [0, 1], [1, 1], [1, 0]],
        texture: texture, cull: nil, shade: 1, tinted: false, translucent: false, tintIndex: layer)
    }
    for edge in edges.sorted(by: { ($0.y, $0.x, $0.side) < ($1.y, $1.x, $1.side) }) {
      let x = Float(edge.x)
      let y = Float(edge.y)
      let w = Float(width)
      let h = Float(height)
      let left = x / w - 0.5
      let right = (x + 1) / w - 0.5
      let top = 0.5 - y / h
      let bottom = 0.5 - (y + 1) / h
      let face: BlockFace
      let a: SIMD3<Float>
      let b: SIMD3<Float>
      switch edge.side {
      case 0:
        face = .up
        a = [left, top, -0.03125]
        b = [right, top, 0.03125]
      case 1:
        face = .down
        a = [left, bottom, -0.03125]
        b = [right, bottom, 0.03125]
      // Vanilla reverses Y bounds here, so EAST at the left edge faces outward.
      case 2:
        face = .east
        a = [left, top, -0.03125]
        b = [left, bottom, 0.03125]
      default:
        face = .west
        a = [right, top, -0.03125]
        b = [right, bottom, 0.03125]
      }
      let u0 = (x + 0.1) / w
      let u1 = (x + 0.9) / w
      let v0 = (y + (edge.side < 2 ? 0.1 : 0.9)) / h
      let v1 = (y + (edge.side < 2 ? 0.9 : 0.1)) / h
      result.append(
        BakedBlockQuad(
          vertices: face.corners(a, b),
          uv: [[u0, v0], [u0, v1], [u1, v1], [u1, v0]], texture: texture, cull: nil,
          shade: 1, tinted: false, translucent: false, tintIndex: layer))
    }
    return result
  }
}
