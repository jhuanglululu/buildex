import simd

/// The game's `PoseStack` while a layer draws something that is not a model cube on a mob (a
/// held item, a worn head, a carried block): it maps the layer's local coordinates, in blocks,
/// to the model space of `MobModel`, in pixels. It starts at the model's origin.
struct MobPoseStack {
  private(set) var matrix = Self.pixels

  private static let pixels = simd_float4x4(diagonal: [16, 16, 16, 1])
  private static let blocks = simd_float4x4(diagonal: [1.0 / 16, 1.0 / 16, 1.0 / 16, 1])

  /// The `translateAndRotate` of part `part` of `model` posed by `pose`, with every part above
  /// it from the root down, as the game's `translateToHand` and `translateToHead` do. Nothing
  /// changes when the model has no such part.
  mutating func enter(_ model: MobModel, part: String, pose: MobPose) {
    guard let transform = model.transform(of: part, pose: pose) else { return }
    matrix = matrix * Self.blocks * transform * Self.pixels
  }

  mutating func translate(_ x: Float, _ y: Float, _ z: Float) {
    var move = matrix_identity_float4x4
    move.columns.3 = [x, y, z, 1]
    matrix = matrix * move
  }

  /// A rotation by `angle` radians about axis `axis`, as `poseStack.rotate(Axis.XP, angle)`.
  mutating func rotate(_ axis: SIMD3<Float>, _ angle: Float) {
    matrix = matrix * simd_float4x4(simd_quatf(angle: angle, axis: axis))
  }

  /// A rotation by `angle` degrees, as `poseStack.rotateDegrees`.
  mutating func rotate(_ axis: SIMD3<Float>, degrees angle: Float) {
    rotate(axis, angle * .pi / 180)
  }

  mutating func scale(_ x: Float, _ y: Float, _ z: Float) {
    matrix = matrix * simd_float4x4(diagonal: [x, y, z, 1])
  }

  /// `quads`, in blocks of the layer's local space, moved to model space. A mirroring transform
  /// keeps the faces' winding.
  func place(_ quads: [BakedBlockQuad]) -> [BakedBlockQuad] {
    var result = quads.transformed { MobModel.apply(matrix, $0) }
    if simd_determinant(matrix) < 0 {
      for i in result.indices {
        result[i].vertices.reverse()
        result[i].uv.reverse()
      }
    }
    return result
  }
}

extension MobModel {
  /// The part named `name`, as the model declares it; nil when it has none.
  func part(_ name: String) -> MobPart? {
    func find(_ part: MobPart) -> MobPart? {
      if part.name == name { return part }
      for child in part.children {
        if let found = find(child) { return found }
      }
      return nil
    }
    return find(root)
  }
}

/// The items and blocks a mob's drawing could not draw and left out (a held item whose model
/// the assets lack), as names for the unsupported things.
final class MobOmissions {
  var names: Set<String> = []

  /// How an entity's item or block left out is named: `<entity type> <thing>: <reason>`.
  static func name(_ entityType: String, _ thing: String, _ error: Error) -> String {
    "\(entityType) \(thing): \(error.localizedDescription)"
  }
}

/// The four models of a humanoid armour set (the game's `ArmorModelSet`), one per slot.
struct MobArmorModels {
  var head: MobModel
  var chest: MobModel
  var legs: MobModel
  var feet: MobModel
}

/// Where the game's `CustomHeadLayer` puts a worn head or a block on the head
/// (`CustomHeadLayer.Transforms`).
struct MobHeadTransforms {
  var yOffset: Float = 0
  var skullYOffset: Float = 0
  var horizontalScale: Float = 1
  var verticalScale: Float = 1

  static let standard = MobHeadTransforms()
  /// VillagerRenderer.CUSTOM_HEAD_TRANSFORMS, for villagers and zombie villagers.
  static let villager = MobHeadTransforms(
    yOffset: -0.1171875, skullYOffset: -0.07421875, horizontalScale: 1)
  /// PiglinRenderer.PIGLIN_CUSTOM_HEAD_TRANSFORMS.
  static let piglin = MobHeadTransforms(horizontalScale: 1.0019531)
}

