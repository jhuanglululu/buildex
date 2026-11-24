import CoreGraphics
import Foundation
import simd

/// What the sky of a snapshot is drawn from at a time and weather: the colours at the top and
/// the horizon, the sun's direction, daylight, rain, the dimension and the moon's phase. The
/// cube faces below and the sky shader both draw from it.
struct SkyParameters {
  var top: SIMD3<Float>
  var horizon: SIMD3<Float>
  var sunDirection: SIMD3<Float>
  var daylight: Float
  var rain: Float
  var nether: Bool
  var end: Bool
  var moonPhase: String

  init(record: SnapshotRecord, conditions: SnapshotEnvironment.Conditions, root: URL) {
    self.init(
      record: record, conditions: conditions, skyColor: Self.skyColor(record: record, root: root))
  }

  /// The sky colour of the biome at the middle of the capture's floor, read from the assets.
  static func skyColor(record: SnapshotRecord, root: URL) -> SIMD3<Float> {
    let core = record.coreBounds
    let center = (x: core.minX + core.width / 2, y: core.minY, z: core.minZ + core.depth / 2)
    let biome =
      record.capturedBounds.contains(x: center.x, y: center.y, z: center.z)
      ? record.domain.biome(record.biome(center.x, center.y, center.z)) : "minecraft:plains"
    if let resource = try? BlockResource(biome),
      let data = try? Data(
        contentsOf: root.appendingPathComponent(
          "data/\(resource.namespace)/worldgen/biome/\(resource.path).json")),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let attributes = json["attributes"] as? [String: Any],
      let color = BiomeColors.rgb(attributes["minecraft:visual/sky_color"] as? String)
    {
      return color
    }
    return BiomeColors.rgb(0x78a7ff)
  }

  init(
    record: SnapshotRecord, conditions: SnapshotEnvironment.Conditions, skyColor: SIMD3<Float>
  ) {
    let world = record.world
    let dimension = world.key
    nether = world.environment.map { $0 == "NETHER" } ?? dimension.contains("nether")
    end = world.environment.map { $0 == "THE_END" } ?? dimension.contains("the_end")
    let time = Float((conditions.timeOfDay % 24000 + 24000) % 24000)
    let angle = time / 24000 * 2 * .pi
    sunDirection = SIMD3<Float>(cos(angle), sin(angle), 0)
    daylight = min(1, max(0, (sin(angle) + 0.2) / 0.4))
    rain = conditions.thundering ? 0.8 : conditions.storm ? 0.55 : 0
    top =
      (skyColor * daylight + SIMD3<Float>(0.015, 0.02, 0.045) * (1 - daylight)) * (1 - rain)
      + SIMD3<Float>(repeating: 0.23) * rain
    horizon =
      (SIMD3<Float>(0.73, 0.83, 1) * daylight + SIMD3<Float>(0.025, 0.035, 0.07) * (1 - daylight))
      * (1 - rain)
      + SIMD3<Float>(repeating: 0.3) * rain
    let phases = [
      "full_moon", "waning_gibbous", "third_quarter", "waning_crescent",
      "new_moon", "waxing_crescent", "first_quarter", "waxing_gibbous",
    ]
    let day = (conditions.fullTime ?? conditions.timeOfDay) / 24000
    moonPhase = phases[Int((day % 8 + 8) % 8)]
  }

  static let sunTexture = "minecraft:environment/celestial/sun"
  static func moonTexture(_ phase: String) -> String {
    "minecraft:environment/celestial/moon/" + phase
  }
  static let endTexture = "minecraft:environment/end_sky"
}

struct SnapshotSky {
  var faces: [CGImage]

