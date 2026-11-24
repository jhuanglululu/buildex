import CoreGraphics
import Foundation
import simd

struct BiomeColors {
  var grass: SIMD3<Float>
  var foliage: SIMD3<Float>
  var dryFoliage: SIMD3<Float>
  var water: SIMD3<Float>

  static func rgb(_ value: Int) -> SIMD3<Float> {
    SIMD3(Float((value >> 16) & 255), Float((value >> 8) & 255), Float(value & 255)) / 255
  }
  static func rgb(_ text: String?) -> SIMD3<Float>? {
    guard let text,
      let value = Int(text.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16)
    else { return nil }
    return rgb(value)
  }

  static func load(_ name: String, assets: VanillaAssets) throws -> BiomeColors {
    struct Definition: Decodable {
      struct Effects: Decodable {
        var grassColor: String?, foliageColor: String?, dryFoliageColor: String?,
          waterColor: String?
        var grassColorModifier: String?
      }
      var temperature: Float
      var downfall: Float
      var effects: Effects
    }
    let id = try BlockResource(name)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let biome = try decoder.decode(
      Definition.self,
      from: Data(
        contentsOf: assets.root.appendingPathComponent(
          "data/\(id.namespace)/worldgen/biome/\(id.path).json")))
    let temperature = min(1, max(0, biome.temperature))
    let humidity = min(1, max(0, biome.downfall)) * temperature
    func map(_ name: String) throws -> SIMD3<Float> {
      let texture: VanillaAssets.BlockTexture = try assets.texture("minecraft:colormap/" + name)
      let image = texture.image
      guard
        let pixel = image.cropping(
          to: CGRect(
            x: Int((1 - temperature) * 255), y: Int((1 - humidity) * 255), width: 1, height: 1))
      else { throw ModelError.invalidAsset("biome colormap") }
      var bytes = [UInt8](repeating: 0, count: 4)
      try bytes.withUnsafeMutableBytes { data in
        guard
          let context = CGContext(
            data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ModelError.invalidAsset("biome colormap") }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      }
      return SIMD3(Float(bytes[0]), Float(bytes[1]), Float(bytes[2])) / 255
    }
    var grass = try rgb(biome.effects.grassColor) ?? map("grass")
    if biome.effects.grassColorModifier == "dark_forest" { grass = (grass + rgb(0x28340a)) / 2 }
    // Swamp's small noise-dependent variation is deferred; use its primary vanilla tint.
    if biome.effects.grassColorModifier == "swamp" { grass = rgb(0x6a7039) }
    return try BiomeColors(
      grass: grass, foliage: rgb(biome.effects.foliageColor) ?? map("foliage"),
      dryFoliage: rgb(biome.effects.dryFoliageColor) ?? map("dry_foliage"),
      water: rgb(biome.effects.waterColor) ?? rgb(0x3f76e4))
  }
}

// Snapshot-only environment: no player effects or camera-dependent changes to lighting. A view
// over a snapshot's sections: what lighting, tints and neighbour tests read, with the preview's
// time and weather. It copies no cells.
struct SnapshotEnvironment {
  /// The time and weather the environment lights for.
  struct Conditions {
    var timeOfDay: Int64
    var fullTime: Int64?
    var storm: Bool
    var thundering: Bool
  }
  let record: SnapshotRecord
  private(set) var conditions: Conditions
  func sky(assets: VanillaAssets) throws -> SnapshotSky {
    try SnapshotSky(record: record, conditions: conditions, assets: assets)
  }
  let bounds: SnapshotBounds
  private let states: [String]
  private let opaqueStates: [Bool]
  private let airStates: [Bool]
  private let properties: [SnapshotLightProperties?]
  private let colors: [BiomeColors]
  private var daylight: Float = 1
  private var skyColor: SIMD3<Float> = .one

