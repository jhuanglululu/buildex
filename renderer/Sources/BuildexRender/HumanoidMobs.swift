import Foundation
import simd

/// Villagers, illagers, zombies, skeletons, piglins and the other mobs of human shape, adult and
/// baby, from the 26.3 renderers (`VillagerRenderer`, `ZombieRenderer` and the rest) and the
/// `setupAnim` of their models for a mob standing still and not attacking, with the armour,
/// held items and worn heads their layers draw.
enum HumanoidMobs {
  static let drawings: [String: (MobContext) throws -> MobDrawing] = [
    "villager": villager, "wandering_trader": wanderingTrader, "zombie_villager": zombieVillager,
  ]

  /// HumanoidModel.setupAnim for a mob standing still: the head turned by the look, the legs
  /// turned out by 0.005 radians. (The arms' idle sway, `bobModelPart`, is left out.)
  static func humanoidPose(_ context: MobContext) -> MobPose {
    var pose = MobPose()
    pose.turn["head"] = context.look
    pose.turn["right_leg"] = [0, 0.005, 0.005]
    pose.turn["left_leg"] = [0, -0.005, -0.005]
    return pose
  }

  /// AnimationUtils.animateZombieArms for a zombie that is not attacking: both arms held
  /// forward, slightly apart; a baby holding something in its main hand keeps them down.
  static func zombieArms(_ context: MobContext, pose: inout MobPose, aggressive: Bool = false) {
    let raise = !context.baby || context.item("HAND") == nil
    let drop: Float = raise ? -.pi / (aggressive ? 1.5 : 2.25) : 0
    pose.turn["right_arm"] = [drop, raise ? -0.1 : 0.1, 0]
    pose.turn["left_arm"] = [drop, raise ? 0.1 : -0.1, 0]
  }

  // MARK: Villagers

  /// The `VillagerData` of a villager or zombie villager: its type, profession and level, the
  /// game's defaults (plains, none, 1) for what is missing.
  struct VillagerLook {
    var type = "plains"
    var profession = "none"
    var level = 1

    init(_ context: MobContext) {
      let data = context.data["VillagerData"]
      func key(_ name: String) -> String? {
        data?[name]?.text.map { $0.replacingOccurrences(of: "minecraft:", with: "") }
      }
      type = key("type") ?? type
      profession = key("profession") ?? profession
      level = MobContext.whole(data?["level"]?.number, in: 1...5) ?? level
    }
  }

  /// The `hat` of a villager texture's metadata (`<texture>.png.mcmeta`): `full`, `partial`
  /// or `none` when the texture has none.
  private static func hat(_ texture: String, assets: VanillaAssets) -> String {
    let path = texture.replacingOccurrences(of: "minecraft:", with: "")
    let file = assets.root.appendingPathComponent("assets/minecraft/textures/\(path).png.mcmeta")
    guard let data = try? Data(contentsOf: file),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let hat = (json["villager"] as? [String: Any])?["hat"] as? String
    else { return "none" }
    return hat
  }

  /// Whether the assets hold texture `texture` (a full texture name).
  private static func exists(_ texture: String, assets: VanillaAssets) -> Bool {
    let path = texture.replacingOccurrences(of: "minecraft:", with: "")
    return FileManager.default.fileExists(
      atPath: assets.root.appendingPathComponent("assets/minecraft/textures/\(path).png").path)
  }