  init(
    record: SnapshotRecord, conditions: SnapshotEnvironment.Conditions, assets: VanillaAssets
  ) throws {
    let parameters = SkyParameters(record: record, conditions: conditions, root: assets.root)
    let (nether, end, sunDirection, daylight, rain, top, horizon) = (
      parameters.nether, parameters.end, parameters.sunDirection, parameters.daylight,
      parameters.rain, parameters.top, parameters.horizon
    )
    let sun = try Pixels(assets.texture(SkyParameters.sunTexture).image)
    let moon = try Pixels(assets.texture(SkyParameters.moonTexture(parameters.moonPhase)).image)
    let endSky = try Pixels(assets.texture(SkyParameters.endTexture).image)
    func celestial(_ direction: SIMD3<Float>, center: SIMD3<Float>, image: Pixels, size: Float)
      -> SIMD3<Float>
    {
      let depth = simd_dot(direction, center)
      guard depth > 0 else { return .zero }
      let right: SIMD3<Float> = [0, 0, 1]
      let up = simd_cross(center, right)
      let u = simd_dot(direction, right) / depth / size / 2 + 0.5
      let v = 0.5 - simd_dot(direction, up) / depth / size / 2
      guard u >= 0, u < 1, v >= 0, v < 1 else { return .zero }
      let pixel = image.sample(u, v)
      return SIMD3(pixel.x, pixel.y, pixel.z) * pixel.w * (1 - rain)
    }
    let size = 512
    faces = try (0..<6).map { face in
      let forward: SIMD3<Float> = [
        [1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1],
      ][face]
      let right: SIMD3<Float> = [
        [0, 0, -1], [0, 0, 1], [1, 0, 0], [1, 0, 0], [1, 0, 0], [-1, 0, 0],
      ][face]
      let down: SIMD3<Float> = [
        [0, -1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1], [0, -1, 0], [0, -1, 0],
      ][face]
      var bytes = [UInt8](repeating: 255, count: size * size * 4)
      for y in 0..<size {
        for x in 0..<size {
          let u = 2 * (Float(x) + 0.5) / Float(size) - 1
          let v = 2 * (Float(y) + 0.5) / Float(size) - 1
          let direction = simd_normalize(forward + right * u + down * v)
          let mix = pow(max(0, direction.y), 0.35)
          var color = horizon * (1 - mix) + top * mix
          if direction.y < -0.05 { color = horizon * max(0.12, 1 + direction.y) }
          let sunset =
            max(0, 1 - abs(sunDirection.y) * 4)
            * pow(max(0, simd_dot(direction, SIMD3(sunDirection.x, 0, 0))), 4)
            * max(0, 1 - abs(direction.y) * 3) * (1 - rain)
          color = color * (1 - sunset * 0.7) + SIMD3<Float>(1, 0.32, 0.06) * sunset * 0.7
          color += celestial(direction, center: sunDirection, image: sun, size: 0.3)
          color += celestial(direction, center: -sunDirection, image: moon, size: 0.2)
          // Direction-based stars remain fixed when the camera translates.
          let longitude = atan2(direction.z, direction.x)
          let latitude = asin(direction.y)
          let sx = Int(floor((longitude + .pi) * 220))
          let sy = Int(floor((latitude + .pi / 2) * 220))
          let hash = (UInt32(sx) &* 73_856_093) ^ (UInt32(sy) &* 19_349_663)
          if direction.y > 0, hash % 211 == 0 {
            color += SIMD3(repeating: pow(1 - daylight, 4) * (1 - rain) * 0.25)
          }
          if nether { color = [0.2, 0.03, 0.03] }
          if end {
            let pixel = endSky.sample(Float(x % 64) / 64, Float(y % 64) / 64)
            color = SIMD3(pixel.x, pixel.y, pixel.z) * 0.16
          }
          let index = (y * size + x) * 4
          for c in 0..<3 { bytes[index + c] = UInt8(min(255, max(0, color[c] * 255))) }
        }
      }
      guard let provider = CGDataProvider(data: Data(bytes) as CFData),
        let image = CGImage(
          width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
      else { throw ModelError.invalidAsset("sky") }
      return image
    }
  }

  /// A texture's bytes, premultiplied, as the sky samples them.
  struct Pixels {
    var width: Int, height: Int
    var bytes: [UInt8]
    init(_ image: CGImage) throws {
      width = image.width
      height = image.height
      bytes = [UInt8](repeating: 0, count: width * height * 4)
      let w = width
      let h = height
      try bytes.withUnsafeMutableBytes { buffer in
        guard
          let context = CGContext(
            data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ModelError.invalidAsset("sky texture") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      }
    }
    func sample(_ u: Float, _ v: Float) -> SIMD4<Float> {
      let index =
        (min(height - 1, Int(v * Float(height))) * width + min(width - 1, Int(u * Float(width))))
        * 4
      return SIMD4(
        Float(bytes[index]), Float(bytes[index + 1]), Float(bytes[index + 2]),
        Float(bytes[index + 3])) / 255
    }
  }
}
