import Foundation
import simd

enum ItemEntityModel {
  static func block(_ state: String, assets: VanillaAssets) throws -> [BakedBlockQuad] {
    if ["minecraft:air", "minecraft:cave_air", "minecraft:void_air"].contains(state) { return [] }
    let block = Block(x: 0, y: 0, z: 0, material: "stone", rawState: state)
    if SpecialBlockModels.replacesModel(block) {
      return try SpecialBlockModels.quads(block: block, snbt: nil, assets: assets)
    }
    let variants = try assets.state(block.blockType).matching(block.blockState)
    let baker = BlockModelBaker(assets: assets)
    return try variants.compactMap { $0.values.first }.flatMap { try baker.bake($0) }
  }

  static func blockState(_ data: SNBTValue?) -> String? {
    guard let data, let name = data["Name"]?.text else { return nil }
    if case .compound(let properties) = data["Properties"], !properties.isEmpty {
      return name + "["
        + properties.keys.sorted().map { "\($0)=\(properties[$0]?.text ?? "")" }.joined(
          separator: ",") + "]"
    }
    return name
  }

  static func item(
    _ name: String, assets: VanillaAssets, context: String = "none",
    skin: SkinLibrary.Skin? = nil, snbt: String? = nil,
    appearance: RenderEntity.ItemAppearance? = nil, usingItem: Bool = false,
    useTicks: Float = 0, crossbowChargeDuration: Float = 25
  ) throws
    -> [BakedBlockQuad]
  {
    if name == "minecraft:air" || appearance?.modelRemoved == true { return [] }
    let modelName = appearance?.itemModel ?? name
    let id = try BlockResource(modelName)
    let definition = try? Data(contentsOf: assets.url(modelName, category: "items", suffix: "json"))
    let json = definition.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let itemModel = json?["model"] as? [String: Any]
    let leaves =
      try itemModel.map {
        try ItemModelSelection.leaves(
          $0, appearance: appearance, context: context,
          usingItem: usingItem, useTicks: useTicks, crossbowChargeDuration: crossbowChargeDuration)
      }
      ?? [
        ItemModelSelection.Leaf(
          model: ["type": "minecraft:model", "model": "\(id.namespace):item/\(id.path)"],
          transform: matrix_identity_float4x4)
      ]
    return try leaves.flatMap { selection in
      let leaf = selection.model
      let reference =
        leaf["model"] as? String ?? leaf["base"] as? String
        ?? "\(id.namespace):item/\(id.path)"
      let special = leaf["type"] as? String == "minecraft:special"
      let specialData = leaf["model"] as? [String: Any]
      let specialQuads = try specialData.flatMap {
        try SpecialItemGeometry.quads(
          type: $0["type"] as? String ?? "",
          color: $0["color"] as? String, attachment: $0["attachment"] as? String,
          appearance: appearance, assets: assets)
      }
      let itemSNBT = try appearance.map { try SpecialBlockModels.potData($0.sherds) } ?? snbt
      var quads =
        try specialQuads
        ?? rawItem(
          modelName, reference: reference, assets: assets, skin: skin,
          snbt: itemSNBT, appearance: appearance,
          state: (specialData?["pose"] as? String).map { modelName + "[copper_golem_pose=\($0)]" })
      // Recover raw model coordinates before vanilla's node-local transform and
      // ItemTransform's -0.5 centering. Placed skulls/pots include block-only transforms.
      quads = quads.transformed { p in
        let raw: SIMD3<Float>
        if specialQuads != nil {
          raw = p
        } else if special && (modelName.hasSuffix("head") || modelName.hasSuffix("skull")) {
          raw = [-p.x, -p.y - 0.5, p.z]
        } else if special && modelName == "minecraft:decorated_pot" {
          raw = [0.5 - p.x, p.y + 0.5, 0.5 - p.z]
        } else if special && modelName == "minecraft:conduit" {
          raw = p
        } else if special && modelName.hasSuffix("shulker_box") {
          raw = p / 0.9995 * SIMD3(1, -1, -1) + SIMD3(0, 1, 0)
        } else if special && modelName.hasSuffix("copper_golem_statue") {
          // CopperGolemStatueModel resets root Y and rotates its raw root around Z.
          raw = [-p.x, p.y + 0.5, -p.z]
        } else {
          raw = p + SIMD3(repeating: 0.5)
        }
        let v = selection.transform * SIMD4(raw, 1)
        return SIMD3(v.x, v.y, v.z) - SIMD3(repeating: 0.5)
      }
      if simd_determinant(selection.transform) < 0 {
        for i in quads.indices {
          quads[i].vertices.reverse()
          quads[i].uv.reverse()
        }
      }
      let tints = (leaf["tints"] as? [[String: Any]] ?? []).map {
        ItemModelSelection.tint($0, appearance: appearance)
      }
      for i in quads.indices {
        if let index = quads[i].tintIndex, index >= 0, index < tints.count {
          quads[i].color = tints[index]
        }
        if !special { quads[i].glint = appearance?.glint ?? false }
        if specialData?["type"] as? String == "minecraft:shield" { quads[i].glintScale = 0.5 }
      }
      guard let display = try? assets.model(reference).display[context] else { return quads }
      return transform(quads, display: display, left: context.hasSuffix("lefthand"))
    }
  }