  func atTime(_ time: Int64) -> SnapshotEnvironment {
    var copy = self
    copy.conditions = Conditions(timeOfDay: time, fullTime: 0, storm: false, thundering: false)
    copy.updateLighting()
    return copy
  }

  private mutating func updateLighting() {
    let time = Float((conditions.timeOfDay % 24000 + 24000) % 24000)
    let day: Float
    if time >= 730 && time <= 11270 {
      day = 1
    } else if time > 11270 && time < 13140 {
      day = 1 - (time - 11270) / 1870
    } else if time >= 13140 && time <= 22860 {
      day = 0
    } else {
      day = ((time < 730 ? time + 24000 : time) - 22860) / 1870
    }
    daylight =
      (0.24 + 0.76 * day) * (conditions.thundering ? 0.6 : conditions.storm ? 0.8 : 1)
    skyColor = BiomeColors.rgb(0x7a7aff) * (1 - day) + SIMD3<Float>(repeating: day)
  }

  init(record: SnapshotRecord, assets: VanillaAssets, previewTime: Int64? = nil) throws {
    self.record = record
    conditions =
      previewTime.map { Conditions(timeOfDay: $0, fullTime: 0, storm: false, thundering: false) }
      ?? Conditions(
        timeOfDay: record.timeOfDay, fullTime: record.fullTime, storm: record.storm,
        thundering: record.thundering)
    bounds = record.capturedBounds
    let entries = record.domain.states
    states = entries.map(\.name)
    properties = entries.map(\.light)
    opaqueStates = entries.map(\.opaque)
    airStates = entries.map(\.isAir)
    colors = try record.domain.biomeColors(assets: assets)
    updateLighting()
  }

  static func brightness(_ level: Float) -> Float {
    let value = min(1, max(0, level / 15))
    return value / (4 - 3 * value)
  }

  func light(sky: Int, block: Int) -> SIMD3<Float> {
    let level = Float(block) / 15
    let mix = 0.9 * pow(2 * level - 1, 2)
    let warm = BiomeColors.rgb(-10100) * (1 - mix) + SIMD3<Float>(repeating: mix)
    let raw =
      SIMD3<Float>(repeating: 10.0 / 255) + skyColor * Self.brightness(Float(sky)) * daylight
      + warm * Self.brightness(Float(block)) * 1.4
    let color = simd_clamp(raw, .zero, SIMD3(repeating: 1))
    let maximum = max(color.x, color.y, color.z)
    // Fixed preview gamma 0.5, without flicker, potion effects or client overrides.
    let adjusted = maximum > 0 ? color * ((1 - pow(1 - maximum, 4)) / maximum) : color
    return (color + adjusted) / 2
  }

  func light(block: Block, quad: BakedBlockQuad) -> SIMD3<Float> {
    let value = lightIndex(block: block, quad: quad)
    return light(sky: Int(value >> 4), block: Int(value & 15))
  }

  func lightIndex(block: Block, quad: BakedBlockQuad) -> UInt8 {
    let properties = properties(at: SIMD3(block.x, block.y, block.z))
    if properties?.emissiveRendering == true { return 255 }
    let vertices = quad.vertices
    let cross = simd_cross(vertices[1] - vertices[0], vertices[2] - vertices[0])
    let normal =
      simd_length_squared(cross) > 0.0000001 ? simd_normalize(cross) : SIMD3<Float>(0, 1, 0)
    let center = vertices.reduce(SIMD3<Float>.zero, +) / 4 + normal * 0.01
    let x = block.x + Int(floor(center.x))
    let y = block.y + Int(floor(center.y))
    let z = block.z + Int(floor(center.z))
    let own = sample(block.x, block.y, block.z) ?? 0
    let emission =
      properties?.lightEmission
      ?? (["minecraft:lava", "minecraft:lava_cauldron"].contains(block.blockType) ? 15 : 0)
    if quad.texture.hasPrefix("minecraft:block/water_")
      || quad.texture.hasPrefix("minecraft:block/lava_")
    {
      let vertical = sample(block.x, block.y + (normal.y < -0.5 ? -1 : 1), block.z) ?? own
      return UInt8(
        max(Int(own >> 4), Int(vertical >> 4)) * 16
          + max(emission, Int(own & 15), Int(vertical & 15)))
    }
    let neighbor = sample(x, y, z) ?? own
    return UInt8(Int(neighbor >> 4) * 16 + max(emission, Int(neighbor & 15)))
  }