/// Worn armour, held items, worn heads and carried blocks, as the game's `HumanoidArmorLayer`,
/// `ItemInHandLayer`, `CustomHeadLayer` and `CrossedArmsItemLayer` draw them. Any mob's drawing
/// can use these: the layers go in `MobDrawing.layers`, the quads in `MobDrawing.held`.
extension MobContext {
  /// A whole number read from a capture (untrusted), clamped to `range` without trapping:
  /// rounded toward zero, nil when absent or not a number (NaN), infinities clamped to the
  /// range's ends.
  static func whole(_ value: Float?, in range: ClosedRange<Int>) -> Int? {
    guard let value, !value.isNaN else { return nil }
    let clamped = min(max(value, Float(range.lowerBound)), Float(range.upperBound))
    return min(max(Int(clamped.rounded(.towardZero)), range.lowerBound), range.upperBound)
  }

  /// The quads `make` gives for `thing` (an item or block id); none when it throws, and then the
  /// thing is named among the unsupported things, so a mob is drawn without what it cannot draw.
  func drawn(_ thing: String, _ make: () throws -> [BakedBlockQuad]) -> [BakedBlockQuad] {
    do { return try make() } catch {
      omitted.names.insert(MobOmissions.name(entity.type, thing, error))
      return []
    }
  }

  /// Whether the mob's main hand is its left (`mainArm` LEFT).
  var leftHanded: Bool { entity.mainArm == "LEFT" }

  /// The slot whose item the right or the left arm holds: the main hand's (`HAND`) on the main
  /// arm, the off hand's (`OFF_HAND`) on the other.
  func handSlot(right: Bool) -> String { right != leftHanded ? "HAND" : "OFF_HAND" }

  /// The item id in `slot` without `minecraft:`; nil when the slot is empty.
  func item(_ slot: String) -> String? {
    guard let item = entity.equipment[slot], item != "minecraft:air" else { return nil }
    return item.replacingOccurrences(of: "minecraft:", with: "")
  }

  /// The equipment asset of humanoid armour worn in its own slot (`HEAD`, `CHEST`, `LEGS`,
  /// `FEET`), as the vanilla items' `equippable` component names it; nil for any other item,
  /// which `HumanoidArmorLayer` does not draw (a helmet in the chest slot, a carved pumpkin).
  func armorAsset(_ slot: String) -> String? {
    guard let name = item(slot) else { return nil }
    if name == "turtle_helmet" { return slot == "HEAD" ? "turtle_scute" : nil }
    let pieces = ["HEAD": "_helmet", "CHEST": "_chestplate", "LEGS": "_leggings", "FEET": "_boots"]
    guard let suffix = pieces[slot], name.hasSuffix(suffix) else { return nil }
    let material = String(name.dropLast(suffix.count))
    let materials = ["leather", "chainmail", "copper", "iron", "golden", "diamond", "netherite"]
    guard materials.contains(material) else { return nil }
    return material == "golden" ? "gold" : material
  }

  /// HumanoidArmorLayer: the armour in the chest, legs, feet and head slots, each on its model
  /// of `models`, which the caller poses as the mob (`MobDrawing.pose`). Babies use the
  /// equipment's `humanoid_baby` layers, leggings the `humanoid_leggings` ones.
  func armorLayers(_ models: MobArmorModels, order: Int = 0) throws -> [MobDrawing.Layer] {
    var result: [MobDrawing.Layer] = []
    for (slot, model) in [
      ("CHEST", models.chest), ("LEGS", models.legs), ("FEET", models.feet),
      ("HEAD", models.head),
    ] {
      guard let asset = armorAsset(slot) else { continue }
      let layerType = baby ? "humanoid_baby" : slot == "LEGS" ? "humanoid_leggings" : "humanoid"
      result += try equipmentLayers(
        asset, appearance: entity.equipmentAppearance?[slot], layerType: layerType, model: model,
        order: order)
    }
    return result
  }

  /// The item in `slot` drawn with the item display context `display` (`thirdperson_righthand`,
  /// `head`, `ground`...) at `stack`, in model space; none for an empty slot, and none for an
  /// item that cannot be drawn, which is then named among the unsupported things.
  func itemQuads(_ slot: String, display: String, at stack: MobPoseStack) -> [BakedBlockQuad] {
    guard let item = entity.equipment[slot], item != "minecraft:air" else { return [] }
    return stack.place(
      drawn(item) {
        try ItemEntityModel.item(
          item, assets: assets, context: display, skin: assets.skins[entity.id + ":" + slot],
          appearance: entity.equipmentAppearance?[slot])
      })
  }

