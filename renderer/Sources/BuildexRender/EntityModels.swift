import simd

enum EntityModels {
  static func rotation(_ angles: SIMD3<Float>) -> simd_quatf {
    simd_quatf(angle: angles.z, axis: [0, 0, 1])
      * simd_quatf(angle: angles.y, axis: [0, 1, 0])
      * simd_quatf(angle: angles.x, axis: [1, 0, 0])
  }

  static func box(
    _ origin: SIMD3<Float>, _ size: SIMD3<Float>, _ uv: SIMD2<Float>,
    _ texture: String, assets: VanillaAssets, pivot: SIMD3<Float> = .zero,
    angles: SIMD3<Float> = .zero, inflate: Float = 0
  ) throws -> [BakedBlockQuad] {
    let center = origin + size / 2
    let r = rotation(angles)
    return try SpecialBlockModels.box(origin, origin + size, uv, texture, assets: assets)
      .transformed {
        r.act(($0 - center) * (size + SIMD3(repeating: inflate * 2)) / size + center) + pivot
      }
  }

  /// An entity's quads in world coordinates. Held and worn items it cannot draw are left out
  /// and added to `omitted`.
  static func quads(_ entity: RenderEntity, assets: VanillaAssets, omitted: inout Set<String>)
    throws -> [BakedBlockQuad]
  {
    let data = try SNBTValue.parse(entity.snbt)
    let name = entity.type.replacingOccurrences(of: "minecraft:", with: "")
    var quads: [BakedBlockQuad]
    switch name {
    case "player", "mannequin", "armor_stand":
      quads = try HumanoidEntityModel.quads(
        entity, data: data, assets: assets, omitted: &omitted)
      if entity.pose == "SLEEPING", let facing = entity.bedFacing {
        let direction: SIMD3<Float>
        let angle: Float
        switch facing {
        case "SOUTH":
          direction = [0, 0, 1]
          angle = .pi / 2
        case "WEST":
          direction = [-1, 0, 0]
          angle = 0
        case "NORTH":
          direction = [0, 0, -1]
          angle = .pi * 1.5
        default:
          direction = [1, 0, 0]
          angle = .pi
        }
        let turn =
          simd_quatf(angle: angle, axis: [0, 1, 0])
          * simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
          * simd_quatf(angle: .pi / 2, axis: [0, 1, 0])
        return quads.transformed { turn.act($0) - direction * 1.52 + entity.position }
      }
    case "block_display", "item_display", "text_display":
      return try DisplayEntityModel.quads(entity, data: data, assets: assets)
    case "item_frame", "glow_item_frame", "painting":
      return try HangingEntityModel.quads(entity, data: data, assets: assets)
    case "end_crystal": quads = try crystal(data, origin: entity.position, assets: assets)
    case "cushion": return try cushion(entity, data: data, assets: assets)
    default:
      if MobModels.drawings[name] != nil {
        return try MobModels.quads(entity, data: data, assets: assets, omitted: &omitted)
      } else if name.contains("minecart") {
        quads = try cart(entity, name: name, data: data, assets: assets)
      } else if name.hasSuffix("boat") || name.hasSuffix("raft") {
        quads = try boat(name, assets: assets)
      } else {
        return []
      }
    }
    let yaw = name == "player" || name == "mannequin" ? entity.bodyYaw : entity.yaw
    let turn = simd_quatf(angle: -yaw * .pi / 180, axis: [0, 1, 0])
    return quads.transformed { turn.act($0) + entity.position }
  }

  /// 26.3 CushionModel and CushionRenderer: one 16 × 4 × 16 cube shrunk by 0.005, turned to
  /// the nearest horizontal direction, upside down and lifted a quarter block.
  private static func cushion(_ entity: RenderEntity, data: SNBTValue, assets: VanillaAssets)
    throws -> [BakedBlockQuad]
  {
    let colors = [
      "white", "orange", "magenta", "light_blue", "yellow", "lime", "pink", "gray",
      "light_gray", "cyan", "purple", "blue", "brown", "green", "red", "black",
    ]
    let saved = data["color"]?.text ?? "white"
    let color = colors.contains(saved) ? saved : "white"
    let texture = "entity/cushion/\(color)_cushion"
    let quads = try box(
      [-31, -4, -1], [16, 4, 16], [0, 0], texture, assets: assets, pivot: [23, 4, -7],
      inflate: -0.005)
    // Direction.fromYRot, then 180° minus that direction's yaw.
    let quarter = Int((entity.yaw / 90 + 0.5).rounded(.down).truncatingRemainder(dividingBy: 4)) & 3
    let turn =
      simd_quatf(angle: Float(180 - quarter * 90) * .pi / 180, axis: [0, 1, 0])
      * simd_quatf(angle: .pi, axis: [1, 0, 0])
    return quads.transformed { turn.act($0 / 16 + SIMD3(0, -0.25, 0)) + entity.position }
  }

