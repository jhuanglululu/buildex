import Foundation
import simd

enum SpecialBlockModels {
  static func isSkull(_ name: String) -> Bool {
    let name = name.replacingOccurrences(of: "minecraft:", with: "")
      .replacingOccurrences(of: "_wall_", with: "_")
    return [
      "player_head", "dragon_head", "piglin_head", "zombie_head", "creeper_head",
      "skeleton_skull", "wither_skeleton_skull",
    ].contains(name)
  }

  static func replacesModel(_ block: Block) -> Bool {
    let name = block.blockType
    return name.hasSuffix("chest") || name.hasSuffix("shulker_box")
      || name.hasSuffix("copper_golem_statue")
      || isSkull(name)
      || [
        "minecraft:decorated_pot", "minecraft:conduit", "minecraft:moving_piston",
        "minecraft:end_portal",
        "minecraft:end_gateway",
      ].contains(name)
  }

  static func quads(
    block: Block, snbt: String?, assets: VanillaAssets, powered: Bool = false,
    skin: SkinLibrary.Skin? = nil, animation: SnapshotTile.Animation? = nil,
    shelfItems: [String: RenderEntity.ItemAppearance]? = nil
  )
    throws -> [BakedBlockQuad]
  {
    let name = block.blockType.replacingOccurrences(of: "minecraft:", with: "")
    if name.hasSuffix("_shelf") {
      return try ShelfModel.quads(block, snbt: snbt, assets: assets, appearances: shelfItems)
    }
    if name.hasSuffix("copper_golem_statue") {
      return try CopperStatueModel.quads(block, assets: assets)
    }
    if name == "moving_piston" {
      return try MovingPistonModel.quads(block, snbt: snbt, assets: assets)
    }
    if name.hasSuffix("chest") { return try chest(block, assets: assets, animation: animation) }
    if name.hasSuffix("shulker_box") {
      return try shulker(block, assets: assets, animation: animation)
    }
    if isSkull(name) {
      return try head(
        block, assets: assets,
        powered: block.blockState["powered"].map { $0 == "true" } ?? powered, skin: skin)
    }
    if name == "decorated_pot" { return try pot(block, snbt: snbt, assets: assets) }
    if name == "conduit" {
      return try box([-3, -3, -3], [3, 3, 3], [0, 0], "entity/conduit/base", assets: assets)
        .transformed { $0 / 16 + SIMD3(repeating: 0.5) }
    }
    if name == "bell" {
      let result = try
        (box([-3, -6, -3], [3, 1, 3], [0, 0], "entity/bell/bell_body", assets: assets)
        .transformed { $0 + SIMD3(8, 12, 8) }
        + box([4, 4, 4], [12, 6, 12], [0, 13], "entity/bell/bell_body", assets: assets))
        .transformed { $0 / 16 }
      return BlockEntityMotion.bell(result, animation: animation)
    }
    return []
  }

  static func yaw(_ block: Block) -> simd_quatf {
    let angle: Float =
      block.blockState["facing"].map {
        ["south": Float(0), "west": 90, "north": 180, "east": 270][$0] ?? 0
      } ?? Float(Int(block.blockState["rotation"] ?? "0") ?? 0) * 22.5
    return simd_quatf(angle: -angle * .pi / 180, axis: [0, 1, 0])
  }

  static func box(
    _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ uv: SIMD2<Float>,
    _ texture: String, assets: VanillaAssets
  ) throws -> [BakedBlockQuad] {
    let name = texture.contains(":") ? texture : "minecraft:" + texture
    let image = try assets.texture(name).image
    return BannerModel.box(
      from: a, to: b, uv: uv, texture: name,
      textureSize: [Float(image.width), Float(image.height)])
  }

  private static func chest(
    _ block: Block, assets: VanillaAssets, animation: SnapshotTile.Animation?
  ) throws -> [BakedBlockQuad] {
    let name = block.blockType
    let kind = block.blockState["type"] ?? "single"
    var texture = name.contains("ender") ? "ender" : name.contains("trapped") ? "trapped" : "normal"
    if name.contains("copper") {
      texture = "copper"
      for stage in ["exposed", "weathered", "oxidized"] where name.contains(stage) {
        texture += "_" + stage
      }
    }
    if kind != "single" { texture += "_" + kind }
    let path = "entity/chest/" + texture
    let left = kind == "left"
    let right = kind == "right"
    let x: Float = left ? 0 : 1
    let end: Float = right ? 16 : 15
    var result = try box([x, 0, 1], [end, 10, 15], [0, 19], path, assets: assets)
    var lid = try box([x, 9, 1], [end, 14, 15], [0, 0], path, assets: assets)
    lid += try box(
      [left ? 0 : right ? 15 : 7, 7, 15],
      [left ? 1 : right ? 16 : 9, 11, 16], [0, 0], path, assets: assets)
    let open = min(1, max(0, animation?.openProgress ?? (animation?.openTarget == true ? 1 : 0)))
    let turn = simd_quatf(angle: -(1 - pow(1 - open, 3)) * .pi / 2, axis: [1, 0, 0])
    result += lid.transformed { turn.act($0 - SIMD3(0, 9, 1)) + SIMD3(0, 9, 1) }
    if left || right {
      let seam: Float = left ? 0 : 16
      result.removeAll { $0.vertices.allSatisfy { abs($0.x - seam) < 0.0001 } }
    }
    let rotation = yaw(block)
    return result.transformed { rotation.act($0 / 16 - SIMD3(0.5, 0, 0.5)) + SIMD3(0.5, 0, 0.5) }
  }

