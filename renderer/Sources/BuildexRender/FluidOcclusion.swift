import simd

// Boundary rectangles from opaque model faces. Partial faces are combined before deciding
// whether they completely cover a fluid face; alpha-cutout leaves and glass stay open.
struct FluidOcclusion {
  struct Rectangle {
    var minU: Float, minV: Float, maxU: Float, maxV: Float
  }
  var faces: [BlockFace: [Rectangle]] = [:]

  init(quads: [BakedBlockQuad], assets: VanillaAssets) {
    self.init(quads: quads) { (try? assets.texture($0).opaque) == true }
  }

  // `opaque` says whether a texture is opaque, false when it cannot be read.
  init(quads: [BakedBlockQuad], opaque: (String) -> Bool) {
    for quad in quads {
      guard !quad.translucent, opaque(quad.texture) else { continue }
      let cross = simd_cross(
        quad.vertices[1] - quad.vertices[0], quad.vertices[2] - quad.vertices[0])
      guard simd_length_squared(cross) > 0.000001 else { continue }
      let normal = simd_normalize(cross)
      let face = BlockFace.nearest(normal)
      guard simd_dot(normal, face.normal) > 0.9999 else { continue }
      let boundary: Float = [BlockFace.up, .south, .east].contains(face) ? 1 : 0
      guard quad.vertices.allSatisfy({ abs(simd_dot($0, face.normal) - boundary) < 0.0001 }) else {
        continue
      }
      let uv = quad.vertices.map { face.uv($0) }
      let rectangle = Rectangle(
        minU: max(0, uv.map(\.x).min()!), minV: max(0, uv.map(\.y).min()!),
        maxU: min(1, uv.map(\.x).max()!), maxV: min(1, uv.map(\.y).max()!))
      // Skip slanted/nonrectangular faces even when they happen to lie on the boundary.
      guard
        uv.allSatisfy({ p in
          (abs(p.x - rectangle.minU) < 0.0001 || abs(p.x - rectangle.maxU) < 0.0001)
            && (abs(p.y - rectangle.minV) < 0.0001 || abs(p.y - rectangle.maxV) < 0.0001)
        })
      else { continue }
      faces[face, default: []].append(rectangle)
    }
  }

  func covers(_ face: BlockFace, height: Float = 1) -> Bool {
    guard let rectangles = faces[face], !rectangles.isEmpty else { return false }
    let minV: Float = face == .up || face == .down ? 0 : 1 - min(1, max(0, height))
    let us = ([Float(0), 1] + rectangles.flatMap { [$0.minU, $0.maxU] }).sorted()
    let vs = ([minV, 1] + rectangles.flatMap { [max(minV, $0.minV), max(minV, $0.maxV)] }).sorted()
    for u in 1..<us.count where us[u] - us[u - 1] > 0.0001 {
      for v in 1..<vs.count where vs[v] - vs[v - 1] > 0.0001 {
        let x = (us[u] + us[u - 1]) / 2
        let y = (vs[v] + vs[v - 1]) / 2
        if !rectangles.contains(where: {
          x >= $0.minU - 0.0001 && x <= $0.maxU + 0.0001 && y >= $0.minV - 0.0001
            && y <= $0.maxV + 0.0001
        }) {
          return false
        }
      }
    }
    return true
  }
}

extension BlockFace {
  var opposite: BlockFace {
    switch self {
    case .up: return .down
    case .down: return .up
    case .north: return .south
    case .south: return .north
    case .east: return .west
    case .west: return .east
    }
  }
}
