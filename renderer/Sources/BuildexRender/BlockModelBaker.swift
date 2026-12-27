import CoreGraphics
import Foundation
import simd

enum BlockFace: String, CaseIterable {
  case down, up, north, south, west, east
  var normal: SIMD3<Float> {
    switch self {
    case .down: return [0, -1, 0]
    case .up: return [0, 1, 0]
    case .north: return [0, 0, -1]
    case .south: return [0, 0, 1]
    case .west: return [-1, 0, 0]
    case .east: return [1, 0, 0]
    }
  }
  func corners(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> [SIMD3<Float>] {
    switch self {
    case .down: return [[a.x, a.y, b.z], [a.x, a.y, a.z], [b.x, a.y, a.z], [b.x, a.y, b.z]]
    case .up: return [[a.x, b.y, a.z], [a.x, b.y, b.z], [b.x, b.y, b.z], [b.x, b.y, a.z]]
    case .north: return [[b.x, b.y, a.z], [b.x, a.y, a.z], [a.x, a.y, a.z], [a.x, b.y, a.z]]
    case .south: return [[a.x, b.y, b.z], [a.x, a.y, b.z], [b.x, a.y, b.z], [b.x, b.y, b.z]]
    case .west: return [[a.x, b.y, a.z], [a.x, a.y, a.z], [a.x, a.y, b.z], [a.x, b.y, b.z]]
    case .east: return [[b.x, b.y, b.z], [b.x, a.y, b.z], [b.x, a.y, a.z], [b.x, b.y, a.z]]
    }
  }
  func uv(_ p: SIMD3<Float>) -> SIMD2<Float> {
    switch self {
    case .down: return [p.x, 1 - p.z]
    case .up: return [p.x, p.z]
    case .north: return [1 - p.x, 1 - p.y]
    case .south: return [p.x, 1 - p.y]
    case .west: return [p.z, 1 - p.y]
    case .east: return [1 - p.z, 1 - p.y]
    }
  }
  static func nearest(_ n: SIMD3<Float>) -> BlockFace {
    allCases.max { simd_dot($0.normal, n) < simd_dot($1.normal, n) }!
  }
}

struct BakedBlockQuad {
  var vertices: [SIMD3<Float>]
  var uv: [SIMD2<Float>]
  var texture: String
  var cull: BlockFace?
  var shade: Float
  var tinted: Bool
  var translucent: Bool
  var color: SIMD3<Float>? = nil
  var doubleSided = false
  var tintIndex: Int? = nil
  var ambientOcclusion = false
  var emissive = false
  var motion: ModelMotion? = nil
  var opacity: Float = 1
  var uvScroll: SIMD2<Float>? = nil
  var glint = false
  var glintScale: Float = 8
  var renderingOrder = 0
  var portalLayers: Int? = nil
}

final class BlockModelBaker {
  let assets: VanillaAssets
  private var cache: [BlockVariant: [BakedBlockQuad]] = [:]
  // Whether textures are read for their facts only, keeping no pixels: the asset cache's
  // baker. The same textures give the same quads either way.
  private let factsOnly: Bool
  init(assets: VanillaAssets, factsOnly: Bool = false) {
    self.assets = assets
    self.factsOnly = factsOnly
  }

  func bake(_ variant: BlockVariant) throws -> [BakedBlockQuad] {
    if let cached = cache[variant] { return cached }
    let model = try assets.model(variant.model)
    // Quadrant.fromXYZAngles: around x first, then y, then z.
    let rotation =
      simd_quatf(angle: -Float(variant.z ?? 0) * .pi / 180, axis: [0, 0, 1])
      * simd_quatf(angle: -Float(variant.y ?? 0) * .pi / 180, axis: [0, 1, 0])
      * simd_quatf(angle: -Float(variant.x ?? 0) * .pi / 180, axis: [1, 0, 0])
    var result: [BakedBlockQuad] = []
    for element in model.elements {
      guard element.from.count == 3, element.to.count == 3 else {
        throw ModelError.invalidAsset(variant.model)
      }
      let a = SIMD3<Float>(element.from[0], element.from[1], element.from[2]) / 16
      let b = SIMD3<Float>(element.to[0], element.to[1], element.to[2]) / 16
      for direction in BlockFace.allCases {
        guard let face = element.faces[direction.rawValue] else { continue }
        let corners = direction.corners(a, b)
        var uv = corners.map { direction.uv($0) }
        if let explicit = face.uv {
          guard explicit.count == 4 else { throw ModelError.invalidAsset(variant.model) }
          uv = [
            [explicit[0], explicit[1]], [explicit[0], explicit[3]],
            [explicit[2], explicit[3]], [explicit[2], explicit[1]],
          ].map { $0 / 16 }
        }
        let turn = ((face.rotation ?? 0) / 90 % 4 + 4) % 4
        uv = (0..<4).map { uv[($0 + turn) % 4] }
        let finalFace = BlockFace.nearest(rotation.act(direction.normal))
        if variant.uvlock == true {
          let canonical = direction.corners(.zero, SIMD3(repeating: 1))
          let origin = finalFace.uv(rotation.act(canonical[0] - 0.5) + 0.5)
          let u = finalFace.uv(rotation.act(canonical[3] - 0.5) + 0.5) - origin
          let v = finalFace.uv(rotation.act(canonical[1] - 0.5) + 0.5) - origin
          uv = uv.map { origin + u * $0.x + v * $0.y }
        }
        let vertices = try corners.map { corner -> SIMD3<Float> in
          var p = corner
          if let r = element.rotation {
            guard r.origin.count == 3, ["x", "y", "z"].contains(r.axis) else {
              throw ModelError.invalidAsset(variant.model)
            }
            let axis: SIMD3<Float> =
              r.axis == "x" ? [1, 0, 0] : r.axis == "y" ? [0, 1, 0] : [0, 0, 1]
            let origin = SIMD3<Float>(r.origin[0], r.origin[1], r.origin[2]) / 16
            let angle = r.angle * .pi / 180
            p = simd_quatf(angle: angle, axis: axis).act(p - origin)
            if r.rescale == true { p *= axis + (SIMD3(repeating: 1) - axis) / cos(angle) }
            p += origin
          }
          return rotation.act(p - 0.5) + 0.5
        }
        // BlockModelLighter.getDirectionalBrightness: the override replaces the rotated face.
        let shadeFace =
          try element.shadeDirectionOverride.map { name in
            guard let face = BlockFace(rawValue: name) else {
              throw ModelError.invalidAsset(variant.model)
            }
            return face
          } ?? finalFace
        let shade: Float =
          shadeFace == .up
          ? 1 : shadeFace == .down ? 0.5 : shadeFace == .east || shadeFace == .west ? 0.6 : 0.8
        let texture = try model.texture(face.texture)
        let translucent =
          try
          (factsOnly
          ? assets.textureInfo(texture).translucent : assets.texture(texture).translucent)
          || model.isTranslucent(face.texture)
        result.append(
          BakedBlockQuad(
            vertices: vertices, uv: uv, texture: texture,
            cull: face.cullface.flatMap(BlockFace.init).map {
              BlockFace.nearest(rotation.act($0.normal))
            },
            shade: shade, tinted: (face.tintindex ?? -1) >= 0,
            translucent: translucent, tintIndex: face.tintindex,
            ambientOcclusion: model.ambientOcclusion))
      }
    }
    cache[variant] = result
    return result
  }
}