  /// VillagerProfessionLayer: over the base texture, the type's texture (the biome clothes; on
  /// the hatless model when the profession's hat hides the type's), then on adults with a
  /// profession its texture and, except for nitwits, the badge of its level (stone, iron,
  /// gold, emerald, diamond). `path` is the texture folder, `villager` or `zombie_villager`.
  private static func professionLayers(
    _ context: MobContext, path: String, model: MobModel, noHat: MobModel
  ) -> [MobDrawing.Layer] {
    let look = VillagerLook(context)
    func texture(_ folder: String, _ key: String) -> String {
      MobContext.texture("entity/\(path)/\(folder)/\(key)")
    }
    // A type or profession the assets do not have is drawn as the game's default.
    let type = exists(texture("type", look.type), assets: context.assets) ? look.type : "plains"
    let profession =
      exists(texture("profession", look.profession), assets: context.assets)
      ? look.profession : "none"
    let typeHat = hat(texture("type", type), assets: context.assets)
    let professionHat = hat(texture("profession", profession), assets: context.assets)
    let typeHatVisible = professionHat == "none" || (professionHat == "partial" && typeHat != "full")
    var layers: [MobDrawing.Layer] = [
      .init(
        model: typeHatVisible ? model : noHat,
        texture: texture(context.baby ? "baby" : "type", type), order: 1)
    ]
    if profession != "none", !context.baby {
      layers.append(.init(model: model, texture: texture("profession", profession), order: 2))
      if profession != "nitwit" {
        let levels = ["stone", "iron", "gold", "emerald", "diamond"]
        layers.append(
          .init(
            model: model, texture: texture("profession_level", levels[min(max(look.level, 1), 5) - 1]),
            order: 3))
      }
    }
    return layers
  }

  // VillagerRenderer and VillagerModel: the base texture, the profession layers, the worn head
  // and the main hand's item held over the crossed arms. (An unhappy villager's shaking head
  // is not drawn: the record has no unhappy counter.)
  static func villager(_ context: MobContext) throws -> MobDrawing {
    let model = context.baby ? MobLayers.villagerBaby : MobLayers.villager
    var pose = MobPose()
    pose.turn["head"] = context.look
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture(
            "entity/villager/villager" + (context.baby ? "_baby" : "")))
      ])
    drawing.layers += professionLayers(
      context, path: "villager", model: model,
      noHat: context.baby ? MobLayers.villagerBabyNoHat : MobLayers.villagerNoHat)
    drawing.held += try context.headItem(model: model, pose: pose, transforms: .villager)
    drawing.held += try context.crossedArmsItem(model: model, pose: pose)
    return drawing
  }

  // WanderingTraderRenderer: the villager model with its own texture, the worn head and the
  // main hand's item over the crossed arms. It has no baby model.
  static func wanderingTrader(_ context: MobContext) throws -> MobDrawing {
    let model = MobLayers.wanderingTrader
    var pose = MobPose()
    pose.turn["head"] = context.look
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model, texture: MobContext.texture("entity/wandering_trader/wandering_trader"))
      ])
    drawing.held += try context.headItem(model: model, pose: pose)
    drawing.held += try context.crossedArmsItem(model: model, pose: pose)
    return drawing
  }

  // ZombieVillagerRenderer and ZombieVillagerModel: a zombie's arms, the zombie villager's
  // profession layers, armour, the worn head and the items in both hands. (A zombie villager
  // being cured shakes; that is not drawn.)
  static func zombieVillager(_ context: MobContext) throws -> MobDrawing {
    let model = context.baby ? MobLayers.zombieVillagerBaby : MobLayers.zombieVillager
    var pose = humanoidPose(context)
    zombieArms(context, pose: &pose)
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture(
            "entity/zombie_villager/zombie_villager" + (context.baby ? "_baby" : "")))
      ])
    drawing.layers += try context.armorLayers(
      context.baby
        ? MobArmorModels(
          head: MobLayers.zombieVillagerBabyArmorHead, chest: MobLayers.zombieVillagerBabyArmorChest,
          legs: MobLayers.zombieVillagerBabyArmorLegs, feet: MobLayers.zombieVillagerBabyArmorFeet)
        : MobArmorModels(
          head: MobLayers.zombieVillagerArmorHead, chest: MobLayers.zombieVillagerArmorChest,
          legs: MobLayers.zombieVillagerArmorLegs, feet: MobLayers.zombieVillagerArmorFeet))
    drawing.layers += professionLayers(
      context, path: "zombie_villager", model: model,
      noHat: context.baby ? MobLayers.zombieVillagerBabyNoHat : MobLayers.zombieVillagerNoHat)
    drawing.held += try context.headItem(model: model, pose: pose, transforms: .villager)
    drawing.held += try context.handItems(model: model, pose: pose)
    return drawing
  }
}
