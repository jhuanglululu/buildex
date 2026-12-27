import CoreGraphics
import Foundation
import simd

/// Villagers, illagers, zombies, skeletons, piglins and the other mobs of human shape, adult and
/// baby, from the 26.3 renderers (`VillagerRenderer`, `ZombieRenderer` and the rest) and the
/// `setupAnim` of their models for a mob standing still and not attacking, with the armour,
/// held items and worn heads their layers draw.
enum HumanoidMobs {
  static let drawings: [String: (MobContext) throws -> MobDrawing] = [
    "villager": villager, "wandering_trader": wanderingTrader, "zombie_villager": zombieVillager,
    "zombie": zombie, "husk": zombie, "drowned": zombie, "frostbite": zombie, "giant": giant,
    "skeleton": skeleton,
    "stray": skeleton, "bogged": skeleton, "parched": skeleton, "wither_skeleton": skeleton,
    "witch": witch, "evoker": illager, "vindicator": illager, "pillager": illager,
    "illusioner": illager, "ravager": ravager, "vex": vex, "allay": allay, "piglin": piglin,
    "piglin_brute": piglin, "zombified_piglin": piglin, "enderman": enderman,
  ]

  /// The game's `HumanoidModel.ArmPose` of an arm, the ones a mob standing still can have.
  enum ArmPose {
    case empty, item, spear, crossbowHold

    var twoHanded: Bool { self == .crossbowHold }
  }

  /// The items of the game's `ItemTags.SPEARS`.
  static let spears: Set<String> = [
    "wooden_spear", "stone_spear", "copper_spear", "iron_spear", "golden_spear",
    "diamond_spear", "netherite_spear",
  ]

  /// HumanoidMobRenderer.getArmPose: `spear` for an arm holding a spear, else `empty`.
  static func defaultArmPose(_ context: MobContext, right: Bool) -> ArmPose {
    spears.contains(context.item(context.handSlot(right: right)) ?? "") ? .spear : .empty
  }

  /// HumanoidModel.setupAnim for a mob standing still: the head turned by the look, the legs
  /// turned out by 0.005 radians, a rider's arms forward and legs out, then each arm by its
  /// pose (`armPose`, HumanoidMobRenderer's by default), the off hand's arm first unless the
  /// main arm's pose takes both. (The arms' idle sway, `bobModelPart`, is left out.)
  static func humanoidPose(
    _ context: MobContext, armPose: ((Bool) -> ArmPose)? = nil
  ) -> MobPose {
    var pose = MobPose()
    let head = context.look
    pose.turn["head"] = head
    var right = SIMD3<Float>.zero
    var left = SIMD3<Float>.zero
    if context.entity.riding == true {
      right.x = -.pi / 5
      left.x = -.pi / 5
      pose.turn["right_leg"] = [-1.4137167, .pi / 10, 0.07853982]
      pose.turn["left_leg"] = [-1.4137167, -.pi / 10, -0.07853982]
    } else {
      pose.turn["right_leg"] = [0, 0.005, 0.005]
      pose.turn["left_leg"] = [0, -0.005, -0.005]
    }
    let poses = (
      right: armPose?(true) ?? defaultArmPose(context, right: true),
      left: armPose?(false) ?? defaultArmPose(context, right: false)
    )
    func apply(right isRight: Bool) {
      let invert: Float = isRight ? 1 : -1
      switch isRight ? poses.right : poses.left {
      case .empty:
        if isRight { right.y = 0 } else { left.y = 0 }
      case .item:
        if isRight { right = [right.x * 0.5 - .pi / 10, 0, right.z] } else {
          left = [left.x * 0.5 - .pi / 10, 0, left.z]
        }
      case .spear:
        // SpearAnimations.thirdPersonHandUse while not using it.
        let yaw = min(max(-0.1 * invert + head.y, -.pi / 3), .pi / 3)
        let pitch = min(max(-.pi / 2 + head.x + 0.8, -2 * .pi / 3), .pi / 6)
        if isRight { right = [pitch, yaw, right.z] } else { left = [pitch, yaw, left.z] }
      case .crossbowHold:
        // AnimationUtils.animateCrossbowHold.
        let holding = SIMD2<Float>(-.pi / 2 + head.x + 0.1, -0.3 * invert + head.y)
        let shooting = SIMD2<Float>(-1.5 + head.x, 0.6 * invert + head.y)
        if isRight {
          right = [holding.x, holding.y, right.z]
          left = [shooting.x, shooting.y, left.z]
        } else {
          left = [holding.x, holding.y, left.z]
          right = [shooting.x, shooting.y, right.z]
        }
      }
    }
    let offHandRight = context.leftHanded
    let offPose = offHandRight ? poses.right : poses.left
    let first = offPose.twoHanded ? !offHandRight : offHandRight
    apply(right: first)
    if !(first ? poses.right : poses.left).twoHanded { apply(right: !first) }
    pose.turn["right_arm"] = right
    pose.turn["left_arm"] = left
    return pose
  }