  func properties(at position: SIMD3<Int>) -> SnapshotLightProperties? {
    guard bounds.contains(x: position.x, y: position.y, z: position.z) else { return nil }
    return properties[Int(record.state(position.x, position.y, position.z))]
  }

  var coreBounds: SnapshotBounds { record.coreBounds }

  func occludes(at position: SIMD3<Int>) -> Bool {
    guard bounds.contains(x: position.x, y: position.y, z: position.z) else { return false }
    return opaqueStates[Int(record.state(position.x, position.y, position.z))]
  }

  func block(at position: SIMD3<Int>) -> Block? {
    guard bounds.contains(x: position.x, y: position.y, z: position.z) else { return nil }
    let i = Int(record.state(position.x, position.y, position.z))
    guard !airStates[i] else { return nil }
    return Block(
      x: position.x, y: position.y, z: position.z, material: "stone", rawState: states[i])
  }

  func sample(_ x: Int, _ y: Int, _ z: Int) -> UInt8? {
    guard bounds.contains(x: x, y: y, z: z) else { return nil }
    return record.light(x, y, z)
  }

  func tint(block: Block, quad: BakedBlockQuad) -> SIMD3<Float> {
    if quad.texture.hasPrefix("minecraft:block/lava_") { return SIMD3(repeating: 1) }
    let water = quad.texture.hasPrefix("minecraft:block/water_")
    guard quad.tinted || water else { return quad.color ?? SIMD3(repeating: 1) }
    let type = block.blockType
    if ["minecraft:pink_petals", "minecraft:wildflowers"].contains(type), quad.tintIndex == 0 {
      return SIMD3(repeating: 1)
    }
    if type == "minecraft:birch_leaves" { return BiomeColors.rgb(-8_345_771) }
    if type == "minecraft:spruce_leaves" { return BiomeColors.rgb(-10_380_959) }
    if type == "minecraft:lily_pad" { return BiomeColors.rgb(-14_647_248) }
    if type.contains("attached_") && type.hasSuffix("_stem") { return BiomeColors.rgb(-2_046_180) }
    if type.hasSuffix("_stem") {
      let age = min(7, max(0, Int(block.blockState["age"] ?? "0") ?? 0))
      return SIMD3(Float(age * 32), Float(255 - age * 8), Float(age * 4)) / 255
    }
    if type == "minecraft:redstone_wire" {
      let power = Float(min(15, max(0, Int(block.blockState["power"] ?? "0") ?? 0))) / 15
      return SIMD3(
        power * 0.6 + (power > 0 ? 0.4 : 0.3), max(0, power * power * 0.7 - 0.5),
        max(0, power * power * 0.6 - 0.7))
    }
    var sum = SIMD3<Float>.zero
    var count: Float = 0
    for dz in -1...1 {
      for dx in -1...1 {
        let x = block.x + dx
        let z = block.z + dz
        guard bounds.contains(x: x, y: block.y, z: z) else { continue }
        let color = colors[Int(record.biome(x, block.y, z))]
        sum +=
          water || type == "minecraft:water_cauldron"
          ? color.water
          : type == "minecraft:leaf_litter"
            ? color.dryFoliage
            : type.hasSuffix("_leaves") || type == "minecraft:vine" ? color.foliage : color.grass
        count += 1
      }
    }
    return count > 0 ? sum / count : SIMD3(repeating: 1)
  }
}