  private static func shulker(
    _ block: Block, assets: VanillaAssets, animation: SnapshotTile.Animation?
  ) throws -> [BakedBlockQuad] {
    let color = block.blockType.replacingOccurrences(of: "minecraft:", with: "")
      .replacingOccurrences(of: "_shulker_box", with: "")
    let path = "entity/shulker/" + (color == "shulker_box" ? "shulker" : "shulker_" + color)
    let result =
      try box([-8, 16, -8], [8, 24, 8], [0, 28], path, assets: assets)
      + BlockEntityMotion.shulkerLid(
        box([-8, 8, -8], [8, 20, 8], [0, 0], path, assets: assets), animation: animation)
    let face = BlockFace(rawValue: block.blockState["facing"] ?? "up") ?? .up
    // Direction.getRotation includes a face-specific axial roll.
    let x = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
    let rotation: simd_quatf
    switch face {
    case .up: rotation = simd_quatf(angle: 0, axis: [0, 1, 0])
    case .down: rotation = simd_quatf(angle: .pi, axis: [1, 0, 0])
    case .north: rotation = x * simd_quatf(angle: .pi, axis: [0, 0, 1])
    case .south: rotation = x
    case .west: rotation = x * simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
    case .east: rotation = x * simd_quatf(angle: -.pi / 2, axis: [0, 0, 1])
    }
    return result.transformed {
      rotation.act(($0 / 16 - SIMD3(0, 1, 0)) * SIMD3(1, -1, -1)) * 0.9995 + SIMD3(repeating: 0.5)
    }
  }

  private static func head(
    _ block: Block, assets: VanillaAssets, powered: Bool, skin: SkinLibrary.Skin?
  ) throws
    -> [BakedBlockQuad]
  {
    let name = block.blockType
    let texture: String
    if name.contains("wither") {
      texture = "entity/skeleton/wither_skeleton"
    } else if name.contains("skeleton") {
      texture = "entity/skeleton/skeleton"
    } else if name.contains("zombie") {
      texture = "entity/zombie/zombie"
    } else if name.contains("creeper") {
      texture = "entity/creeper/creeper"
    } else if name.contains("dragon") {
      texture = "entity/enderdragon/dragon"
    } else if name.contains("piglin") {
      texture = "entity/piglin/piglin"
    } else {
      texture = skin?.texture ?? assets.skins[block.id]?.texture ?? "entity/player/wide/steve"
    }
    var result: [BakedBlockQuad]
    if name.contains("dragon") {
      result =
        try box([-6, -1, -24], [6, 4, -8], [176, 44], texture, assets: assets)
        + box([-8, -8, -10], [8, 8, 6], [112, 30], texture, assets: assets)
      for x in [Float(-5), 3] {
        result += try box([x, -12, -4], [x + 2, -8, 2], [0, 0], texture, assets: assets)
        result += try box([x, -3, -22], [x + 2, -1, -18], [112, 0], texture, assets: assets)
      }
      var jaw = try box([-6, 0, -16], [6, 4, 0], [176, 65], texture, assets: assets)
        .transformed { simd_quatf(angle: 0.2, axis: [1, 0, 0]).act($0) + SIMD3(0, 4, -8) }
      if powered {
        for i in jaw.indices {
          jaw[i].motion = ModelMotion(
            pivot: [0, 4, -8], axis: [1, 0, 0], amplitude: 0.2, period: 0.5, phase: -.pi / 2)
        }
      }
      result += jaw
      result = result.transformed { $0 * 0.75 + SIMD3(0, -7.986666, 0) }
    } else if name.contains("piglin") {
      result =
        try box([-5, -8, -4], [5, 0, 4], [0, 0], texture, assets: assets)
        + box([-2, -4, -5], [2, 0, -4], [31, 1], texture, assets: assets)
        + box([2, -2, -5], [3, 0, -4], [2, 4], texture, assets: assets)
        + box([-3, -2, -5], [-2, 0, -4], [2, 0], texture, assets: assets)
      for side in [Float(-1), 1] {
        let rotation = simd_quatf(angle: -side * 0.7, axis: [0, 0, 1])
        var ear = try box(
          [side < 0 ? -1 : 0, 0, -2], [side < 0 ? 0 : 1, 5, 2],
          side < 0 ? [39, 6] : [51, 6], texture, assets: assets
        )
        .transformed { rotation.act($0) + SIMD3(side * 4.5, -6, 0) }
        if powered {
          for i in ear.indices {
            ear[i].motion = ModelMotion(
              pivot: [side * 4.5, -6, 0], axis: [0, 0, 1],
              amplitude: -side * 0.2, period: side > 0 ? 0.5 / 1.2 : 0.5)
          }
        }
        result += ear
      }
    } else {
      result = try box([-4, -8, -4], [4, 0, 4], [0, 0], texture, assets: assets)
      if name.contains("player") || name.contains("zombie") {
        // Inflate geometry without changing the cube net's texture dimensions.
        result += try box([-4, -8, -4], [4, 0, 4], [32, 0], texture, assets: assets)
          .transformed { ($0 - SIMD3(0, -4, 0)) * 1.0625 + SIMD3(0, -4, 0) }
      }
    }
    let wall = name.contains("_wall_")
    let face = BlockFace(rawValue: block.blockState["facing"] ?? "north") ?? .north
    let center = SIMD3<Float>(0.5, wall ? 0.25 : 0, 0.5) - (wall ? face.normal * 0.25 : .zero)
    let rotation = wall ? yaw(block) * simd_quatf(angle: .pi, axis: [0, 1, 0]) : yaw(block)
    return result.transformed { rotation.act($0 * SIMD3(-1, -1, 1) / 16) + center }
  }