  /// AnimationUtils.animateZombieArms for a zombie that is not attacking: both arms held
  /// forward, slightly apart; a baby holding something in its main hand keeps them down.
  /// Nothing changes for a zombie holding a spear.
  /// `spears` false for a renderer that gives no arm a spear pose (the giant's).
  static func zombieArms(
    _ context: MobContext, pose: inout MobPose, aggressive: Bool = false, spears: Bool = true
  ) {
    guard !spears
      || (defaultArmPose(context, right: true) != .spear
        && defaultArmPose(context, right: false) != .spear)
    else { return }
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
      // Only names of the game's form, which can name no other file than a villager texture.
      func key(_ name: String) -> String? {
        guard let value = data?[name]?.text?.replacingOccurrences(of: "minecraft:", with: ""),
          !value.isEmpty, value.utf8.count <= 64,
          value.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" })
        else { return nil }
        return value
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
    drawing.held += context.headItem(
      model: model, pose: pose, scale: context.baby ? 0.85 : 1, transforms: .villager)
    drawing.held += context.crossedArmsItem(model: model, pose: pose)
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
    drawing.held += context.headItem(model: model, pose: pose)
    drawing.held += context.crossedArmsItem(model: model, pose: pose)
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
      context.baby ? .zombieVillagerBaby : .zombieVillager)
    drawing.layers += professionLayers(
      context, path: "zombie_villager", model: model,
      noHat: context.baby ? MobLayers.zombieVillagerBabyNoHat : MobLayers.zombieVillagerNoHat)
    drawing.held += context.headItem(
      model: model, pose: pose, scale: context.baby ? 0.85 : 1, transforms: .villager)
    drawing.held += context.handItems(model: model, pose: pose)
    return drawing
  }

  // MARK: Zombies and skeletons

