import CoreGraphics
import Foundation
import simd

struct BannerLayer {
  var pattern: String
  var color: String
}

struct BannerModel {
  static let dyes: [String: Int] = [
    "white": 16_383_998, "orange": 16_351_261, "magenta": 13_061_821, "light_blue": 3_847_130,
    "yellow": 16_701_501, "lime": 8_439_583, "pink": 15_961_002, "gray": 4_673_362,
    "light_gray": 10_329_495, "cyan": 1_481_884, "purple": 8_991_416, "blue": 3_949_738,
    "brown": 8_606_770, "green": 6_192_150, "red": 11_546_150, "black": 1_908_001,
  ]
  static func baseColor(_ block: Block) -> String? {
    let name = block.blockType.replacingOccurrences(of: "minecraft:", with: "")
    for suffix in ["_wall_banner", "_banner"] where name.hasSuffix(suffix) {
      let color = String(name.dropLast(suffix.count))
      if dyes[color] != nil { return color }
    }
    return nil
  }

  static func layers(_ snbt: String?) throws -> [BannerLayer] {
    guard let snbt else { return [] }
    let root = try SNBTValue.parse(snbt)
    guard let value = root["patterns"] else { return [] }
    guard let items = value.items else { throw ModelError.invalidAsset("banner patterns") }
    return try items.prefix(16).map { item in
      guard let pattern = item["pattern"]?.text, let color = item["color"]?.text, dyes[color] != nil
      else {
        throw ModelError.invalidAsset("banner pattern layer")
      }
      return BannerLayer(pattern: pattern, color: color)
    }
  }

  static func texture(base: String, layers: [BannerLayer], assets: VanillaAssets) throws -> String {
    // A banner of the same colour and layers is composed once per resolver.
    let name =
      "buildex:banner/" + base + "/"
      + layers.map { "\($0.pattern)=\($0.color)" }.joined(separator: "/")
    if assets.hasRegisteredTexture(name) { return name }
    try assets.budget?.make(name)
    var pixels = try sprite("minecraft:entity/banner/banner_base", assets: assets)
    var overlays = [("minecraft:entity/banner/base", base)]
    for layer in layers {
      overlays.append((try patternTexture(layer.pattern, assets: assets), layer.color))
    }
    for (texture, color) in overlays {
      let source = try sprite(texture, assets: assets)
      guard let dye = dyes[color] else { throw ModelError.invalidAsset("banner color") }
      let red = Float((dye >> 16) & 255) / 255
      let green = Float((dye >> 8) & 255) / 255
      let blue = Float(dye & 255) / 255
      // Plain scalars and pointers, so that thousands of banners compose quickly.
      source.withUnsafeBufferPointer { source in
        pixels.withUnsafeMutableBufferPointer { pixels in
          var i = 0
          while i < pixels.count {
            // A clear texel of the overlay (premultiplied, so its colour is 0 too) leaves the
            // pixel as it is.
            if source[i + 3] == 0 {
              i += 4
              continue
            }
            let alpha = Float(source[i + 3]) / 255
            let keep = 1 - alpha
            pixels[i] = UInt8(
              min(255, max(0, Float(source[i]) * red + Float(pixels[i]) * keep)).rounded())
            pixels[i + 1] = UInt8(
              min(255, max(0, Float(source[i + 1]) * green + Float(pixels[i + 1]) * keep))
                .rounded())
            pixels[i + 2] = UInt8(
              min(255, max(0, Float(source[i + 2]) * blue + Float(pixels[i + 2]) * keep))
                .rounded())
            pixels[i + 3] = UInt8(
              min(255, Float(source[i + 3]) + Float(pixels[i + 3]) * keep).rounded())
            i += 4
          }
        }
      }
    }
    let data = Data(pixels)
    guard let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(
        width: 64, height: 64, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 256,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw ModelError.invalidAsset("banner texture") }
    assets.registerTexture(name, image: image)
    return name
  }

  /// The sprite texture of a banner pattern, read from the pattern's data file once per
  /// resolver.
  private static func patternTexture(_ pattern: String, assets: VanillaAssets) throws -> String {
    if let found = assets.bannerPatterns[pattern] { return found }
    let resource = try BlockResource(pattern)
    let path = assets.root.appendingPathComponent(
      "data/\(resource.namespace)/banner_pattern/\(resource.path).json")
    struct Pattern: Decodable {
      var assetID: String
      enum CodingKeys: String, CodingKey { case assetID = "asset_id" }
    }
    let decoded = try JSONDecoder().decode(Pattern.self, from: Data(contentsOf: path))
    let sprite = try BlockResource(decoded.assetID)
    let texture = "\(sprite.namespace):entity/banner/\(sprite.path)"
    assets.bannerPatterns[pattern] = texture
    return texture
  }

  /// A banner sprite's pixels, read once per resolver.
  private static func sprite(_ texture: String, assets: VanillaAssets) throws -> [UInt8] {
    if let found = assets.bannerSprites[texture] { return found }
    let pixels = try rgba(assets.texture(texture).image)
    assets.bannerSprites[texture] = pixels
    return pixels
  }