  private static func crystal(_ data: SNBTValue, origin: SIMD3<Float>, assets: VanillaAssets) throws
    -> [BakedBlockQuad]
  {
    let texture = "entity/end_crystal/end_crystal"
    var result: [BakedBlockQuad] = []
    if data["ShowBottom"]?.text != "0b" && data["ShowBottom"]?.text != "false" {
      result += try box([-6, 0, -6], [12, 4, 12], [0, 16], texture, assets: assets)
        .transformed { $0 / 8 }
    }
    for i in 0..<3 {
      let scale: Float = i == 0 ? 1 : i == 1 ? 0.875 : 0.67
      let tilt = simd_quatf(angle: .pi / 3 * Float(i + 1), axis: simd_normalize(SIMD3(1, 0, 1)))
      var part = try box(
        [-4, -4, -4], [8, 8, 8], i == 2 ? [32, 0] : [0, 0], texture, assets: assets
      )
      .transformed { tilt.act($0 * scale / 8) + SIMD3(0, 1.2, 0) }
      for index in part.indices {
        part[index].emissive = true
        part[index].motion = ModelMotion(
          pivot: [0, 1.2, 0], axis: [0, 1, 0], amplitude: 0,
          period: 6, phase: Float(i), bob: 0.15, spin: true, bobPeriod: 3)
      }
      result += part
    }
    // Vanilla declares a 64×32 model atlas; this texture is supplied at twice that resolution.
    for i in result.indices { result[i].uv = result[i].uv.map { $0 * 2 } }
    if let target = data["BeamTarget"], let x = target["X"]?.number,
      let y = target["Y"]?.number, let z = target["Z"]?.number
    {
      let start = SIMD3<Float>(0, 1.2, 0)
      let end = SIMD3(x + 0.5, y + 0.5, z + 0.5) - origin
      let delta = end - start
      let length = simd_length(delta)
      if length > 0.01, length < 4096 {
        let rotation = simd_quatf(from: SIMD3(0, 0, 1), to: delta / length)
        for side in 0..<8 {
          let a = Float(side) * .pi / 4
          let b = Float(side + 1) * .pi / 4
          let vertices = [
            SIMD3<Float>(cos(a) * 0.2, sin(a) * 0.2, 0),
            [cos(a) * 0.75, sin(a) * 0.75, length], [cos(b) * 0.75, sin(b) * 0.75, length],
            [cos(b) * 0.2, sin(b) * 0.2, 0],
          ].map { rotation.act($0) + start }
          var quad = BakedBlockQuad(
            vertices: vertices,
            uv: [
              [Float(side) / 8, 0], [Float(side) / 8, length / 2],
              [Float(side + 1) / 8, length / 2], [Float(side + 1) / 8, 0],
            ],
            texture: "minecraft:entity/end_crystal/end_crystal_beam", cull: nil, shade: 1,
            tinted: false, translucent: false)
          quad.doubleSided = true
          quad.emissive = true
          quad.uvScroll = [0, -0.2]
          result.append(quad)
        }
      }
    }
    return result
  }