  /// ItemInHandLayer.submitArmWithItem for one arm, `stack` being at the arm (after the
  /// model's `translateToHand`): the item turned to point forward from the hand, a baby's
  /// nearer the hand.
  func handItem(right: Bool, at stack: MobPoseStack, babyOffset: Bool? = nil)
    -> [BakedBlockQuad]
  {
    var stack = stack
    stack.rotate([1, 0, 0], degrees: -90)
    stack.rotate([0, 1, 0], degrees: 180)
    let small = babyOffset ?? baby
    let offset: SIMD3<Float> = small ? [0, 1, -4.5] : [1, 2, -10]
    stack.translate((right ? 1 : -1) * offset.x / 16, offset.y / 16, offset.z / 16)
    return itemQuads(
      handSlot(right: right), display: right ? "thirdperson_righthand" : "thirdperson_lefthand",
      at: stack)
  }

  /// ItemInHandLayer with HumanoidModel's `translateToHand`: the items of both hands, each at
  /// the end of its arm (parts `right_arm` and `left_arm` of `model`, posed by `pose`).
  func handItems(
    model: MobModel, pose: MobPose, rightArm: String = "right_arm", leftArm: String = "left_arm"
  ) -> [BakedBlockQuad] {
    var result: [BakedBlockQuad] = []
    for (right, part) in [(true, rightArm), (false, leftArm)] {
      var stack = MobPoseStack()
      stack.enter(model, part: part, pose: pose)
      result += handItem(right: right, at: stack)
    }
    return result
  }

  /// CustomHeadLayer: a mob head item in the head slot drawn as the skull block 1.1875 times
  /// its size, any other item there that is not armour drawn with the `head` display context,
  /// on part `head` of `model` posed by `pose`. `scale` is the model's
  /// `getCustomHeadLayerScale`, below 1 for babies.
  func headItem(
    model: MobModel, pose: MobPose, head: String = "head", scale: Float = 1,
    transforms: MobHeadTransforms = .standard
  ) -> [BakedBlockQuad] {
    guard let item = entity.equipment["HEAD"], item != "minecraft:air", armorAsset("HEAD") == nil
    else { return [] }
    var stack = MobPoseStack()
    stack.scale(transforms.horizontalScale, transforms.verticalScale, transforms.horizontalScale)
    stack.enter(model, part: head, pose: pose)
    stack.scale(scale, scale, scale)
    if SpecialBlockModels.isSkull(item) {
      stack.translate(0, transforms.skullYOffset, 0)
      stack.scale(1.1875, 1.1875, 1.1875)
      // SpecialBlockModels gives the skull as a placed block; SkullBlockRenderer puts the model
      // at the block's bottom centre, turned upside down.
      let block = Block(x: 0, y: 0, z: 0, material: "stone", rawState: item)
      let skull = drawn(item) {
        try SpecialBlockModels.quads(
          block: block, snbt: nil, assets: assets, skin: assets.skins[entity.id + ":HEAD"])
      }.transformed { ($0 - SIMD3(0.5, 0, 0.5)) * SIMD3(-1, -1, 1) }
      return stack.place(skull)
    }
    stack.translate(0, -0.25 + transforms.yOffset, 0)
    stack.rotate([0, 1, 0], degrees: 180)
    stack.scale(0.625, -0.625, -0.625)
    return itemQuads("HEAD", display: "head", at: stack)
  }

  /// CrossedArmsItemLayer: the main hand's item held in front of crossed arms (part `arms` of
  /// `model`), with the `ground` display context, as villagers and wandering traders hold it.
  func crossedArmsItem(model: MobModel, pose: MobPose, arms: String = "arms")
    -> [BakedBlockQuad]
  {
    var stack = MobPoseStack()
    stack.enter(model, part: arms, pose: pose)
    stack.rotate([1, 0, 0], 0.75)
    stack.scale(1.07, 1.07, 1.07)
    stack.translate(0, 0.13, -0.34)
    stack.rotate([1, 0, 0], .pi)
    return itemQuads("HAND", display: "ground", at: stack)
  }
}