  private static func transform(
    _ quads: [BakedBlockQuad], display: ModelDefinition.DisplayTransform,
    left: Bool
  ) -> [BakedBlockQuad] {
    func vector(_ values: [Float]?, fallback: SIMD3<Float>) -> SIMD3<Float> {
      guard let values, values.count == 3, values.allSatisfy(\.isFinite) else { return fallback }
      return [values[0], values[1], values[2]]
    }
    let scale = vector(display.scale, fallback: SIMD3(repeating: 1))
    var angles = vector(display.rotation, fallback: .zero) * .pi / 180
    var translation = vector(display.translation, fallback: .zero) / 16
    if left {
      angles.y = -angles.y
      angles.z = -angles.z
      translation.x = -translation.x
    }
    // ItemTransform applies rotationXYZ (Rx * Ry * Rz), unlike entity Euler rotation.
    let rotation =
      simd_quatf(angle: angles.x, axis: [1, 0, 0])
      * simd_quatf(angle: angles.y, axis: [0, 1, 0]) * simd_quatf(angle: angles.z, axis: [0, 0, 1])
    return quads.transformed { rotation.act($0 * scale) + translation }
  }

  private static func rawItem(
    _ name: String, reference: String, assets: VanillaAssets,
    skin: SkinLibrary.Skin?, snbt: String?, appearance: RenderEntity.ItemAppearance?, state: String?
  ) throws
    -> [BakedBlockQuad]
  {
    let probe = Block(x: 0, y: 0, z: 0, material: "stone", rawState: state ?? name)
    if SpecialBlockModels.replacesModel(probe), skin != nil || snbt != nil {
      return try SpecialBlockModels.quads(block: probe, snbt: snbt, assets: assets, skin: skin)
        .transformed { $0 - SIMD3(repeating: 0.5) }
    }
    if let model = try? assets.model(reference), !model.elements.isEmpty {
      return try BlockModelBaker(assets: assets).bake(BlockVariant(model: reference))
        .transformed { $0 - SIMD3(repeating: 0.5) }
    }
    if SpecialBlockModels.replacesModel(probe) {
      return try SpecialBlockModels.quads(block: probe, snbt: snbt, assets: assets, skin: skin)
        .transformed { $0 - SIMD3(repeating: 0.5) }
    }
    let model = try? assets.model(reference)
    let layers = (0..<5).map { "layer\($0)" }.prefix { model?.textures[$0] != nil }
    let textures = try layers.map { try model!.texture("#" + $0) }
    return try (textures.isEmpty ? [reference] : textures).enumerated().flatMap { layer, texture in
      let sprite = try assets.texture(texture)
      return try GeneratedItemGeometry.quads(
        texture: texture, layer: layer,
        images: sprite.animation?.frames ?? [sprite.image])
    }
  }
}
