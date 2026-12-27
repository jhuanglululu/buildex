import Foundation
import simd

/// What a mob's picture is made of, in the game's model space (see `MobModel`).
struct MobDrawing {
  /// One model drawn with one texture: the mob's body, a layer over it (horse markings, wool)
  /// or equipment (a saddle, horse armour, a carpet).
  struct Layer {
    var model: MobModel
    var texture: String
    var color: SIMD3<Float>? = nil
    /// Drawn after layers of a lower order where they cover the same place, as the game's
    /// `submitNodeCollector.order`.
    var order = 0
    var translucent = false
    var glint = false
    /// Whether it is equipment, which an invisible mob still shows.
    var equipment = false
    /// Whether it is drawn full bright, as the game's eyes layers (an enderman's eyes) are.
    var emissive = false
    /// Whether an invisible mob still shows it, as the game's eyes layers.
    var showsWhenInvisible = false
    /// The layer's opacity, for translucent layers the game blends at less than full strength.
    var opacity: Float = 1
  }

  /// The pose every layer's model is drawn in.
  var pose = MobPose()
  var layers: [Layer] = []
  /// Quads not made of model cubes (the mushrooms on a mooshroom), in model space.
  var extra: [BakedBlockQuad] = []
  /// Quads not made of model cubes that an invisible mob still shows (held items, worn heads,
  /// an enderman's block), in model space.
  var held: [BakedBlockQuad] = []
}

/// What a mob type's drawing function is given.
struct MobContext {
  /// The whole number under `key` in the look data, 0 when it is missing or not a number an
  /// `Int` can hold. Records are untrusted: this never traps, and callers check the range.
  func whole(_ key: String) -> Int {
    guard let number = data[key]?.number, number.isFinite else { return 0 }
    return Int(exactly: number.rounded(.towardZero)) ?? 0
  }

  let entity: RenderEntity
  let data: SNBTValue
  let assets: VanillaAssets
  /// The items and blocks the drawing left out, named among the unsupported things.
  let omitted = MobOmissions()

  /// The entity type without `minecraft:`.
  var type: String { entity.type.replacingOccurrences(of: "minecraft:", with: "") }
  var baby: Bool { entity.baby == true }
  var invisible: Bool { entity.invisible == true }
  /// Whether something rides it.
  var ridden: Bool { !(entity.passengers ?? []).isEmpty }
  /// The head's yaw from the body's, −180 to 180 degrees, as the game's render state `yRot`.
  var headYaw: Float {
    let turn = (entity.yaw - entity.bodyYaw).truncatingRemainder(dividingBy: 360)
    return turn >= 180 ? turn - 360 : turn < -180 ? turn + 360 : turn
  }
  /// The head's pitch in degrees, positive looking down.
  var headPitch: Float { entity.pitch }

  /// The head's yaw and pitch in radians, as most models turn their head.
  var look: SIMD3<Float> { [headPitch * .pi / 180, headYaw * .pi / 180, 0] }

  /// A texture's full name from its path below `textures/`.
  static func texture(_ path: String) -> String {
    path.contains(":") ? path : "minecraft:" + path
  }

  /// The equipment asset (`assets/minecraft/equipment/<asset>.json`) of the item in `slot`,
  /// with the item's appearance; nil for an empty slot or an item that is not worn.
  func equipment(_ slot: String) -> (asset: String, appearance: RenderEntity.ItemAppearance?)? {
    guard let item = entity.equipment[slot] else { return nil }
    let name = item.replacingOccurrences(of: "minecraft:", with: "")
    let asset: String
    if name == "saddle" {
      asset = "saddle"
    } else if name == "wolf_armor" {
      asset = "armadillo_scute"
    } else if name.hasSuffix("_horse_armor") {
      let material = String(name.dropLast("_horse_armor".count))
      asset = material == "golden" ? "gold" : material
    } else if name.hasSuffix("_nautilus_armor") {
      let material = String(name.dropLast("_nautilus_armor".count))
      asset = material == "golden" ? "gold" : material
    } else if name.hasSuffix("_carpet") || name.hasSuffix("_harness") {
      asset = name
    } else {
      return nil
    }
    return (asset, entity.equipmentAppearance?[slot])
  }

  /// The layers of equipment asset `asset` for the game's layer type `layerType`
  /// (`horse_body`, `pig_saddle`, `llama_body`...), drawn on `model`.
  func equipmentLayers(
    _ asset: String, appearance: RenderEntity.ItemAppearance?, layerType: String,
    model: MobModel, order: Int = 0
  ) throws -> [MobDrawing.Layer] {
    try HumanoidEquipmentLayers.layers(
      asset: asset, layerType: layerType, appearance: appearance, assets: assets
    ).map { layer in
      MobDrawing.Layer(
        model: model, texture: layer.texture, color: layer.color,
        order: order + layer.order - 1, glint: layer.glint, equipment: true)
    }
  }