  // ZombieRenderer, HuskRenderer, DrownedRenderer, FrostbiteRenderer and ZombieModel: a
  // zombie's arms held forward, armour, the worn head and the items in both hands; the outer
  // layer of a drowned and of an adult frostbite. (A zombie turning into a drowned or a
  // frostbite shakes, and a drowned swims; neither is drawn.)
  static func zombie(_ context: MobContext) throws -> MobDrawing {
    let baby = context.baby
    let model: MobModel
    let armor: MobArmorModels
    switch context.type {
    case "husk":
      model = baby ? MobLayers.huskBaby : MobLayers.husk
      armor = baby ? .huskBaby : .husk
    case "drowned":
      model = baby ? MobLayers.drownedBaby : MobLayers.drowned
      armor = baby ? .drownedBaby : .drowned
    case "frostbite":
      model = baby ? MobLayers.frostbiteBaby : MobLayers.frostbite
      armor = baby ? .frostbiteBaby : .frostbite
    default:
      model = baby ? MobLayers.zombieBaby : MobLayers.zombie
      armor = baby ? .zombieBaby : .zombie
    }
    var pose = humanoidPose(context)
    zombieArms(context, pose: &pose)
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture("entity/zombie/\(context.type)" + (baby ? "_baby" : "")))
      ])
    drawing.layers += try context.armorLayers(armor)
    if context.type == "drowned" {
      drawing.layers.append(
        .init(
          model: baby ? MobLayers.drownedBabyOuterLayer : MobLayers.drownedOuterLayer,
          texture: MobContext.texture(
            "entity/zombie/drowned_outer_layer" + (baby ? "_baby" : "")), order: 1))
    } else if context.type == "frostbite", !baby {
      drawing.layers.append(
        .init(
          model: MobLayers.frostbiteOuterLayer,
          texture: MobContext.texture("entity/zombie/frostbite_outer_layer"), order: 1))
    }
    drawing.held += context.headItem(model: model, pose: pose, scale: baby ? 0.75 : 1)
    drawing.held += context.handItems(model: model, pose: pose)
    return drawing
  }

  // GiantMobRenderer and GiantZombieModel: the zombie six times its size, with a zombie's
  // arms, the items in both hands and armour; no worn head.
  static func giant(_ context: MobContext) throws -> MobDrawing {
    let model = MobLayers.giant
    var pose = humanoidPose(context) { _ in .empty }
    zombieArms(context, pose: &pose, spears: false)
    var drawing = MobDrawing(
      pose: pose,
      layers: [.init(model: model, texture: MobContext.texture("entity/zombie/zombie"))])
    drawing.layers += try context.armorLayers(.giant)
    drawing.held += context.handItems(model: model, pose: pose)
    return drawing
  }

  // SkeletonRenderer, StrayRenderer, BoggedRenderer, ParchedRenderer, WitherSkeletonRenderer
  // and SkeletonModel: arms down (a bow is drawn in the archery pose only while it attacks),
  // the stray's and bogged's clothes, the bogged's mushrooms unless `sheared`, armour, the
  // worn head and the items in both hands. Skeletons have no babies.
  static func skeleton(_ context: MobContext) throws -> MobDrawing {
    let model: MobModel
    let armor: MobArmorModels
    var clothes: (model: MobModel, texture: String)?
    switch context.type {
    case "stray":
      model = MobLayers.stray
      armor = .stray
      clothes = (MobLayers.strayOuterLayer, "stray_overlay")
    case "bogged":
      model = MobLayers.bogged
      armor = .bogged
      clothes = (MobLayers.boggedOuterLayer, "bogged_overlay")
    case "parched":
      model = MobLayers.parched
      armor = .parched
    case "wither_skeleton":
      model = MobLayers.witherSkeleton
      armor = .witherSkeleton
    default:
      model = MobLayers.skeleton
      armor = .skeleton
    }
    var pose = humanoidPose(context)
    if context.data["sheared"]?.flag == true { pose.hidden.insert("mushrooms") }
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(model: model, texture: MobContext.texture("entity/skeleton/\(context.type)"))
      ])
    drawing.layers += try context.armorLayers(armor)
    if let clothes {
      drawing.layers.append(
        .init(
          model: clothes.model, texture: MobContext.texture("entity/skeleton/\(clothes.texture)"),
          order: 1))
    }
    drawing.held += context.headItem(model: model, pose: pose)
    drawing.held += skeletonHandItems(context, model: model, pose: pose)
    return drawing
  }

  /// ItemInHandLayer with SkeletonModel's `translateToHand`, which moves each arm's pivot one
  /// pixel outward (the arms are thinner than a zombie's) while it places the item.
  static func skeletonHandItems(_ context: MobContext, model: MobModel, pose: MobPose)
    -> [BakedBlockQuad]
  {
    var result: [BakedBlockQuad] = []
    for (right, part) in [(true, "right_arm"), (false, "left_arm")] {
      var moved = pose
      moved.at[part] = (pose.at[part] ?? model.part(part)?.at ?? .zero) + [right ? 1 : -1, 0, 0]
      var stack = MobPoseStack()
      stack.enter(model, part: part, pose: moved)
      result += context.handItem(right: right, at: stack)
    }
    return result
  }

  // MARK: Illagers and their allies

  // WitchRenderer, WitchModel and WitchItemLayer: the villager's shape with the witch's hat;
  // a potion in the main hand held at the nose, which then tilts up, any other item over the
  // crossed arms. (The nose's idle wobble is left out.)
  static func witch(_ context: MobContext) throws -> MobDrawing {
    let model = MobLayers.witch
    var pose = MobPose()
    pose.turn["head"] = context.look
    if context.item("HAND") != nil {
      pose.at["nose"] = [0, 1, -1.5]
      pose.turn["nose"] = [-0.9, 0, 0]
    }
    var drawing = MobDrawing(
      pose: pose,
      layers: [.init(model: model, texture: MobContext.texture("entity/witch/witch"))])
    if context.item("HAND") == "potion" {
      var stack = MobPoseStack()
      stack.enter(model, part: "nose", pose: pose)
      stack.translate(0.0625, 0.25, 0)
      stack.rotate([0, 0, 1], degrees: 180)
      stack.rotate([1, 0, 0], degrees: 140)
      stack.rotate([0, 0, 1], degrees: 10)
      stack.rotate([1, 0, 0], degrees: 180)
      drawing.held += context.itemQuads("HAND", display: "ground", at: stack)
    } else {
      drawing.held += context.crossedArmsItem(model: model, pose: pose)
    }
    return drawing
  }

  // EvokerRenderer, VindicatorRenderer, PillagerRenderer, IllusionerRenderer and IllagerModel:
  // arms crossed, except a pillager's, which holds a crossbow (in either hand) up to aim with
  // both arms and otherwise lets its arms hang; the worn head. Only the pillager draws its
  // held items: the others show theirs only while attacking or casting. The illusioner wears
  // its hood and is drawn even when invisible (the game then draws copies of it around it,
  // at offsets the record does not hold).
  static func illager(_ context: MobContext) throws -> MobDrawing {
    let model: MobModel
    switch context.type {
    case "evoker": model = MobLayers.evoker
    case "vindicator": model = MobLayers.vindicator
    case "pillager": model = MobLayers.pillager
    default: model = MobLayers.illusioner
    }
    let pillager = context.type == "pillager"
    let crossbow = pillager && (context.item("HAND") == "crossbow" || context.item("OFF_HAND") == "crossbow")
    let crossed = !pillager
    var pose = MobPose()
    let head = context.look
    pose.turn["head"] = head
    if context.entity.riding == true {
      pose.turn["right_arm"] = [-.pi / 5, 0, 0]
      pose.turn["left_arm"] = [-.pi / 5, 0, 0]
      pose.turn["right_leg"] = [-1.4137167, .pi / 10, 0.07853982]
      pose.turn["left_leg"] = [-1.4137167, -.pi / 10, -0.07853982]
    }
    if crossbow {
      // AnimationUtils.animateCrossbowHold, always with the crossbow in the right arm.
      pose.turn["right_arm"] = [-.pi / 2 + head.x + 0.1, -0.3 + head.y, 0]
      pose.turn["left_arm"] = [-1.5 + head.x, 0.6 + head.y, 0]
    }
    pose.hidden = crossed ? ["left_arm", "right_arm"] : ["arms"]
    if context.type != "illusioner" { pose.hidden.insert("hat") }
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model, texture: MobContext.texture("entity/illager/\(context.type)"),
          showsWhenInvisible: context.type == "illusioner")
      ])
    drawing.held += context.headItem(model: model, pose: pose)
    if pillager { drawing.held += context.handItems(model: model, pose: pose) }
    return drawing
  }

  // RavagerRenderer and RavagerModel: the neck at rest, the mouth slightly open, the head
  // turned by the look. (Attacks, roars and stuns are not drawn.)
  static func ravager(_ context: MobContext) throws -> MobDrawing {
    var pose = MobPose()
    pose.turn["head"] = context.look
    pose.turn["mouth"] = [.pi * 0.01, 0, 0]
    return MobDrawing(
      pose: pose,
      layers: [
        .init(model: MobLayers.ravager, texture: MobContext.texture("entity/illager/ravager"))
      ])
  }

  // VexRenderer and VexModel: translucent and lit as by a light of level 15, the body leaning
  // forward, arms out, wings spread at their middle position, the items of both hands at the
  // hands. (A charging vex's texture and arms are not drawn: the record has no charging state.)
  static func vex(_ context: MobContext) throws -> MobDrawing {
    let model = MobLayers.vex
    var pose = MobPose()
    pose.turn["head"] = context.look
    pose.turn["body"] = [.pi / 20, 0, 0]
    pose.turn["right_arm"] = [0, 0, .pi / 5]
    pose.turn["left_arm"] = [0, 0, -.pi / 5]
    pose.turn["left_wing"] = [0.47123888, 1.0995574, -0.47123888]
    pose.turn["right_wing"] = [0.47123888, -1.0995574, 0.47123888]
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model, texture: MobContext.texture("entity/illager/vex"), translucent: true,
          emissive: true)
      ])
    // VexModel.translateToHand: the arm, then smaller and moved to the hand.
    for (right, part) in [(true, "right_arm"), (false, "left_arm")] {
      var stack = MobPoseStack()
      stack.enter(model, part: part, pose: pose)
      stack.scale(0.55, 0.55, 0.55)
      stack.translate(right ? 0.046875 : -0.046875, -0.15625, 0.078125)
      drawing.held += context.handItem(right: right, at: stack)
    }
    return drawing
  }

  // AllayRenderer and AllayModel: translucent and lit as by a light of level 15, hovering
  // still with wings spread; holding an item, both arms reach forward and the item is held in
  // front of the body. (The idle bob and wing flaps are left out at their middle position.)
  static func allay(_ context: MobContext) throws -> MobDrawing {
    let model = MobLayers.allay
    let holding: Float = context.item("HAND") != nil ? 1 : 0
    let armPitch = holding * -.pi / 3
    var pose = MobPose()
    pose.turn["head"] = context.look
    pose.turn["right_wing"] = [0.43633232, -.pi / 4, 0]
    pose.turn["left_wing"] = [0.43633232, .pi / 4, 0]
    pose.turn["right_arm"] = [armPitch, 0.27925268 * holding, 0.43633232]
    pose.turn["left_arm"] = [armPitch, -0.27925268 * holding, -0.43633232]
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model, texture: MobContext.texture("entity/allay/allay"), translucent: true,
          emissive: true)
      ])
    // AllayModel.translateToHand: in front of the body whichever the arm.
    for right in [true, false] {
      var stack = MobPoseStack()
      stack.enter(model, part: "body", pose: pose)
      stack.translate(0, 0.0625, 0.1875)
      stack.rotate([1, 0, 0], armPitch)
      stack.scale(0.7, 0.7, 0.7)
      stack.translate(0.0625, 0, 0)
      drawing.held += context.handItem(right: right, at: stack)
    }
    return drawing
  }

  // MARK: Piglins and endermen

  /// The items of the game's `ItemTags.PIGLIN_LOVED` (with `gold_ores`), from the 26.3 jar.
  static let piglinLoved: Set<String> = [
    "gold_ore", "nether_gold_ore", "deepslate_gold_ore", "gold_block", "gilded_blackstone",
    "light_weighted_pressure_plate", "gold_ingot", "bell", "clock", "golden_carrot",
    "glistering_melon_slice", "golden_apple", "enchanted_golden_apple", "golden_helmet",
    "golden_chestplate", "golden_leggings", "golden_boots", "golden_horse_armor",
    "golden_nautilus_armor", "golden_sword", "golden_spear", "golden_pickaxe", "golden_shovel",
    "golden_axe", "golden_hoe", "raw_gold", "raw_gold_block", "golden_dandelion",
  ]

  // PiglinRenderer, ZombifiedPiglinRenderer and their models: translucent textures, the ears
  // spread (30° on adults, 5° on babies, without their twitching), armour, the worn head and
  // the items in both hands. A piglin with gold in its off hand admires it (head down, that
  // arm raised) and one with a charged crossbow aims it; a zombified piglin holds its arms
  // forward as a zombie. Piglin brutes have no babies. (Dancing piglins and piglins turning
  // into zombified ones are not drawn.)
  static func piglin(_ context: MobContext) throws -> MobDrawing {
    let zombified = context.type == "zombified_piglin"
    let baby = context.baby && context.type != "piglin_brute"
    let model: MobModel
    let armor: MobArmorModels
    switch (context.type, baby) {
    case ("zombified_piglin", true):
      model = MobLayers.zombifiedPiglinBaby
      armor = .zombifiedPiglinBaby
    case ("zombified_piglin", false):
      model = MobLayers.zombifiedPiglin
      armor = .zombifiedPiglin
    case ("piglin_brute", _):
      model = MobLayers.piglinBrute
      armor = .piglinBrute
    case (_, true):
      model = MobLayers.piglinBaby
      armor = .piglinBaby
    default:
      model = MobLayers.piglin
      armor = .piglin
    }
    var pose = humanoidPose(context)
    let ear: Float = (baby ? 5 : 30) * .pi / 180
    pose.turn["right_ear"] = [0, 0, ear]
    pose.turn["left_ear"] = [0, 0, -ear]
    if zombified {
      zombieArms(context, pose: &pose)
    } else if context.type == "piglin" {
      // Piglin.getArmPose and PiglinModel.setupAnim.
      let offHand = context.leftHanded ? "right_arm" : "left_arm"
      let mainHand = context.leftHanded ? "left_arm" : "right_arm"
      if piglinLoved.contains(context.item("OFF_HAND") ?? "") {
        pose.turn["head"] = [0.5, 0, 0]
        pose.turn[offHand] = [-0.9, context.leftHanded ? -0.5 : 0.5, 0]
      } else if let slot = ["HAND", "OFF_HAND"].first(where: { context.item($0) == "crossbow" }),
        let charge = context.entity.equipmentAppearance?[slot]?.chargeType, charge != "none"
      {
        let head = context.look
        let invert: Float = context.leftHanded ? -1 : 1
        pose.turn[mainHand] = [-.pi / 2 + head.x + 0.1, -0.3 * invert + head.y, 0]
        pose.turn[offHand] = [-1.5 + head.x, 0.6 * invert + head.y, 0]
      }
    }
    let name = context.type == "piglin_brute" ? "piglin_brute" : context.type
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture("entity/piglin/\(name)" + (baby ? "_baby" : "")),
          translucent: true)
      ])
    drawing.layers += try context.armorLayers(armor)
    drawing.held += context.headItem(
      model: model, pose: pose, scale: baby ? 0.9 : 1, transforms: .piglin)
    drawing.held += context.handItems(model: model, pose: pose)
    return drawing
  }

  /// An item model's tint source as a colour: the `minecraft:grass` type from the grass
  /// colormap at its temperature and downfall (GrassColor.get), any other as items tint.
  static func carriedTint(_ source: [String: Any], assets: VanillaAssets) -> SIMD3<Float> {
    guard source["type"] as? String == "minecraft:grass" else {
      return ItemModelSelection.tint(source, appearance: nil)
    }
    func unit(_ key: String) -> Float {
      let value = (source[key] as? NSNumber)?.floatValue ?? 0.5
      return value.isNaN ? 0.5 : min(max(value, 0), 1)
    }
    let temperature = unit("temperature")
    let downfall = unit("downfall") * temperature
    var bytes = [UInt8](repeating: 255, count: 4)
    guard let texture = try? assets.texture("minecraft:colormap/grass"),
      let pixel = texture.image.cropping(
        to: CGRect(
          x: Int((1 - temperature) * 255), y: Int((1 - downfall) * 255), width: 1, height: 1))
    else { return SIMD3(repeating: 1) }
    bytes.withUnsafeMutableBytes { data in
      CGContext(
        data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
        .draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return SIMD3(Float(bytes[0]), Float(bytes[1]), Float(bytes[2])) / 255
  }

  // EndermanRenderer, EndermanModel, EnderEyesLayer and CarriedBlockLayer: limbs turned half
  // as far as a humanoid's and at most 0.4 radians, the eyes full bright (shown even when it
  // is invisible), and the `carriedBlockState` block held in front with both arms forward. (A
  // screaming enderman's open mouth and shaking are not drawn: the record has no such state.)
  static func enderman(_ context: MobContext) throws -> MobDrawing {
    let model = MobLayers.enderman
    var pose = humanoidPose(context) { _ in .empty }
    for part in ["right_arm", "left_arm", "right_leg", "left_leg"] {
      if var turn = pose.turn[part] {
        turn.x = min(max(turn.x * 0.5, -0.4), 0.4)
        pose.turn[part] = turn
      }
    }
    let block = ItemEntityModel.blockState(context.data["carriedBlockState"])
    if block != nil {
      pose.turn["right_arm"] = [-0.5, pose.turn["right_arm"]?.y ?? 0, 0.05]
      pose.turn["left_arm"] = [-0.5, pose.turn["left_arm"]?.y ?? 0, -0.05]
    }
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(model: model, texture: MobContext.texture("entity/enderman/enderman")),
        .init(
          model: model, texture: MobContext.texture("entity/enderman/enderman_eyes"), order: 1,
          emissive: true, showsWhenInvisible: true),
      ])
    if let block {
      var stack = MobPoseStack()
      stack.translate(0, 0.6875, -0.75)
      stack.rotate([1, 0, 0], degrees: 20)
      stack.rotate([0, 1, 0], degrees: 45)
      stack.translate(0.25, 0.1875, 0.25)
      stack.scale(-0.5, -0.5, 0.5)
      stack.rotate([0, 1, 0], degrees: 90)
      // A block the assets do not have is left out and named.
      var quads = context.drawn(block) { try ItemEntityModel.block(block, assets: context.assets) }
      // Out of the world the game tints a block with its colours' defaults (a grass block's
      // grass colour at temperature 0.5 and downfall 1), which its item's tints also give.
      let id = String(block.prefix { $0 != "[" })
      if let data = try? Data(contentsOf: context.assets.url(id, category: "items", suffix: "json")),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let tints = (json["model"] as? [String: Any])?["tints"] as? [[String: Any]]
      {
        for i in quads.indices where quads[i].tinted {
          let index = quads[i].tintIndex ?? 0
          if index >= 0, index < tints.count {
            quads[i].color = carriedTint(tints[index], assets: context.assets)
          }
        }
      }
      drawing.held += stack.place(quads)
    }
    return drawing
  }
}

