import CoreGraphics
import Foundation
import simd

struct SpecialBlockEffects {
  var blocks: [SIMD3<Int>: Block]
  var maxY: Int
  var opaqueStates: Set<String>
  var environment: SnapshotEnvironment?

  init(
    neighbors: [Block], maxY: Int, opaqueStates: Set<String>,
    environment: SnapshotEnvironment? = nil
  ) {
    blocks = Dictionary(
      neighbors.map { (SIMD3($0.x, $0.y, $0.z), $0) }, uniquingKeysWith: { _, b in b })
    self.maxY = maxY
    self.opaqueStates = opaqueStates
    self.environment = environment
  }

  private func at(_ position: SIMD3<Int>) -> Block? {
    blocks[position] ?? environment?.block(at: position)
  }

  func conduit(_ block: Block, assets: VanillaAssets) throws -> [BakedBlockQuad]? {
    let origin = SIMD3(block.x, block.y, block.z)
    for y in -1...1 {
      for z in -1...1 {
        for x in -1...1 {
          guard let neighbor = at(origin &+ SIMD3(x, y, z)),
            FluidCell(neighbor)?.kind == .water
              || neighbor.blockType == "minecraft:conduit"
                && neighbor.blockState["waterlogged"] == "true"
          else { return nil }
        }
      }
    }
    let frameBlocks: Set<String> = [
      "minecraft:prismarine", "minecraft:prismarine_bricks", "minecraft:dark_prismarine",
      "minecraft:sea_lantern",
    ]
    var frame = 0
    for y in -2...2 {
      for z in -2...2 {
        for x in -2...2 {
          let a = abs(x)
          let b = abs(y)
          let c = abs(z)
          if (a > 1 || b > 1 || c > 1)
            && (x == 0 && (b == 2 || c == 2) || y == 0 && (a == 2 || c == 2)
              || z == 0 && (a == 2 || b == 2)),
            let neighbor = at(origin &+ SIMD3(x, y, z)),
            frameBlocks.contains(neighbor.blockType)
          {
            frame += 1
          }
        }
      }
    }
    guard frame >= 16 else { return nil }
    let center: SIMD3<Float> = [0.5, 0.5, 0.5]
    var cage = try SpecialBlockModels.box(
      [-4, -4, -4], [4, 4, 4], [0, 0], "entity/conduit/cage", assets: assets
    )
    .transformed { $0 / 16 + center }
    let cageMotion = ConduitMotion.cage(center: center)
    for i in cage.indices {
      cage[i].motion = cageMotion
    }
    let windTexture = try ConduitMotion.windTexture(assets: assets)
    var wind = try SpecialBlockModels.box(
      [-8, -8, -8], [8, 8, 8], [0, 0], windTexture, assets: assets
    )
    .transformed { $0 / 16 + center }
    var inner = wind.transformed { p in
      let p = p - center
      return SIMD3(-p.x, p.y, -p.z) * 0.875 + center
    }
    let windMotion = ConduitMotion.wind(center: center)
    for i in wind.indices {
      wind[i].motion = windMotion
      wind[i].doubleSided = true
    }
    for i in inner.indices { inner[i].doubleSided = true }
    let eyeTexture = "minecraft:entity/conduit/" + (frame >= 42 ? "open_eye" : "closed_eye")
    _ = try assets.texture(eyeTexture)
    let eye = BakedBlockQuad(
      vertices: [SIMD3<Float>(-1, 1, 0), [-1, -1, 0], [1, -1, 0], [1, 1, 0]].map {
        $0 * (4.01 / 24) + center
      },
      uv: [[0, 0], [0, 0.5], [0.5, 0.5], [0.5, 0]], texture: eyeTexture, cull: nil, shade: 1,
      tinted: false,
      translucent: false, doubleSided: true,
      motion: ConduitMotion.eye(center: center))
    return cage + wind + inner + [eye]
  }

  func beacon(_ block: Block, assets: VanillaAssets) throws -> [BakedBlockQuad] {
    let metals: Set<String> = [
      "minecraft:iron_block", "minecraft:gold_block", "minecraft:emerald_block",
      "minecraft:diamond_block", "minecraft:netherite_block",
    ]
    for x in -1...1 {
      for z in -1...1 {
        guard let below = at(SIMD3(block.x + x, block.y - 1, block.z + z)),
          metals.contains(below.blockType)
        else { return [] }
      }
    }
    guard maxY > block.y else { return [] }
    let texture = "minecraft:entity/beacon/beacon_beam"
    _ = try assets.texture(texture)
    var color = SIMD3<Float>(repeating: 1)
    var firstColor = true
    var segments: [(Int, Int, SIMD3<Float>)] = []
    var start = block.y
    for y in (block.y + 1)...maxY {
      guard let above = at(SIMD3(block.x, y, block.z)) else { continue }
      if above.blockType.hasSuffix("_stained_glass")
        || above.blockType.hasSuffix("_stained_glass_pane")
      {
        let name = above.blockType.replacingOccurrences(of: "minecraft:", with: "")
          .replacingOccurrences(of: "_stained_glass_pane", with: "").replacingOccurrences(
            of: "_stained_glass", with: "")
        if let rgb = BannerModel.dyes[name] {
          segments.append((start, y, color))
          start = y
          color = firstColor ? BiomeColors.rgb(rgb) : (color + BiomeColors.rgb(rgb)) / 2
          firstColor = false
        }
      } else if above.blockType != "minecraft:bedrock",
        opaqueStates.contains(above.rawState ?? above.blockType)
          || environment?.occludes(at: SIMD3(block.x, y, block.z)) == true
      {
        return []
      }
    }
    segments.append((start, maxY + 1, color))
    var result: [BakedBlockQuad] = []
    for (start, end, color) in segments where end > start {
      for radius in [Float(0.2), 0.25] {
        let halfWidth = radius == 0.2 ? radius / sqrt(2) : radius
        let repeats = Float(end - start) * (radius == 0.2 ? 2.5 : 1)
        for face in [BlockFace.north, .south, .west, .east] {
          result.append(
            BakedBlockQuad(
              vertices: face.corners(
                [0.5 - halfWidth, Float(start - block.y), 0.5 - halfWidth],
                [0.5 + halfWidth, Float(end - block.y), 0.5 + halfWidth]),
              uv: [
                [0, 0], [0, repeats], [1, repeats], [1, 0],
              ],
              texture: texture, cull: nil, shade: 1, tinted: false, translucent: radius > 0.2,
              color: color, doubleSided: true, emissive: true,
              motion: radius == 0.2
                ? ModelMotion(
                  pivot: [0.5, 0, 0.5], axis: [0, 1, 0], amplitude: 0, period: 8, spin: true) : nil,
              opacity: radius > 0.2 ? 0.125 : 1,
              uvScroll: [0, -4]))
        }
      }
    }
    return result
  }

  static func portal(_ block: Block, assets: VanillaAssets) throws -> [BakedBlockQuad] {
    let name = "minecraft:entity/end_portal/end_portal"
    _ = try assets.texture(name)
    _ = try assets.texture("minecraft:environment/end_sky")
    let gateway = block.blockType == "minecraft:end_gateway"
    return BlockFace.allCases.map { face in
      var quad = BakedBlockQuad(
        vertices: face.corners([0, gateway ? 0 : 0.375, 0], [1, gateway ? 1 : 0.75, 1]),
        uv: [[0, 0], [0, 1], [1, 1], [1, 0]], texture: name, cull: face, shade: 1, tinted: false,
        translucent: false, emissive: true)
      quad.portalLayers = gateway ? 16 : 15
      return quad
    }
  }
}