  /// The dye colour of a sheep's `Color` or a collar's `CollarColor` value, by dye id.
  static let dyeNames = [
    "white", "orange", "magenta", "light_blue", "yellow", "lime", "pink", "gray",
    "light_gray", "cyan", "purple", "blue", "brown", "green", "red", "black",
  ]

  /// A packed 0xRRGGBB colour as the renderer's colour multiplier.
  static func color(_ packed: Int) -> SIMD3<Float> {
    SIMD3(Float((packed >> 16) & 255), Float((packed >> 8) & 255), Float(packed & 255)) / 255
  }
}

/// Mobs: every Minecraft 26.4.1 mob type, the ones the renderer draws and the ones it does not
/// draw yet, and the drawing of a mob from its model.
enum MobModels {
  /// The function drawing each mob type the renderer draws, by type without `minecraft:`.
  static let drawings: [String: (MobContext) throws -> MobDrawing] = FarmMobs.drawings
    .merging(HumanoidMobs.drawings) { first, _ in first }
    .merging(AnimalMobs.drawings) { first, _ in first }
    .merging(MonsterMobs.drawings) { first, _ in first }

  /// The 26.4.1 mob types that have no model yet. They are left out of pictures and named among
  /// the unsupported things. Each group of models removes its types from this list.
  static let notYetModelled: [String] = []

  /// The 26.4.1 mob types in the game's monster category (`MobCategory.MONSTER`), drawn or not.
  static let monsters: Set<String> = [
    "blaze", "bogged", "breeze", "camel_husk", "cave_spider", "creaking", "creeper", "drowned",
    "elder_guardian", "ender_dragon", "enderman", "endermite", "evoker", "frostbite", "ghast",
    "giant", "guardian", "hoglin", "husk", "illusioner", "magma_cube", "parched", "phantom", "piglin",
    "piglin_brute", "pillager", "ravager", "shulker", "silverfish", "skeleton", "slime",
    "spider", "stray", "sulfur_cube", "vex", "vindicator", "warden", "witch", "wither",
    "wither_skeleton", "zoglin", "zombie", "zombie_horse", "zombie_nautilus", "zombie_villager",
    "zombified_piglin",
  ]

  /// Every mob type drawn, sorted.
  static let types: [String] = drawings.keys.sorted()
  /// The drawn mob types in the monster category, and the other drawn mob types.
  static let hostile: [String] = types.filter(monsters.contains)
  static let passive: [String] = types.filter { !monsters.contains($0) }

  /// What a picture names for an entity whose type is a mob without a model yet; nil for any
  /// other entity.
  static func unsupportedName(_ entity: RenderEntity) -> String? {
    let type = entity.type.replacingOccurrences(of: "minecraft:", with: "")
    return notYetModelledSet.contains(type) ? entity.type + ": no model yet" : nil
  }
  private static let notYetModelledSet = Set(notYetModelled)

  /// The quads of a mob whose type is in `drawings`, in world coordinates: its model posed
  /// standing at its position, turned to its body's yaw. Items and blocks it could not draw are
  /// added to `omitted`.
  static func quads(
    _ entity: RenderEntity, data: SNBTValue, assets: VanillaAssets, omitted: inout Set<String>
  ) throws -> [BakedBlockQuad] {
    let context = MobContext(entity: entity, data: data, assets: assets)
    guard let draw = drawings[context.type] else { return [] }
    let drawing = try draw(context)
    omitted.formUnion(context.omitted.names)
    var result: [BakedBlockQuad] = []
    for layer in drawing.layers
    where layer.equipment || layer.showsWhenInvisible || !context.invisible {
      _ = try assets.texture(layer.texture)
      for var quad in layer.model.quads(texture: layer.texture, pose: drawing.pose) {
        quad.color = layer.color
        quad.renderingOrder = layer.order
        quad.translucent = layer.translucent
        quad.glint = layer.glint
        // The game's entity glint, as on a player's armour.
        if layer.glint { quad.glintScale = 0.16 }
        quad.emissive = layer.emissive
        quad.opacity = layer.opacity
        // Equipment and translucent layers are drawn without culling, as their render types.
        quad.doubleSided = layer.equipment || layer.translucent
        result.append(quad)
      }
    }
    if !context.invisible { result += drawing.extra }
    result += drawing.held
    // LivingEntityRenderer: the body's yaw, then scale(-1, -1, 1) and 1.501 blocks down.
    let turn = simd_quatf(angle: -entity.bodyYaw * .pi / 180, axis: [0, 1, 0])
    return result.transformed {
      turn.act(SIMD3($0.x, 24.016 - $0.y, -$0.z) / 16) + entity.position
    }
  }
}
