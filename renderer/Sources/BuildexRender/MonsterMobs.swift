import simd

/// Monsters and golems: creepers, spiders, phantoms, guardians, the creaking, the breeze, the
/// cubes, small pests, shulkers, nether mobs, golems, the warden, the wither and the ender
/// dragon, from the 26.3 renderers (`CreeperRenderer`, `SpiderRenderer` and the rest) and the
/// `setupAnim` of their models for a mob standing still.
enum MonsterMobs {
  static let drawings: [String: (MobContext) throws -> MobDrawing] = [
    "creeper": creeper, "spider": spider, "cave_spider": spider, "phantom": phantom,
    "guardian": guardian, "elder_guardian": guardian, "creaking": creaking, "breeze": breeze,
  ]

  /// The look turning the part named `part`, as most models turn their head.
  private static func headPose(_ context: MobContext, part: String = "head") -> MobPose {
    var pose = MobPose()
    pose.turn[part] = context.look
    return pose
  }

  /// `model` moved as a renderer's `scale` and `setupRotations` move a mob: shifted by `shift`
  /// pixels, then scaled by `scale` and turned by `turn` about the feet (model y 24.016, where
  /// the game's 1.501-block translation puts the origin).
  static func placed(
    _ model: MobModel, shift: SIMD3<Float> = .zero, scale: SIMD3<Float> = .one,
    turn: SIMD3<Float> = .zero
  ) -> MobModel {
    let feet = SIMD3<Float>(0, 24.016, 0)
    var placed = model
    placed.root = MobPart(
      "placement", at: feet, turn: turn, scale: scale,
      children: [MobPart("placement_shift", at: shift - feet, children: [model.root])])
    return placed
  }

  /// An eyes layer (`RenderTypes.eyes`): full bright, drawn over the body, shown on an
  /// invisible mob too.
  private static func eyes(_ model: MobModel, _ texture: String) -> MobDrawing.Layer {
    .init(
      model: model, texture: MobContext.texture(texture), order: 1, emissive: true,
      alwaysVisible: true)
  }

  // CreeperRenderer and CreeperPowerLayer: the head turned by the look; a charged creeper
  // (`powered`) wears the swirling armour layer, which the game adds to the colour below. It is
  // drawn here half blended over it, and shown on an invisible creeper too.
  static func creeper(_ context: MobContext) throws -> MobDrawing {
    var drawing = MobDrawing(
      pose: headPose(context),
      layers: [
        .init(model: MobLayers.creeper, texture: MobContext.texture("entity/creeper/creeper"))
      ])
    if context.data["powered"]?.flag == true {
      drawing.layers.append(
        .init(
          model: MobLayers.creeperArmor,
          texture: MobContext.texture("entity/creeper/creeper_armor"), order: 1,
          translucent: true, alwaysVisible: true, opacity: 0.5))
    }
    return drawing
  }

  // SpiderRenderer and CaveSpiderRenderer with SpiderEyesLayer: the head turned by the look,
  // the eyes full bright. The cave spider's layer is the spider's at 0.7 scale.
  static func spider(_ context: MobContext) throws -> MobDrawing {
    let cave = context.type == "cave_spider"
    let model = cave ? MobLayers.caveSpider : MobLayers.spider
    return MobDrawing(
      pose: headPose(context),
      layers: [
        .init(
          model: model,
          texture: MobContext.texture("entity/spider/" + (cave ? "cave_spider" : "spider"))),
        eyes(model, "entity/spider/spider_eyes"),
      ])
  }

  // PhantomRenderer and PhantomEyesLayer: 1 + 0.15 × `size` times as large, moved 1.3125
  // blocks down and 0.1875 back in the scaled space, the whole body pitched by the look; the
  // wings and tail where the flapping passes level (a quarter of its cycle).
  static func phantom(_ context: MobContext) throws -> MobDrawing {
    let size = Float(min(max(context.data["size"]?.number ?? 0, 0), 64))
    let scale = 1 + 0.15 * size
    let model = placed(
      MobLayers.phantom, shift: [0, 21, 3], scale: SIMD3(repeating: scale),
      turn: [-context.headPitch * .pi / 180, 0, 0])
    var pose = MobPose()
    for part in ["left_wing_base", "left_wing_tip", "right_wing_base", "right_wing_tip"] {
      pose.turn[part] = .zero
    }
    pose.turn["tail_base"] = .zero
    pose.turn["tail_tip"] = .zero
    return MobDrawing(
      pose: pose,
      layers: [
        .init(model: model, texture: MobContext.texture("entity/phantom/phantom")),
        eyes(model, "entity/phantom/phantom_eyes"),
      ])
  }

  // GuardianRenderer and ElderGuardianRenderer: the whole body (the model's head) turned by the
  // look, the spikes out as on a guardian that is not moving, the eye in the middle and the
  // tail straight. The elder guardian's layer is the guardian's at 2.35 scale.
  static func guardian(_ context: MobContext) throws -> MobDrawing {
    let elder = context.type == "elder_guardian"
    return MobDrawing(
      pose: headPose(context),
      layers: [
        .init(
          model: elder ? MobLayers.elderGuardian : MobLayers.guardian,
          texture: MobContext.texture(
            "entity/guardian/" + (elder ? "guardian_elder" : "guardian")))
      ])
  }

  // CreakingRenderer: the head turned by the look. Its eyes glow only while it is active (it
  // has a target), which the record does not say, so they are drawn unlit as on a creaking at
  // rest.
  static func creaking(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(
      pose: headPose(context),
      layers: [
        .init(model: MobLayers.creaking, texture: MobContext.texture("entity/creaking/creaking"))
      ])
  }

  // BreezeRenderer, BreezeWindLayer and BreezeEyesLayer: the translucent body, the translucent
  // wind below it and the full-bright eyes, at the start of the idle animation (the top and
  // middle of the wind moved half a pixel). The head does not turn. An invisible breeze still
  // shows its wind and eyes, whose layers the game draws whatever the mob's visibility.
  static func breeze(_ context: MobContext) throws -> MobDrawing {
    var pose = MobPose()
    pose.at["wind_top"] = [0.5, -6, 0]
    pose.at["wind_mid"] = [0.5, -7, -0.5]
    return MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: MobLayers.breeze, texture: MobContext.texture("entity/breeze/breeze"),
          translucent: true),
        .init(
          model: MobLayers.breezeWind, texture: MobContext.texture("entity/breeze/breeze_wind"),
          order: 1, translucent: true, alwaysVisible: true),
        .init(
          model: MobLayers.breezeEyes, texture: MobContext.texture("entity/breeze/breeze_eyes"),
          order: 1, translucent: true, emissive: true, alwaysVisible: true),
      ])
  }
}