  private static func rgba(_ image: CGImage) throws -> [UInt8] {
    guard image.width == 64, image.height == 64 else {
      throw ModelError.invalidAsset("banner texture size")
    }
    var bytes = [UInt8](repeating: 0, count: 64 * 64 * 4)
    try bytes.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: 64, height: 64, bitsPerComponent: 8,
          bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw ModelError.invalidAsset("banner texture") }
      context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    }
    return bytes
  }

  static func quads(block: Block, snbt: String?, tick: Int, assets: VanillaAssets) throws
    -> [BakedBlockQuad]
  {
    guard let color = baseColor(block) else { throw ModelError.invalidAsset("banner") }
    let texture = try texture(base: color, layers: layers(snbt), assets: assets)
    let wall = block.blockType.contains("_wall_banner")
    let degrees: Float =
      wall
      ? (["south": 0, "west": 90, "north": 180, "east": 270][block.blockState["facing"] ?? "north"]
        ?? 180)
      : Float(Int(block.blockState["rotation"] ?? "0") ?? 0) * 22.5
    let rotation = simd_quatf(angle: -degrees * .pi / 180, axis: [0, 1, 0])
    let phase = Float(((block.x * 7 + block.y * 9 + block.z * 13 + tick) % 100 + 100) % 100) / 100
    let clothRotation = simd_quatf(
      angle: (-0.0125 + 0.01 * cos(2 * .pi * phase)) * .pi, axis: [1, 0, 0])
    let pivot: SIMD3<Float> = wall ? [0, -20.5, 10.5] : [0, -44, 0]
    var quads = box(from: [-10, 0, -2], to: [10, 40, -1], uv: [0, 0], texture: texture)
    for i in quads.indices {
      quads[i].vertices = quads[i].vertices.map { clothRotation.act($0) + pivot }
      quads[i].motion = ModelMotion(
        pivot: rotation.act(pivot * SIMD3(1, -1, -1) / 24) + SIMD3(0.5, 0, 0.5),
        axis: rotation.act([1, 0, 0]), amplitude: 0.01 * .pi, period: 5, phase: 2 * .pi * phase)
    }
    if !wall {
      quads += box(
        from: [-1, -42, -1], to: [1, 0, 1], uv: [44, 0],
        texture: "minecraft:entity/banner/banner_base")
    }
    quads += box(
      from: wall ? [-10, -20.5, 9.5] : [-10, -44, -1],
      to: wall ? [10, -18.5, 11.5] : [10, -42, 1], uv: [0, 42],
      texture: "minecraft:entity/banner/banner_base")
    for i in quads.indices {
      quads[i].vertices = quads[i].vertices.map {
        rotation.act($0 * SIMD3(1, -1, -1) / 24) + SIMD3(0.5, 0, 0.5)
      }
    }
    return quads
  }

  // Vanilla entity-cube net, in model pixels (Y down), before the banner's 2/3 scale.
  static func box(
    from a: SIMD3<Float>, to b: SIMD3<Float>, uv: SIMD2<Float>, texture: String,
    textureSize: SIMD2<Float> = [64, 64]
  ) -> [BakedBlockQuad] {
    let t0: SIMD3<Float> = [a.x, a.y, a.z]
    let t1: SIMD3<Float> = [b.x, a.y, a.z]
    let t2: SIMD3<Float> = [b.x, b.y, a.z]
    let t3: SIMD3<Float> = [a.x, b.y, a.z]
    let l0: SIMD3<Float> = [a.x, a.y, b.z]
    let l1: SIMD3<Float> = [b.x, a.y, b.z]
    let l2: SIMD3<Float> = [b.x, b.y, b.z]
    let l3: SIMD3<Float> = [a.x, b.y, b.z]
    let size = b - a
    let u0 = uv.x
    let u1 = u0 + size.z
    let u2 = u1 + size.x
    let u22 = u2 + size.x
    let u3 = u2 + size.z
    let u4 = u3 + size.x
    let v0 = uv.y
    let v1 = v0 + size.z
    let v2 = v1 + size.y
    let faces: [([SIMD3<Float>], [Float])] = [
      ([l1, l0, t0, t1], [u1, v0, u2, v1]), ([t2, t3, l3, l2], [u2, v1, u22, v0]),
      ([t0, l0, l3, t3], [u0, v1, u1, v2]), ([t1, t0, t3, t2], [u1, v1, u2, v2]),
      ([l1, t1, t2, l2], [u2, v1, u3, v2]), ([l0, l1, l2, l3], [u3, v1, u4, v2]),
    ]
    return faces.map { vertices, r in
      BakedBlockQuad(
        vertices: vertices,
        uv: [[r[2], r[1]], [r[0], r[1]], [r[0], r[3]], [r[2], r[3]]].map { $0 / textureSize },
        texture: texture, cull: nil, shade: 1, tinted: false, translucent: false)
    }
  }
}