extension MobArmorModels {
  static let piglin = MobArmorModels(
    head: MobLayers.piglinArmorHead, chest: MobLayers.piglinArmorChest,
    legs: MobLayers.piglinArmorLegs, feet: MobLayers.piglinArmorFeet)
  static let piglinBaby = MobArmorModels(
    head: MobLayers.piglinBabyArmorHead, chest: MobLayers.piglinBabyArmorChest,
    legs: MobLayers.piglinBabyArmorLegs, feet: MobLayers.piglinBabyArmorFeet)
  static let piglinBrute = MobArmorModels(
    head: MobLayers.piglinBruteArmorHead, chest: MobLayers.piglinBruteArmorChest,
    legs: MobLayers.piglinBruteArmorLegs, feet: MobLayers.piglinBruteArmorFeet)
  static let zombifiedPiglin = MobArmorModels(
    head: MobLayers.zombifiedPiglinArmorHead, chest: MobLayers.zombifiedPiglinArmorChest,
    legs: MobLayers.zombifiedPiglinArmorLegs, feet: MobLayers.zombifiedPiglinArmorFeet)
  static let zombifiedPiglinBaby = MobArmorModels(
    head: MobLayers.zombifiedPiglinBabyArmorHead,
    chest: MobLayers.zombifiedPiglinBabyArmorChest,
    legs: MobLayers.zombifiedPiglinBabyArmorLegs, feet: MobLayers.zombifiedPiglinBabyArmorFeet)
  static let zombieVillager = MobArmorModels(
    head: MobLayers.zombieVillagerArmorHead, chest: MobLayers.zombieVillagerArmorChest,
    legs: MobLayers.zombieVillagerArmorLegs, feet: MobLayers.zombieVillagerArmorFeet)
  static let zombieVillagerBaby = MobArmorModels(
    head: MobLayers.zombieVillagerBabyArmorHead, chest: MobLayers.zombieVillagerBabyArmorChest,
    legs: MobLayers.zombieVillagerBabyArmorLegs, feet: MobLayers.zombieVillagerBabyArmorFeet)
  static let zombie = MobArmorModels(
    head: MobLayers.zombieArmorHead, chest: MobLayers.zombieArmorChest,
    legs: MobLayers.zombieArmorLegs, feet: MobLayers.zombieArmorFeet)
  static let zombieBaby = MobArmorModels(
    head: MobLayers.zombieBabyArmorHead, chest: MobLayers.zombieBabyArmorChest,
    legs: MobLayers.zombieBabyArmorLegs, feet: MobLayers.zombieBabyArmorFeet)
  static let husk = MobArmorModels(
    head: MobLayers.huskArmorHead, chest: MobLayers.huskArmorChest,
    legs: MobLayers.huskArmorLegs, feet: MobLayers.huskArmorFeet)
  static let huskBaby = MobArmorModels(
    head: MobLayers.huskBabyArmorHead, chest: MobLayers.huskBabyArmorChest,
    legs: MobLayers.huskBabyArmorLegs, feet: MobLayers.huskBabyArmorFeet)
  static let drowned = MobArmorModels(
    head: MobLayers.drownedArmorHead, chest: MobLayers.drownedArmorChest,
    legs: MobLayers.drownedArmorLegs, feet: MobLayers.drownedArmorFeet)
  static let drownedBaby = MobArmorModels(
    head: MobLayers.drownedBabyArmorHead, chest: MobLayers.drownedBabyArmorChest,
    legs: MobLayers.drownedBabyArmorLegs, feet: MobLayers.drownedBabyArmorFeet)
  static let frostbite = MobArmorModels(
    head: MobLayers.frostbiteArmorHead, chest: MobLayers.frostbiteArmorChest,
    legs: MobLayers.frostbiteArmorLegs, feet: MobLayers.frostbiteArmorFeet)
  static let frostbiteBaby = MobArmorModels(
    head: MobLayers.frostbiteBabyArmorHead, chest: MobLayers.frostbiteBabyArmorChest,
    legs: MobLayers.frostbiteBabyArmorLegs, feet: MobLayers.frostbiteBabyArmorFeet)
  static let giant = MobArmorModels(
    head: MobLayers.giantArmorHead, chest: MobLayers.giantArmorChest,
    legs: MobLayers.giantArmorLegs, feet: MobLayers.giantArmorFeet)
  static let skeleton = MobArmorModels(
    head: MobLayers.skeletonArmorHead, chest: MobLayers.skeletonArmorChest,
    legs: MobLayers.skeletonArmorLegs, feet: MobLayers.skeletonArmorFeet)
  static let stray = MobArmorModels(
    head: MobLayers.strayArmorHead, chest: MobLayers.strayArmorChest,
    legs: MobLayers.strayArmorLegs, feet: MobLayers.strayArmorFeet)
  static let bogged = MobArmorModels(
    head: MobLayers.boggedArmorHead, chest: MobLayers.boggedArmorChest,
    legs: MobLayers.boggedArmorLegs, feet: MobLayers.boggedArmorFeet)
  static let parched = MobArmorModels(
    head: MobLayers.parchedArmorHead, chest: MobLayers.parchedArmorChest,
    legs: MobLayers.parchedArmorLegs, feet: MobLayers.parchedArmorFeet)
  static let witherSkeleton = MobArmorModels(
    head: MobLayers.witherSkeletonArmorHead, chest: MobLayers.witherSkeletonArmorChest,
    legs: MobLayers.witherSkeletonArmorLegs, feet: MobLayers.witherSkeletonArmorFeet)
}
