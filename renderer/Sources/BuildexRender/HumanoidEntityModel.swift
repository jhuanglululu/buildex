import simd

enum HumanoidEntityModel {
  struct Part {
    var origin: SIMD3<Float>, size: SIMD3<Float>, uv: SIMD2<Float>, pivot: SIMD3<Float>
    var overlay: SIMD2<Float>
  }

  static func quads(
    _ entity: RenderEntity, data: SNBTValue, assets: VanillaAssets, omitted: inout Set<String>
  ) throws -> [BakedBlockQuad] {
    // An item that cannot be drawn is left out and named; the entity is still drawn.
    func drawn(_ item: String, _ make: () throws -> [BakedBlockQuad]) -> [BakedBlockQuad] {
      do { return try make() } catch {
        omitted.insert(MobOmissions.name(entity.type, item, error))
        return []
      }
    }
    let stand = entity.type == "minecraft:armor_stand"
    let skin = assets.skins[entity.id]
    let texture =
      stand ? "entity/armorstand/armorstand" : skin?.texture ?? "entity/player/wide/steve"
    let slim = !stand && skin?.slim == true
    let leftHanded =
      !stand && (entity.mainArm.map { $0 == "LEFT" } ?? (data["LeftHanded"]?.flag == true))
    func handPart(_ slot: String) -> String {
      (slot == "HAND") != leftHanded ? "RightArm" : "LeftArm"
    }
    let legacy =
      try assets.texture(texture.contains(":") ? texture : "minecraft:" + texture).image.height
      == 32
    let armWidth: Float = slim ? 3 : 4
    let parts: [String: Part] = [
      "Head": Part(
        origin: [-4, -8, -4], size: [8, 8, 8], uv: [0, 0], pivot: [0, 0, 0], overlay: [32, 0]),
      "Body": Part(
        origin: [-4, 0, -2], size: [8, 12, 4], uv: [16, 16], pivot: .zero, overlay: [16, 32]),
      "RightArm": Part(
        origin: [-armWidth + 1, -2, -2], size: [armWidth, 12, 4], uv: [40, 16], pivot: [-5, 2, 0],
        overlay: [40, 32]),
      "LeftArm": Part(
        origin: [-1, -2, -2], size: [armWidth, 12, 4], uv: legacy ? [40, 16] : [32, 48],
        pivot: [5, 2, 0], overlay: [48, 48]),
      "RightLeg": Part(
        origin: [-2, 0, -2], size: [4, 12, 4], uv: [0, 16], pivot: [-1.9, 12, 0], overlay: [0, 32]),
      "LeftLeg": Part(
        origin: [-2, 0, -2], size: [4, 12, 4], uv: legacy ? [0, 16] : [16, 48],
        pivot: [1.9, 12, 0], overlay: [0, 48]),
    ]
    let animated = !stand && entity.animation != nil
    let posed = animated ? HumanoidPoseAnimation.poses(entity) : [:]
    var motions: [String: ModelMotion] = [:]
    if animated {
      for name in parts.keys { motions[name] = HumanoidPoseAnimation.motion(entity, part: name) }
    }
    func angles(_ name: String) -> SIMD3<Float> {
      if let pose = posed[name] { return pose.angles }
      if stand {
        let defaults: [String: SIMD3<Float>] = [
          "LeftArm": [-10, 0, -10], "RightArm": [-15, 0, 10],
          "LeftLeg": [-1, 0, -1], "RightLeg": [1, 0, 1],
        ]
        return (data["Pose"]?[name]?.vector ?? defaults[name] ?? .zero) * .pi / 180
      }
      if name == "Head" {
        return [entity.pitch * .pi / 180, (entity.yaw - entity.bodyYaw) * .pi / 180, 0]
      }
      if name == "RightArm" || name == "LeftArm" {
        var pitch: Float = entity.riding == true ? -.pi / 5 : 0
        let holding = ["HAND", "OFF_HAND"].contains { slot in
          handPart(slot) == name && entity.equipment[slot].map { $0 != "minecraft:air" } == true
        }
        // 26.2 HumanoidModel applies ITEM after the passenger pose, then crouching.
        if holding { pitch = pitch * 0.5 - .pi / 10 }
        if entity.pose == "SNEAKING" { pitch += 0.4 }
        return [pitch, 0, 0]
      }
      if entity.riding == true {
        switch name {
        case "RightLeg": return [-1.4137167, .pi / 10, 0.07853982]
        case "LeftLeg": return [-1.4137167, -.pi / 10, -0.07853982]
        default: return .zero
        }
      }
      return entity.pose == "SNEAKING" && name == "Body" ? [0.5, 0, 0] : .zero
    }
    var result: [BakedBlockQuad] = []
    func add(
      _ name: String, _ part: Part, texture: String, uv: SIMD2<Float>? = nil, inflate: Float = 0
    ) throws {
      let start = result.count
      result += try EntityModels.box(
        part.origin, part.size, uv ?? part.uv, texture, assets: assets,
        pivot: posed[name]?.pivot ?? part.pivot, angles: angles(name), inflate: inflate)
      for i in start..<result.count { result[i].motion = motions[name] }
    }
    if data["Invisible"]?.flag != true {
      if stand {
        try add(
          "Head",
          Part(
            origin: [-1, -7, -1], size: [2, 7, 2], uv: [0, 0], pivot: [0, 1, 0], overlay: .zero),
          texture: texture)
        for (origin, size, uv) in [
          (SIMD3<Float>(-6, 0, -1.5), SIMD3<Float>(12, 3, 3), SIMD2<Float>(0, 26)),
          ([-3, 3, -1], [2, 7, 2], [16, 0]), ([1, 3, -1], [2, 7, 2], [48, 16]),
          ([-4, 10, -1], [8, 2, 2], [0, 48]),
        ] {
          try add(
            "Body", Part(origin: origin, size: size, uv: uv, pivot: .zero, overlay: .zero),
            texture: texture)
        }
        for (name, x, uv) in [
          ("RightLeg", Float(-1.9), SIMD2<Float>(8, 0)), ("LeftLeg", 1.9, [40, 16]),
        ] {
          try add(
            name,
            Part(
              origin: [-1, 0, -1], size: [2, 11, 2], uv: uv, pivot: [x, 12, 0], overlay: .zero),
            texture: texture)
        }
        if data["ShowArms"]?.flag == true {
          for (name, x, uv) in [
            ("RightArm", Float(-5), SIMD2<Float>(24, 0)), ("LeftArm", 5, [32, 16]),
          ] {
            try add(
              name,
              Part(
                origin: [x < 0 ? -2 : 0, -2, -1], size: [2, 12, 2], uv: uv, pivot: [x, 2, 0],
                overlay: .zero), texture: texture)
          }
        }
        if data["NoBasePlate"]?.flag != true {
          result += try EntityModels.box(
            [-6, 23, -6], [12, 1, 12], [0, 32], texture, assets: assets)
        }
      } else {
        // In a fixed order (a dictionary's order changes from one instance to the next), so the
        // same entity gives the same quads in the same order every time.
        for name in parts.keys.sorted() {
          let part = parts[name]!
          try add(name, part, texture: texture)
          let bit =
            ["Head": 64, "Body": 2, "LeftArm": 4, "RightArm": 8, "LeftLeg": 16, "RightLeg": 32][
              name] ?? 0
          if !legacy || name == "Head", (entity.playerAppearance?.skinLayers ?? 127) & bit != 0 {
            try add(
              name, part, texture: texture, uv: part.overlay, inflate: name == "Head" ? 0.5 : 0.25)
          }
        }
        if let cape = skin?.cape, (entity.playerAppearance?.skinLayers ?? 127) & 1 != 0,
          entity.equipment["CHEST"] != "minecraft:elytra"
        {
          let body = parts["Body"]!
          let pivot = posed["Body"]?.pivot ?? body.pivot
          let chestArmor = entity.equipment["CHEST"]?.hasSuffix("_chestplate") == true
          let offset: SIMD3<Float> = chestArmor ? [0, -0.85, 1.1] : .zero
          let local =
            simd_quatf(angle: 6 * .pi / 180, axis: [1, 0, 0])
            * simd_quatf(angle: .pi, axis: [0, 1, 0])
          let bodyTurn = EntityModels.rotation(angles("Body"))
          var capeQuads = BannerModel.box(
            from: [-5, 0, -1], to: [5, 16, 0], uv: [0, 0],
            texture: cape, textureSize: [64, 32]
          ).transformed {
            bodyTurn.act(local.act($0) + SIMD3(0, 0, 2)) + pivot + offset
          }
          var motion = motions["Body"]
          motion?.pivot += offset
          for i in capeQuads.indices { capeQuads[i].motion = motion }
          result += capeQuads
        }
      }
    }
    for (slot, item) in entity.equipment.sorted(by: { $0.key < $1.key }) {
      let appearance = entity.equipmentAppearance?[slot]
      let name = item.replacingOccurrences(of: "minecraft:", with: "")
      let material = name.split(separator: "_").first.map(String.init) ?? "iron"
      let armor = [
        "leather", "chainmail", "copper", "iron", "golden", "diamond", "netherite", "turtle",
      ]
      .contains(material)
      let selected: [String]
      switch slot {
      case "HEAD": selected = ["Head"]
      case "CHEST": selected = ["Body", "RightArm", "LeftArm"]
      case "LEGS": selected = ["Body", "RightLeg", "LeftLeg"]
      case "FEET": selected = ["RightLeg", "LeftLeg"]
      default: selected = []
      }
      if armor && !selected.isEmpty {
        let layers = try HumanoidEquipmentLayers.layers(
          material: material, leggings: slot == "LEGS",
          appearance: appearance, assets: assets)
        for name in selected {
          guard var part = parts[name] else { continue }
          part.uv = name.contains("Leg") ? [0, 16] : name.contains("Arm") ? [40, 16] : part.uv
          if name.contains("Arm") { part.size.x = 4 }
          for layer in layers {
            let start = result.count
            try add(name, part, texture: layer.texture, inflate: slot == "LEGS" ? 0.5 : 1)
            for i in start..<result.count {
              result[i].glint = layer.glint
              result[i].glintScale = 0.16
              result[i].color = layer.color
              result[i].doubleSided = true
              result[i].renderingOrder = layer.order
            }
          }
        }
      } else if slot == "HAND" || slot == "OFF_HAND" {
        let partName = handPart(slot)
        let part = parts[partName]!
        let left = partName == "LeftArm"
        var pivot = posed[partName]?.pivot ?? part.pivot
        // PlayerModel.translateToHand shifts slim arms half a model pixel inward.
        if slim { pivot.x += left ? -0.5 : 0.5 }
        let turn = EntityModels.rotation(angles(partName))
        let usingItem =
          entity.animation?.usingItem == true
          && (entity.animation?.useHand == "OFF_HAND" ? slot == "OFF_HAND" : slot == "HAND")
        let start = result.count
        let action = animated ? HumanoidHeldMotion.transform(entity, slot: slot, slim: slim) : nil
        result += drawn(item) {
          try ItemEntityModel.item(
            item, assets: assets,
            context: animated && HumanoidHeldMotion.atEye(entity, slot: slot)
              ? "head"
              : left ? "thirdperson_lefthand" : "thirdperson_righthand",
            skin: assets.skins[entity.id + ":" + slot], appearance: appearance,
            usingItem: usingItem, useTicks: entity.animation?.useTicks ?? 0,
            crossbowChargeDuration: entity.animation?.crossbowChargeDuration ?? 25)
        }.transformed {
          if let action { return action.apply($0) }
          // 26.2 ItemInHandLayer: arm * Rx(-90) * Ry(180) * T(±1,2,-10)/16.
          // Convert the context-transformed item to this model's pixel coordinates.
          return turn.act(SIMD3(-$0.x, -$0.z, -$0.y) * 16 + SIMD3(left ? 1 : -1, 10, -2))
            + pivot
        }
        let heldMotion = animated ? HumanoidHeldMotion.motion(entity, slot: slot, slim: slim) : nil
        for i in start..<result.count { result[i].motion = heldMotion }
      } else if slot == "HEAD" {
        let turn = EntityModels.rotation(angles("Head"))
        let pivot: SIMD3<Float> = posed["Head"]?.pivot ?? (stand ? [0, 1, 0] : .zero)
        let start = result.count
        if SpecialBlockModels.isSkull(item) {
          // CustomHeadLayer submits raw skull geometry at 1.1875, bypassing
          // the item model/display context entirely (including model overrides).
          let block = Block(x: 0, y: 0, z: 0, material: "stone", rawState: item)
          result += drawn(item) {
            try SpecialBlockModels.quads(
              block: block, snbt: nil, assets: assets,
              skin: assets.skins[entity.id + ":" + slot])
          }.transformed {
            let raw = ($0 - SIMD3(0.5, 0, 0.5)) * SIMD3(-1, -1, 1)
            return turn.act(raw * 16 * 1.1875) + pivot
          }
        } else {
          result += drawn(item) {
            try ItemEntityModel.item(
              item, assets: assets, context: "head",
              skin: assets.skins[entity.id + ":" + slot], appearance: appearance)
          }.transformed {
            // CustomHeadLayer: T(0,-.25,0) * Ry(180) * S(.625,-.625,-.625).
            turn.act(SIMD3(-$0.x, -$0.y, $0.z) * 10 + SIMD3(0, -4, 0)) + pivot
          }
        }
        for i in start..<result.count { result[i].motion = motions["Head"] }
      }
    }
    let scale: Float = stand ? (data["Small"]?.flag == true ? 0.5 : 1) : 0.9375
    result = result.transformed { SIMD3($0.x, 24 - $0.y, -$0.z) * scale / 16 }
    if ["SWIMMING", "FALL_FLYING"].contains(entity.pose)
      || (entity.pose == "SLEEPING" && entity.bedFacing == nil)
    {
      result = result.transformed {
        EntityModels.rotation([-.pi / 2, 0, 0]).act($0) + SIMD3(0, 0.3, 0)
      }
    } else if entity.pose == "SNEAKING" {
      result = result.transformed { $0 - SIMD3(0, 0.125, 0) }
    }
    return result
  }
}
