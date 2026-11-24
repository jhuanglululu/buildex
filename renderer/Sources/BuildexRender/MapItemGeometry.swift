import CoreGraphics
import CryptoKit
import Foundation
import simd

enum MapItemGeometry {
  struct Contents: Codable {
    var colors: String
    var decorations: [Decoration]
    var mapId: Int? = nil
  }
  struct Decoration: Codable {
    var type: String
    var x: Int
    var y: Int
    var rotation: Int
    var name: String? = nil
    var renderOnFrame: Bool
  }

  /// MapRenderer coordinates before the frame/held-map transform: 128 pixels square, Y down.
  static func quads(_ contents: Contents, assets: VanillaAssets, frameOnly: Bool = true) throws
    -> [BakedBlockQuad]
  {
    guard contents.colors.utf8.count <= 21848,
      let data = Data(base64Encoded: contents.colors), data.count == 128 * 128,
      contents.decorations.count <= 256
    else { throw ModelError.invalidAsset("map contents") }
    let texture =
      "buildex:map/" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    if (try? assets.texture(texture)) == nil {
      guard let image = image(data) else { throw ModelError.invalidAsset("map pixels") }
      assets.registerTexture(texture, image: image)
    }
    var result = [
      BakedBlockQuad(
        vertices: [[0, 128, -0.01], [128, 128, -0.01], [128, 0, -0.01], [0, 0, -0.01]],
        uv: [[0, 1], [1, 1], [1, 0], [0, 0]], texture: texture, cull: nil,
        shade: 1, tinted: false, translucent: true)
    ]
    let font = SignTextModel(assets: assets)
    for (index, decoration) in contents.decorations.filter({ !frameOnly || $0.renderOnFrame })
      .enumerated()
    {
      guard (-128...127).contains(decoration.x), (-128...127).contains(decoration.y),
        (0...15).contains(decoration.rotation), decoration.type.utf8.count <= 1024
      else { throw ModelError.invalidAsset("map decoration") }
      let id = try BlockResource(decoration.type)
      let sprite = "\(id.namespace):map/decorations/\(id.path)"
      let center = SIMD3(Float(decoration.x) / 2 + 64, Float(decoration.y) / 2 + 64, -0.02)
      if (try? assets.texture(sprite)) != nil {
        let rotation = simd_quatf(angle: Float(decoration.rotation) * .pi / 8, axis: [0, 0, 1])
        let z = Float(index) * -0.001
        let vertices: [SIMD3<Float>] = [[-1, 1, z], [1, 1, z], [1, -1, z], [-1, -1, z]]
        result.append(
          BakedBlockQuad(
            vertices: vertices.map {
              rotation.act(($0 + SIMD3(-0.125, 0.125, 0)) * SIMD3(4, 4, 3)) + center
            },
            uv: [[0, 0], [1, 0], [1, 1], [0, 1]], texture: sprite, cull: nil,
            shade: 1, tinted: false, translucent: true))
      }
      if let name = decoration.name, name.utf8.count <= 16384 {
        let layout = try font.text(.scalar(name), maxLines: 1, limit: 256)
        let scale = layout.width > 0 ? min(25 / layout.width, 2.0 / 3) : 2.0 / 3
        let origin = SIMD3(center.x - layout.width * scale / 2, center.y + 4, -0.125)
        var background = BakedBlockQuad(
          vertices: [
            [-1, -1, -0.01], [-1, 9, -0.01],
            [layout.width + 1, 9, -0.01], [layout.width + 1, -1, -0.01],
          ],
          uv: [[0, 0], [0, 1], [1, 1], [1, 0]], texture: solidTexture(assets), cull: nil,
          shade: 1, tinted: false, translucent: true, color: .zero)
        background.opacity = 128.0 / 255
        result += ([background] + layout.quads).transformed {
          $0 * SIMD3(scale, scale, -1) + origin
        }
      }
    }
    return result
  }

  static func image(_ packed: Data) -> CGImage? {
    guard packed.count == 128 * 128 else { return nil }
    var rgba = [UInt8]()
    rgba.reserveCapacity(packed.count * 4)
    for index in packed {
      let value = color(index)
      rgba += [
        UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255),
        UInt8(value >> 24),
      ]
    }
    guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
    return CGImage(
      width: 128, height: 128, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
      decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  /// MapColor.getColorFromPackedId: upper six bits select material, lower two brightness.
  static func color(_ packed: UInt8) -> UInt32 {
    let index = Int(packed) >> 2
    guard index > 0, index < palette.count else { return 0 }
    let rgb = palette[index]
    let shade = [180, 220, 255, 135][Int(packed) & 3]
    let red = ((rgb >> 16) & 255) * shade / 255
    let green = ((rgb >> 8) & 255) * shade / 255
    let blue = (rgb & 255) * shade / 255
    return 0xFF00_0000 | UInt32(red << 16 | green << 8 | blue)
  }

  private static func solidTexture(_ assets: VanillaAssets) -> String {
    let name = "buildex:map-label-background"
    if (try? assets.texture(name)) == nil {
      let provider = CGDataProvider(data: Data([255, 255, 255, 255]) as CFData)!
      let image = CGImage(
        width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
        decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
      assets.registerTexture(name, image: image)
    }
    return name
  }

  // Vanilla 26.2 MapColor material IDs 0...61. Unassigned 62/63 remain transparent.
  private static let palette = [
    0, 8_368_696, 16_247_203, 13_092_807, 16_711_680, 10_526_975, 10_987_431, 31744,
    16_777_215, 10_791_096, 9_923_917, 7_368_816, 4_210_943, 9_402_184, 16_776_437, 14_188_339,
    11_685_080, 6_724_056, 15_066_419, 8_375_321, 15_892_389, 5_000_268, 10_066_329, 5_013_401,
    8_339_378, 3_361_970, 6_704_179, 6_717_235, 10_040_115, 1_644_825, 16_445_005, 6_085_589,
    4_882_687, 55610, 8_476_209, 7_340_544, 13_742_497, 10_441_252, 9_787_244, 7_367_818,
    12_223_780, 6_780_213, 10_505_550, 3_746_083, 8_874_850, 5_725_276, 8_014_168, 4_996_700,
    4_993_571, 5_001_770, 9_321_518, 2_430_480, 12_398_641, 9_715_553, 6_035_741, 1_474_182,
    3_837_580, 5_647_422, 1_356_933, 6_579_300, 14_200_723, 8_365_974,
  ]
}
