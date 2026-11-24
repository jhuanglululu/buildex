import CoreGraphics
import Foundation
import ImageIO

/// Trim textures are palette swaps of a grey base texture, rather than individual PNG assets.
/// 26.3 keeps palettes under `textures/palettes/`: item trims are `items` atlas permutations,
/// and armor trims name their base palette in the base texture's `.png.mcmeta`.
enum TrimTexture {
  private struct Atlas: Decodable {
    var sources: [Source]
  }

  private struct Source: Decodable {
    var type: String
    var textures: [String]?
    var paletteKey: String?
    var permutations: [String: String]?
    var separator: String?

    enum CodingKeys: String, CodingKey {
      case type, textures, permutations, separator
      case paletteKey = "palette_key"
    }
  }

  private struct Raster {
    var width: Int
    var height: Int
    var rgba: [UInt8]
  }

  static func generate(_ name: String, assets: VanillaAssets) -> CGImage? {
    let name = name.contains(":") ? name : "minecraft:" + name
    if name.hasPrefix("minecraft:trims/items/") {
      return item(name, assets: assets)
    } else if name.hasPrefix("minecraft:trims/entity/") {
      return armor(name, assets: assets)
    }
    return nil
  }

  private static func item(_ name: String, assets: VanillaAssets) -> CGImage? {
    guard let url = try? assets.url("minecraft:items", category: "atlases", suffix: "json"),
      let data = try? Data(contentsOf: url),
      let atlas = try? JSONDecoder().decode(Atlas.self, from: data)
    else { return nil }
    for source in atlas.sources where source.type == "minecraft:paletted_permutations" {
      guard let textures = source.textures, let palette = source.paletteKey,
        let permutations = source.permutations
      else { continue }
      for texture in textures {
        guard
          let permutation = permutations.first(where: {
            texture + (source.separator ?? "_") + $0.key == name
          }),
          let base = read(texture, assets: assets)
        else { continue }
        return image(base, palette: palette, target: permutation.value, assets: assets)
      }
    }
    return nil
  }

  /// EquipmentLayerRenderer.TrimTextureKey: `trims/entity/<layer>/<pattern>_<palette>` is the
  /// base texture recoloured from its metadata's base palette to the `trim/<palette>` palette.
  private static func armor(_ name: String, assets: VanillaAssets) -> CGImage? {
    guard let slash = name.lastIndex(of: "/") else { return nil }
    let leaf = name[name.index(after: slash)...]
    var split = leaf.endIndex
    while let underscore = leaf[..<split].lastIndex(of: "_") {
      split = underscore
      let base = String(name[..<underscore])
      let target = "minecraft:trim/" + leaf[leaf.index(after: underscore)...]
      guard let url = try? assets.url(base, category: "textures", suffix: "png"),
        FileManager.default.fileExists(atPath: url.path),
        let paletteURL = try? assets.url(target, category: "textures/palettes", suffix: "png"),
        FileManager.default.fileExists(atPath: paletteURL.path),
        let raster = read(base, assets: assets)
      else { continue }
      // PalettedTextureManager.prepareSlot: no palette metadata leaves the base unchanged.
      guard let metadata = try? Data(contentsOf: url.appendingPathExtension("mcmeta")),
        let json = try? JSONSerialization.jsonObject(with: metadata) as? [String: Any],
        let key = (json["palette"] as? [String: Any])?["base_palette"] as? String
      else { return cgImage(raster) }
      return image(raster, palette: key, target: target, assets: assets)
    }
    return nil
  }

  private static func image(
    _ base: Raster, palette: String, target: String, assets: VanillaAssets
  ) -> CGImage? {
    var base = base
    guard let keys = read(palette, category: "textures/palettes", assets: assets),
      let values = read(target, category: "textures/palettes", assets: assets),
      keys.rgba.count == values.rgba.count
    else { return nil }
    var mapping: [UInt32: [UInt8]] = [:]
    for offset in stride(from: 0, to: keys.rgba.count, by: 4)
    where keys.rgba[offset + 3] != 0 {
      mapping[rgb(keys.rgba, offset)] = Array(values.rgba[offset..<offset + 4])
    }
    // PaletteMapping.apply: RGB lookup, multiplied alpha, and unchanged pixels when the key
    // is absent or the source is transparent.
    for offset in stride(from: 0, to: base.rgba.count, by: 4) {
      guard base.rgba[offset + 3] != 0,
        let replacement = mapping[rgb(base.rgba, offset)]
      else { continue }
      base.rgba[offset] = replacement[0]
      base.rgba[offset + 1] = replacement[1]
      base.rgba[offset + 2] = replacement[2]
      base.rgba[offset + 3] = UInt8(
        Int(base.rgba[offset + 3]) * Int(replacement[3]) / 255)
    }
    return cgImage(base)
  }

  private static func cgImage(_ raster: Raster) -> CGImage? {
    guard let provider = CGDataProvider(data: Data(raster.rgba) as CFData) else { return nil }
    return CGImage(
      width: raster.width, height: raster.height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: raster.width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  private static func rgb(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) << 16 | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2])
  }

  private static func read(
    _ name: String, category: String = "textures", assets: VanillaAssets
  ) -> Raster? {
    guard let url = try? assets.url(name, category: category, suffix: "png"),
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      image.width > 0, image.height > 0, image.width <= 4096, image.height <= 4096
    else { return nil }
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    // ImageIO exposes vanilla's RGB/RGBA PNG samples without premultiplication.
    // Reading these directly keeps palette keys exact, including partial alpha.
    if image.bitsPerComponent == 8,
      [CGImageAlphaInfo.none, .last].contains(image.alphaInfo),
      image.colorSpace?.model == .rgb,
      image.bitmapInfo.intersection(.byteOrderMask).rawValue == 0,
      let data = image.dataProvider?.data,
      let input = CFDataGetBytePtr(data)
    {
      let channels = image.bitsPerPixel / 8
      if channels == 3 || channels == 4,
        CFDataGetLength(data) >= image.bytesPerRow * height
      {
        for y in 0..<height {
          for x in 0..<width {
            let src = y * image.bytesPerRow + x * channels
            let dst = (y * width + x) * 4
            bytes[dst] = input[src]
            bytes[dst + 1] = input[src + 1]
            bytes[dst + 2] = input[src + 2]
            bytes[dst + 3] = channels == 4 ? input[src + 3] : 255
          }
        }
        return Raster(width: width, height: height, rgba: bytes)
      }
    }
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.setBlendMode(.copy)
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    for offset in stride(from: 0, to: bytes.count, by: 4) {
      let alpha = Int(bytes[offset + 3])
      if alpha > 0, alpha < 255 {
        for channel in 0..<3 {
          bytes[offset + channel] = UInt8(
            min(255, (Int(bytes[offset + channel]) * 255 + alpha / 2) / alpha))
        }
      }
    }
    return Raster(width: width, height: height, rgba: bytes)
  }
}