  private static func cart(
    _ entity: RenderEntity, name: String, data: SNBTValue, assets: VanillaAssets
  ) throws
    -> [BakedBlockQuad]
  {
    let texture = "entity/minecart/minecart"
    var result = try box(
      [-10, -8, -1], [20, 16, 2], [0, 10], texture, assets: assets,
      pivot: [0, 4, 0], angles: [.pi / 2, 0, 0])
    for (pivot, angle) in [
      (SIMD3<Float>(-9, 4, 0), Float.pi * 1.5), ([9, 4, 0], .pi / 2),
      ([0, 4, -7], .pi), ([0, 4, 7], 0),
    ] {
      result += try box(
        [-8, -9, -1], [16, 8, 2], [0, 0], texture, assets: assets,
        pivot: pivot, angles: [0, angle, 0])
    }
    result = result.transformed { SIMD3($0.x, 8 - $0.y, -$0.z) / 16 }
    let custom = entity.displayBlock ?? ItemEntityModel.blockState(data["DisplayState"])
    let cargo =
      custom
      ?? [
        "chest_minecart": "minecraft:chest", "hopper_minecart": "minecraft:hopper",
        "tnt_minecart": "minecraft:tnt", "furnace_minecart": "minecraft:furnace",
        "command_block_minecart": "minecraft:command_block",
        "spawner_minecart": "minecraft:spawner",
      ][name]
    if let cargo {
      let contents =
        try custom != nil
        ? ItemEntityModel.block(cargo, assets: assets)
        : ItemEntityModel.item(cargo, assets: assets).transformed { $0 + SIMD3(repeating: 0.5) }
      let y = Float(entity.displayOffset ?? 6) / 16 * 0.75
      result += contents.transformed {
        ($0 - SIMD3(0.5, 0, 0.5)) * 0.75 + SIMD3(0, y, 0)
      }
    }
    return result
  }

  private static func boat(_ name: String, assets: VanillaAssets) throws -> [BakedBlockQuad] {
    let chest = name.contains("chest")
    let raft = name.contains("raft")
    let wood = name.replacingOccurrences(of: "_chest", with: "")
      .replacingOccurrences(of: "_boat", with: "").replacingOccurrences(of: "_raft", with: "")
    let texture = "entity/" + (chest ? "chest_boat/" : "boat/") + wood
    var result: [BakedBlockQuad] = []
    if raft {
      result += try box([-14, -2, -9], [28, 3, 18], [0, 0], texture, assets: assets)
      result += try box([-14, -5, -9], [28, 3, 18], [0, 21], texture, assets: assets)
    } else {
      result += try box(
        [-14, -9, -3], [28, 16, 3], [0, 0], texture, assets: assets,
        pivot: [0, 3, 1], angles: [.pi / 2, 0, 0])
      result += try box(
        [-13, -7, -1], [18, 6, 2], [0, 19], texture, assets: assets,
        pivot: [-15, 4, 4], angles: [0, .pi * 1.5, 0])
      result += try box(
        [-8, -7, -1], [16, 6, 2], [0, 27], texture, assets: assets,
        pivot: [15, 4, 0], angles: [0, .pi / 2, 0])
      for side in [Float(-1), 1] {
        result += try box(
          [-14, -7, -1], [28, 6, 2], side < 0 ? [0, 35] : [0, 43],
          texture, assets: assets, pivot: [0, 4, side * 9], angles: [0, side < 0 ? .pi : 0, 0])
      }
    }
    for side in [Float(-1), 1] {
      let uv: SIMD2<Float> =
        raft ? (side > 0 ? [0, 24] : [40, 24]) : (side > 0 ? [62, 0] : [62, 20])
      let pivot = SIMD3<Float>(3, raft ? -4 : -5, side * 9)
      let angles = SIMD3<Float>(0, side > 0 ? 0 : .pi, .pi / 16)
      result += try box(
        [-1, 0, -5], [2, 2, 18], uv, texture, assets: assets, pivot: pivot, angles: angles)
      result += try box(
        [side > 0 ? -1.001 : 0.001, -3, 8], [1, 6, 7], uv, texture,
        assets: assets, pivot: pivot, angles: angles)
    }
    if chest {
      let y: Float = raft ? -10.1 : -5
      result += try box(
        .zero, [12, 8, 12], [0, 76], texture, assets: assets,
        pivot: [-2, y, -6], angles: [0, -.pi / 2, 0])
      result += try box(
        .zero, [12, 4, 12], [0, 59], texture, assets: assets,
        pivot: [-2, y - 4, -6], angles: [0, -.pi / 2, 0])
      result += try box(
        .zero, [2, 4, 1], [0, 59], texture, assets: assets,
        pivot: [-1, y - 1, -1], angles: [0, -.pi / 2, 0])
    }
    // Vanilla rotates the boat model another quarter turn and raises it by 3/8 block.
    return result.transformed { SIMD3($0.z, 6 - $0.y, $0.x) / 16 }
  }
}