  /// 26.3 PotDecorations: optional `back`, `left`, `right` and `front`, each an item id or an
  /// item stack `{id, count, components}`. The four item ids in that order; "" is an empty side.
  static func potSides(_ decorations: SNBTValue?) -> [String] {
    ["back", "left", "right", "front"].map { side in
      decorations?[side]?.text ?? decorations?[side]?["id"]?.text ?? ""
    }
  }

  /// The pot block entity data for the four sides as `potSides` returns them.
  static func potData(_ sides: [String]) throws -> String {
    var sherds: [String: String] = [:]
    for (side, item) in zip(["back", "left", "right", "front"], sides) where !item.isEmpty {
      sherds[side] = item
    }
    return String(
      decoding: try JSONSerialization.data(
        withJSONObject: ["sherds": sherds], options: [.sortedKeys]), as: UTF8.self)
  }

  private static func pot(_ block: Block, snbt: String?, assets: VanillaAssets) throws
    -> [BakedBlockQuad]
  {
    let data = try snbt.map(SNBTValue.parse)
    let sherds = potSides(data?["sherds"])
    let base = "entity/decorated_pot/decorated_pot_base"
    var result =
      try box([4.1, 17.1, 4.1], [11.9, 19.9, 11.9], [0, 0], base, assets: assets)
      + box([4.8, 19.8, 4.8], [11.2, 21.2, 11.2], [0, 5], base, assets: assets)
    result = result.transformed { SIMD3($0.x, 37 - $0.y, 16 - $0.z) }
    result += try box([1, 0, 1], [15, 16, 15], [-14, 13], base, assets: assets)
      .filter { quad in
        quad.vertices.allSatisfy { $0.y == 0 } || quad.vertices.allSatisfy { $0.y == 16 }
      }
    // Back, left, right, front. DecoratedPotRenderer.getSideSprite draws the plain side for
    // an empty side and for any item without a pottery pattern, such as brick.
    for (i, face) in [BlockFace.north, .west, .east, .south].enumerated() {
      let item = sherds[i]
      let pattern = item.replacingOccurrences(of: "minecraft:", with: "")
        .replacingOccurrences(of: "_pottery_sherd", with: "_pottery_pattern")
      let path =
        "minecraft:entity/decorated_pot/"
        + (item.hasSuffix("_pottery_sherd") ? pattern : "decorated_pot_side")
      _ = try assets.texture(path)
      result.append(
        BakedBlockQuad(
          vertices: face.corners([1, 0, 1], [15, 16, 15]),
          uv: [[1.0 / 16, 0], [1.0 / 16, 1], [15.0 / 16, 1], [15.0 / 16, 0]], texture: path,
          cull: nil, shade: 1, tinted: false, translucent: false))
    }
    let rotation = yaw(block) * simd_quatf(angle: .pi, axis: [0, 1, 0])
    return result.transformed { rotation.act($0 / 16 - SIMD3(0.5, 0, 0.5)) + SIMD3(0.5, 0, 0.5) }
  }
}

extension Array where Element == BakedBlockQuad {
  func transformed(_ transform: (SIMD3<Float>) -> SIMD3<Float>) -> Self {
    map { quad in
      var copy = quad
      copy.vertices = copy.vertices.map(transform)
      if let motion = copy.motion {
        copy.motion?.pivot = transform(motion.pivot)
        copy.motion?.axis = simd_normalize(
          transform(motion.pivot + motion.axis) - transform(motion.pivot))
        copy.motion?.keyframes = motion.keyframes?.map { frame in
          var value = frame
          let rotation = simd_quatf(vector: frame.rotation)
          if abs(rotation.angle) > 0.000001 {
            let axis = simd_normalize(
              transform(motion.pivot + rotation.axis) - transform(motion.pivot))
            value.rotation = simd_quatf(angle: rotation.angle, axis: axis).vector
          }
          value.translation = transform(motion.pivot + frame.translation) - transform(motion.pivot)
          return value
        }
      }
      return copy
    }
  }
}
