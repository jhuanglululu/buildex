import CoreGraphics
import Foundation
import simd

enum SpecialItemGeometry {
  // Raw special-renderer coordinates, in blocks. The item graph applies its JSON
  // transformation before ItemTransform's centering and display transformation.
  static func quads(
    type: String, color: String? = nil, attachment: String? = nil,
    appearance: RenderEntity.ItemAppearance?, assets: VanillaAssets
  ) throws -> [BakedBlockQuad]? {
    switch type.replacingOccurrences(of: "minecraft:", with: "") {
    case "shield": return try shield(appearance: appearance, assets: assets)
    case "banner":
      return try banner(
        color: color ?? "white", wall: attachment == "wall", appearance: appearance,
        assets: assets)
    case "trident": return try trident(appearance: appearance, assets: assets)
    default: return nil
    }
  }

  /// TridentSpecialRenderer: the game's TRIDENT model layer with `entity/trident/trident`, its
  /// enchantment glint over the whole model.
  private static func trident(appearance: RenderEntity.ItemAppearance?, assets: VanillaAssets)
    throws -> [BakedBlockQuad]
  {
    let texture = "minecraft:entity/trident/trident"
    _ = try assets.texture(texture)
    var result = MobLayers.trident.quads(texture: texture)
    for i in result.indices { result[i].glint = appearance?.glint == true }
    return result.transformed { $0 / 16 }
  }

  private static func shield(
    appearance: RenderEntity.ItemAppearance?, assets: VanillaAssets
  ) throws -> [BakedBlockQuad] {
    let patterns = appearance?.bannerPatterns ?? []
    let decorated = !patterns.isEmpty || appearance?.baseColor != nil
    let texture =
      try decorated
      ? shieldTexture(
        base: appearance?.baseColor ?? "white", patterns: patterns, assets: assets)
      : "minecraft:entity/shield/shield_base_nopattern"
    _ = try assets.texture(texture)
    // 26.2 ShieldModel.createLayer: plate and handle share the 64 × 64 cube net.
    var result = BannerModel.box(
      from: [-6, -11, -2], to: [6, 11, -1], uv: [0, 0], texture: texture)
    result += BannerModel.box(
      from: [-1, -3, -1], to: [1, 3, 5], uv: [26, 0], texture: texture)
    // ShieldSpecialRenderer draws glint over both model parts after the patterns.
    for i in result.indices { result[i].glint = appearance?.glint == true }
    return result.transformed { $0 / 16 }
  }

  private static func banner(
    color: String, wall: Bool, appearance: RenderEntity.ItemAppearance?, assets: VanillaAssets
  ) throws -> [BakedBlockQuad] {
    guard BannerModel.dyes[color] != nil else { throw ModelError.invalidAsset("banner color") }
    let layers = (appearance?.bannerPatterns ?? []).prefix(16).map {
      BannerLayer(pattern: $0.pattern, color: $0.color)
    }
    guard layers.allSatisfy({ BannerModel.dyes[$0.color] != nil }) else {
      throw ModelError.invalidAsset("banner pattern color")
    }
    let texture = try BannerModel.texture(base: color, layers: layers, assets: assets)
    // BannerRenderer.submitSpecial fixes the animation phase at zero. Its raw
    // BannerFlagModel still pitches the cloth by (-0.0125 + 0.01)π at that phase.
    let turn = simd_quatf(angle: -0.0025 * .pi, axis: [1, 0, 0])
    let pivot: SIMD3<Float> = wall ? [0, -20.5, 10.5] : [0, -44, 0]
    var result = BannerModel.box(
      from: [-10, 0, -2], to: [10, 40, -1], uv: [0, 0], texture: texture
    ).transformed { turn.act($0) + pivot }
    let base = "minecraft:entity/banner/banner_base"
    _ = try assets.texture(base)
    if !wall {
      result += BannerModel.box(
        from: [-1, -42, -1], to: [1, 0, 1], uv: [44, 0], texture: base)
    }
    result += BannerModel.box(
      from: wall ? [-10, -20.5, 9.5] : [-10, -44, -1],
      to: wall ? [10, -18.5, 11.5] : [10, -42, 1], uv: [0, 42], texture: base)
    return result.transformed { $0 / 16 }
  }

  private static func shieldTexture(
    base: String, patterns: [RenderEntity.BannerPattern], assets: VanillaAssets
  ) throws -> String {
    var pixels = try rgba(assets.texture("minecraft:entity/shield/shield_base").image)
    var overlays = [("minecraft:entity/shield/base", base)]
    for layer in patterns.prefix(16) {
      let id = try BlockResource(layer.pattern)
      let file = assets.root.appendingPathComponent(
        "data/\(id.namespace)/banner_pattern/\(id.path).json")
      struct Pattern: Decodable {
        var assetID: String
        enum CodingKeys: String, CodingKey { case assetID = "asset_id" }
      }
      let pattern = try JSONDecoder().decode(Pattern.self, from: Data(contentsOf: file))
      let sprite = try BlockResource(pattern.assetID)
      overlays.append(("\(sprite.namespace):entity/shield/\(sprite.path)", layer.color))
    }
    for (texture, color) in overlays {
      guard let dye = BannerModel.dyes[color] else {
        throw ModelError.invalidAsset("shield pattern color")
      }
      let source = try rgba(assets.texture(texture).image)
      let channels = [
        Float((dye >> 16) & 255) / 255, Float((dye >> 8) & 255) / 255,
        Float(dye & 255) / 255,
      ]
      for i in stride(from: 0, to: pixels.count, by: 4) {
        let alpha = Float(source[i + 3]) / 255
        // CGContext gives premultiplied source pixels; apply the dye once, then
        // source-over blend in the same order as BannerRenderer.submitPatterns.
        for c in 0..<3 {
          pixels[i + c] = UInt8(
            min(255, Float(source[i + c]) * channels[c] + Float(pixels[i + c]) * (1 - alpha))
              .rounded())
        }
        pixels[i + 3] = UInt8(
          min(255, Float(source[i + 3]) + Float(pixels[i + 3]) * (1 - alpha)).rounded())
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
      let image = CGImage(
        width: 64, height: 64, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 256,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw ModelError.invalidAsset("shield texture") }
    let name = "buildex:shield/" + UUID().uuidString.lowercased()
    assets.registerTexture(name, image: image)
    return name
  }

  private static func rgba(_ image: CGImage) throws -> [UInt8] {
    guard image.width == 64, image.height == 64 else {
      throw ModelError.invalidAsset("shield texture size")
    }
    var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
    try pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw ModelError.invalidAsset("shield texture") }
      context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    }
    return pixels
  }
}
