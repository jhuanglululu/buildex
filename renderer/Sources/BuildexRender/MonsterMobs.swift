import simd

/// Monsters and golems: creepers, spiders, phantoms, guardians, the creaking, the breeze, the
/// cubes, small pests, shulkers, nether mobs, golems, the warden, the wither and the ender
/// dragon, from the 26.3 renderers (`CreeperRenderer`, `SpiderRenderer` and the rest) and the
/// `setupAnim` of their models for a mob standing still.
enum MonsterMobs {
  static let drawings: [String: (MobContext) throws -> MobDrawing] = [
    "creeper": creeper, "spider": spider, "cave_spider": spider, "phantom": phantom,
    "guardian": guardian, "elder_guardian": guardian, "creaking": creaking, "breeze": breeze,
    "silverfish": silverfish, "endermite": endermite, "slime": slime, "magma_cube": magmaCube,
    "sulfur_cube": sulfurCube, "shulker": shulker,
    "blaze": blaze, "ghast": ghast, "happy_ghast": happyGhast, "hoglin": hoglin, "zoglin": hoglin,
    "strider": strider, "iron_golem": ironGolem, "snow_golem": snowGolem,
    "copper_golem": copperGolem, "warden": warden, "wither": wither,
    "ender_dragon": enderDragon,
  ]

  /// The look turning the part named `part`, as most models turn their head.
  private static func headPose(_ context: MobContext, part: String = "head") -> MobPose {
    var pose = MobPose()
    pose.turn[part] = context.look
    return pose
  }

  /// A whole number of the record, as the game reads an int: truncated and clamped to `range`
  /// without trapping; `fallback` when absent or not a finite number.
  static func whole(_ value: SNBTValue?, in range: ClosedRange<Int>, default fallback: Int)
    -> Int
  {
    guard let number = value?.number else { return fallback }
    let clamped = min(
      max(number.rounded(.towardZero), Float(range.lowerBound)), Float(range.upperBound))
    return Int(clamped)
  }

  static func translation(_ v: SIMD3<Float>) -> simd_float4x4 {
    var matrix = matrix_identity_float4x4
    matrix.columns.3 = SIMD4(v, 1)
    return matrix
  }

  static func scaling(_ v: SIMD3<Float>) -> simd_float4x4 {
    simd_float4x4(diagonal: SIMD4(v, 1))
  }

  static func rotation(_ angle: Float, _ axis: SIMD3<Float>) -> simd_float4x4 {
    simd_float4x4(simd_quatf(angle: angle, axis: axis))
  }

  /// The model-space transform that moves a mob as a renderer moves it beyond the usual pose:
  /// `pre` is what its `setupRotations` adds after turning the body (in the game's world
  /// orientation, y up, blocks from the feet), `post` what its `scale` adds after
  /// `scale(-1, -1, 1)` (blocks, y down). Both are written as the game's `PoseStack` calls,
  /// multiplied in order.
  static func placement(
    pre: simd_float4x4 = matrix_identity_float4x4, post: simd_float4x4 = matrix_identity_float4x4
  ) -> simd_float4x4 {
    // Model pixels to blocks below the flip: the game's translate(0, -1.501, 0), 16 to a block.
    let blocks = translation([0, -1.501, 0]) * scaling(SIMD3(repeating: 1.0 / 16))
    let flip = scaling([-1, -1, 1])
    return blocks.inverse * flip * pre * flip * post * blocks
  }

  /// `model` moved by `matrix`, a model-space transform without shear (see `placement`).
  static func placed(_ model: MobModel, _ matrix: simd_float4x4) -> MobModel {
    let columns = [matrix.columns.0, matrix.columns.1, matrix.columns.2].map {
      SIMD3($0.x, $0.y, $0.z)
    }
    let scale = SIMD3(simd_length(columns[0]), simd_length(columns[1]), simd_length(columns[2]))
    let r = simd_float3x3(columns[0] / scale.x, columns[1] / scale.y, columns[2] / scale.z)
    // The angles of r as the game's rotationZYX(z, y, x) = Rz × Ry × Rx; r[column][row].
    let turn: SIMD3<Float>
    let sinY = min(max(-r[0][2], -1), 1)
    if abs(sinY) < 0.9999 {
      turn = [atan2(r[1][2], r[2][2]), asin(sinY), atan2(r[0][1], r[0][0])]
    } else {
      turn = [atan2(-r[2][1], r[1][1]), asin(sinY), 0]
    }
    var placed = model
    placed.root = MobPart(
      "placement", at: SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z),
      turn: turn, scale: scale, children: [model.root])
    return placed
  }

  /// An eyes layer (`RenderTypes.eyes`): full bright, drawn over the body, shown on an
  /// invisible mob too.
  private static func eyes(_ model: MobModel, _ texture: String) -> MobDrawing.Layer {
    .init(
      model: model, texture: MobContext.texture(texture), order: 1, emissive: true,
      showsWhenInvisible: true)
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
          translucent: true, showsWhenInvisible: true, opacity: 0.5))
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
    let size = Float(whole(context.data["size"], in: 0...64, default: 0))
    let model = placed(
      MobLayers.phantom,
      placement(
        pre: rotation(context.headPitch * .pi / 180, [1, 0, 0]),
        post: scaling(SIMD3(repeating: 1 + 0.15 * size)) * translation([0, 1.3125, 0.1875])))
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
          order: 1, translucent: true, showsWhenInvisible: true),
        .init(
          model: MobLayers.breezeEyes, texture: MobContext.texture("entity/breeze/breeze_eyes"),
          order: 1, translucent: true, emissive: true, showsWhenInvisible: true),
      ])
  }

  // SilverfishRenderer and EndermiteRenderer: the segments straight, where the game's wriggle
  // (which never stops) is centred.
  static func silverfish(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(layers: [
      .init(
        model: MobLayers.silverfish, texture: MobContext.texture("entity/silverfish/silverfish"))
    ])
  }

  static func endermite(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(layers: [
      .init(model: MobLayers.endermite, texture: MobContext.texture("entity/endermite/endermite"))
    ])
  }

  /// A slime's, magma cube's or sulfur cube's size: its saved `Size` plus one, 1 to 127 as the
  /// game's `setSize` clamps it.
  private static func cubeSize(_ context: MobContext) -> Float {
    Float(whole(context.data["Size"], in: 0...126, default: 0) + 1)
  }

  // SlimeRenderer and SlimeOuterLayer: the core with its eyes and mouth, and the translucent
  // outer cube, both `cubeSize` times as large (and 0.999 of that), not squished.
  static func slime(_ context: MobContext) throws -> MobDrawing {
    let size = cubeSize(context)
    let matrix = placement(
      post: scaling(SIMD3(repeating: 0.999)) * translation([0, 0.001, 0])
        * scaling(SIMD3(repeating: size)))
    let texture = MobContext.texture("entity/slime/slime")
    return MobDrawing(layers: [
      .init(model: placed(MobLayers.slime, matrix), texture: texture),
      .init(
        model: placed(MobLayers.slimeOuter, matrix), texture: texture, order: 1,
        translucent: true),
    ])
  }

  // MagmaCubeRenderer: `cubeSize` times as large, the layers closed up (not squished), lit at
  // full block light, drawn here full bright.
  static func magmaCube(_ context: MobContext) throws -> MobDrawing {
    let matrix = placement(post: scaling(SIMD3(repeating: cubeSize(context))))
    return MobDrawing(layers: [
      .init(
        model: placed(MobLayers.magmaCube, matrix),
        texture: MobContext.texture("entity/slime/magmacube"), emissive: true)
    ])
  }

  // SulfurCubeRenderer, SulfurCubeInnerLayer and CustomHeadLayer: the translucent outer cube
  // and, drawn before it, the translucent inner cube, or the block or head swallowed into the
  // `BODY` slot in its place; a baby (`baby`) has the small models and textures. The cube is
  // `cubeSize` times as large, an adult's at half that, lifted as the game lifts it.
  static func sulfurCube(_ context: MobContext) throws -> MobDrawing {
    let baby = context.baby
    let size = cubeSize(context)
    let lift: Float = (baby ? 1.24 : 0.98) - (context.invisible ? 0 : 1.0 / 16)
    let matrix = placement(
      post: scaling(SIMD3(repeating: 0.999)) * translation([0, 0.001, 0])
        * scaling(SIMD3(repeating: size)) * scaling(SIMD3(repeating: baby ? 1 : 0.5))
        * translation([0, lift, 0]))
    let suffix = baby ? "_small" : ""
    var drawing = MobDrawing(layers: [
      .init(
        model: placed(baby ? MobLayers.sulfurCubeSmall : MobLayers.sulfurCube, matrix),
        texture: MobContext.texture("entity/sulfur_cube/sulfur_cube_outer\(suffix)"),
        translucent: true)
    ])
    let pixels = scaling(SIMD3(repeating: 16))
    var swallowed: [BakedBlockQuad] = []
    if let item = context.entity.equipment["BODY"] {
      if SpecialBlockModels.isSkull(item) {
        // CustomHeadLayer: scale 0.8421 (horizontal and vertical), 0.625 down, the skull at
        // 1.1875.
        let place =
          matrix * pixels * scaling(SIMD3(repeating: 0.84210527)) * translation([0, 0.625, 0])
          * scaling(SIMD3(repeating: 1.1875)) * scaling([-1, -1, 1])
          * translation([-0.5, 0, -0.5])
        let block = Block(x: 0, y: 0, z: 0, material: "stone", rawState: item)
        swallowed = try SpecialBlockModels.quads(
          block: block, snbt: nil, assets: context.assets,
          skin: context.assets.skins[context.entity.id + ":BODY"]
        ).transformed { MobModel.apply(place, $0) }
      } else if let quads = swallowedBlock(item, assets: context.assets), !quads.isEmpty {
        // The block upside down, half size in a baby, centred 0.018 blocks below the middle.
        let place =
          matrix * pixels * rotation(.pi, [1, 0, 0]) * scaling(SIMD3(repeating: baby ? 0.5 : 1))
          * translation([-0.5, -0.518, -0.5])
        swallowed = quads.transformed { MobModel.apply(place, $0) }
      }
    }
    if swallowed.isEmpty {
      drawing.layers.append(
        .init(
          model: placed(baby ? MobLayers.sulfurCubeSmallInner : MobLayers.sulfurCubeInner, matrix),
          texture: MobContext.texture("entity/sulfur_cube/sulfur_cube_inner\(suffix)"),
          order: -1, translucent: true))
    }
    drawing.extra = swallowed
    return drawing
  }

  /// The block of block item `item` in its default state, in block units (0 to 1): the block's
  /// model when its states need no properties, else the item's model, which for a block is the
  /// block in its default state; nil when it is not a block.
  private static func swallowedBlock(_ item: String, assets: VanillaAssets) -> [BakedBlockQuad]? {
    if let quads = try? ItemEntityModel.block(item, assets: assets), !quads.isEmpty {
      return quads
    }
    guard (try? assets.state(Block(x: 0, y: 0, z: 0, material: "stone", rawState: item).blockType))
      != nil
    else { return nil }
    return try? ItemEntityModel.item(item, assets: assets).transformed {
      $0 + SIMD3(repeating: 0.5)
    }
  }

  // ShulkerRenderer and ShulkerModel: the texture of `Color` (16 or any value that is not a dye
  // is the plain purple one); the shell turned so its base is on `AttachFace` (a 3D direction
  // id, down when absent); the lid raised by `Peek` (0 to 100) and twisted when more than 30
  // open; the head turned by the look less 180°, as the game turns the body 180°.
  static func shulker(_ context: MobContext) throws -> MobDrawing {
    let color = whole(context.data["Color"], in: -1...16, default: 16)
    let texture =
      (0...15).contains(color)
      ? "entity/shulker/shulker_\(MobContext.dyeNames[color])" : "entity/shulker/shulker"
    // Direction.from3DDataValue: the absolute value of the id modulo 6.
    let face = abs(whole(context.data["AttachFace"], in: -1_000_000...1_000_000, default: 0) % 6)
    // Direction.getRotation of the face opposite the attached one.
    let x: SIMD3<Float> = [1, 0, 0]
    let z: SIMD3<Float> = [0, 0, 1]
    let opposite: simd_float4x4
    switch face {
    case 1: opposite = rotation(.pi, x)  // attached up: down
    case 2: opposite = rotation(.pi / 2, x)  // attached north: south
    case 3: opposite = rotation(.pi / 2, x) * rotation(.pi, z)  // attached south: north
    case 4: opposite = rotation(.pi / 2, x) * rotation(-.pi / 2, z)  // attached west: east
    case 5: opposite = rotation(.pi / 2, x) * rotation(.pi / 2, z)  // attached east: west
    default: opposite = matrix_identity_float4x4  // attached down: up
    }
    let matrix = placement(
      pre: rotation(.pi, [0, 1, 0]) * translation([0, 0.5, 0]) * opposite
        * translation([0, -0.5, 0]))
    let peek = Float(whole(context.data["Peek"], in: 0...100, default: 0)) * 0.01
    let bs = (0.5 + peek) * Float.pi
    var pose = MobPose()
    pose.at["lid"] = [0, 16 + sin(bs) * 8, 0]
    if peek > 0.3 {
      let q = -1 + sin(bs)
      pose.turn["lid"] = [0, q * q * q * q * .pi * 0.125, 0]
    }
    pose.turn["head"] = [context.headPitch * .pi / 180, (context.headYaw - 180) * .pi / 180, 0]
    return MobDrawing(
      pose: pose,
      layers: [.init(model: placed(MobLayers.shulker, matrix), texture: MobContext.texture(texture))])
  }

  /// `model` with the part named `name` scaled by `scale`, as a model's `setupAnim` sets a
  /// part's `xScale`, `yScale` and `zScale`.
  static func scaling(_ model: MobModel, part name: String, by scale: SIMD3<Float>) -> MobModel {
    func scaled(_ part: MobPart) -> MobPart {
      var part = part
      if part.name == name { part.scale *= scale }
      part.children = part.children.map(scaled)
      return part
    }
    var model = model
    model.root = scaled(model.root)
    return model
  }

  // BlazeRenderer: the head turned by the look, the rods where the game's model places them
  // before they start to circle, lit at full block light, drawn here full bright.
  static func blaze(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(
      pose: headPose(context),
      layers: [
        .init(
          model: MobLayers.blaze, texture: MobContext.texture("entity/blaze/blaze"),
          emissive: true)
      ])
  }

  /// GhastModel.animateTentacles: each tentacle swings 0.2 either side of 0.4 radians; drawn at
  /// the middle of the swing.
  private static func tentaclePose() -> MobPose {
    var pose = MobPose()
    for i in 0..<9 { pose.turn["tentacle\(i)"] = [0.4, 0, 0] }
    return pose
  }

  // GhastRenderer: the 4.5-times model with the tentacles in the middle of their swing. The
  // head does not turn; the shooting face is not drawn (the record does not say when a ghast
  // charges).
  static func ghast(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(
      pose: tentaclePose(),
      layers: [.init(model: MobLayers.ghast, texture: MobContext.texture("entity/ghast/ghast"))])
  }

  // HappyGhastRenderer: the adult or baby (ghastling) model, the tentacles in the middle of
  // their swing; the harness of the `BODY` slot on both, with the body drawn at 0.9375 inside it
  // and the goggles down over the eyes while ridden, up on the forehead otherwise. The ropes,
  // drawn while it holds leads, are not drawn (the record does not say).
  static func happyGhast(_ context: MobContext) throws -> MobDrawing {
    let baby = context.baby
    var model = baby ? MobLayers.happyGhastBaby : MobLayers.happyGhast
    var pose = tentaclePose()
    let harness = context.equipment("BODY")
    if harness != nil { model = scaling(model, part: "body", by: SIMD3(repeating: 0.9375)) }
    if context.ridden {
      pose.turn["goggles"] = .zero
      pose.at["goggles"] = [0, 14, -5.5]
    } else {
      pose.turn["goggles"] = [-0.7854, 0, 0]
      pose.at["goggles"] = [0, 9, -5.5]
    }
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture("entity/ghast/happy_ghast" + (baby ? "_baby" : "")))
      ])
    if let harness {
      drawing.layers += try context.equipmentLayers(
        harness.asset, appearance: harness.appearance, layerType: "happy_ghast_body",
        model: baby ? MobLayers.happyGhastBabyHarness : MobLayers.happyGhastHarness)
    }
    return drawing
  }

  // HoglinRenderer and ZoglinRenderer: the adult or baby model and texture, the head turned by
  // the yaw (not the pitch) and held at its 50° tilt, as when it is not attacking.
  static func hoglin(_ context: MobContext) throws -> MobDrawing {
    let zoglin = context.type == "zoglin"
    let baby = context.baby
    let model =
      baby
      ? (zoglin ? MobLayers.zoglinBaby : MobLayers.hoglinBaby)
      : (zoglin ? MobLayers.zoglin : MobLayers.hoglin)
    var pose = MobPose()
    pose.turn["head"] = [0.87266463, context.headYaw * .pi / 180, 0]
    let name = zoglin ? "zoglin" : "hoglin"
    return MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture("entity/hoglin/\(name)" + (baby ? "_baby" : "")))
      ])
  }

  // StriderRenderer: the adult or baby model, cold (`cold`, out of lava) or warm texture, the
  // body (which is the head) turned by the look unless ridden, the bristles at rest; the saddle
  // on adults.
  static func strider(_ context: MobContext) throws -> MobDrawing {
    let baby = context.baby
    var pose = MobPose()
    pose.at["body"] = baby ? [0, 17.25, 0] : [0, 2, 0]
    if !context.ridden { pose.turn["body"] = context.look }
    let cold = context.entity.cold == true ? "_cold" : ""
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: baby ? MobLayers.striderBaby : MobLayers.strider,
          texture: MobContext.texture("entity/strider/strider\(cold)" + (baby ? "_baby" : "")))
      ])
    if !baby, let saddle = context.equipment("SADDLE") {
      drawing.layers += try context.equipmentLayers(
        saddle.asset, appearance: saddle.appearance, layerType: "strider_saddle",
        model: MobLayers.striderSaddle)
    }
    return drawing
  }

  // IronGolemRenderer and IronGolemCrackinessLayer: the head turned by the look, arms and legs
  // straight; cracks by `Health` out of 100 (Crackiness.GOLEM: below 3/4 low, below 1/2 medium,
  // below 1/4 high). The poppy it offers villagers is not drawn (the record does not say when).
  static func ironGolem(_ context: MobContext) throws -> MobDrawing {
    var drawing = MobDrawing(
      pose: headPose(context),
      layers: [
        .init(
          model: MobLayers.ironGolem, texture: MobContext.texture("entity/iron_golem/iron_golem"))
      ])
    let health = min(max(context.data["Health"]?.number ?? 100, 0), 100) / 100
    let crack = health < 0.25 ? "high" : health < 0.5 ? "medium" : health < 0.75 ? "low" : nil
    if let crack {
      drawing.layers.append(
        .init(
          model: MobLayers.ironGolem,
          texture: MobContext.texture("entity/iron_golem/iron_golem_crackiness_\(crack)"),
          order: 1))
    }
    return drawing
  }

  // SnowGolemRenderer and SnowGolemHeadLayer: the head turned by the look, the upper body and
  // arms by a quarter of its yaw; the carved pumpkin on the head unless `Pumpkin` is false.
  static func snowGolem(_ context: MobContext) throws -> MobDrawing {
    var pose = headPose(context)
    let turn = context.headYaw * .pi / 180 * 0.25
    pose.turn["upper_body"] = [0, turn, 0]
    pose.turn["left_arm"] = [0, turn, 1]
    pose.turn["right_arm"] = [0, turn + .pi, -1]
    pose.at["left_arm"] = [cos(turn) * 5, 6, -sin(turn) * 5]
    pose.at["right_arm"] = [-cos(turn) * 5, 6, sin(turn) * 5]
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: MobLayers.snowGolem, texture: MobContext.texture("entity/snow_golem/snow_golem"))
      ])
    if context.data["Pumpkin"].map(\.flag) ?? true,
      let head = MobLayers.snowGolem.transform(of: "head", pose: pose)
    {
      let place =
        head * scaling(SIMD3(repeating: 16)) * translation([0, -0.34375, 0])
        * rotation(.pi, [0, 1, 0]) * scaling([0.625, -0.625, -0.625])
        * translation([-0.5, -0.5, -0.5])
      drawing.extra = try ItemEntityModel.block(
        "minecraft:carved_pumpkin[facing=north]", assets: context.assets
      ).transformed { MobModel.apply(place, $0) }
    }
    return drawing
  }

  // CopperGolemRenderer: the texture and eyes of `weather_state` (the eyes full bright), the
  // head turned by the look; the items in its hands, with the arms raised to hold them as the
  // model raises them; a block on its antenna (the `SADDLE` slot) and a head or item in the
  // `HEAD` slot.
  static func copperGolem(_ context: MobContext) throws -> MobDrawing {
    let state = (context.data["weather_state"]?.text ?? "").replacingOccurrences(
      of: "minecraft:", with: "")
    let suffix = ["exposed", "weathered", "oxidized"].contains(state) ? "_" + state : ""
    var pose = headPose(context)
    let hands = ["HAND", "OFF_HAND"].filter { context.entity.equipment[$0] != nil }
    if !hands.isEmpty {
      // CopperGolemModel.poseHeldItemArmsIfStill, from arms hanging straight.
      pose.turn["right_arm"] = [-0.87266463, -0.1134464, -0.064577185]
      pose.turn["left_arm"] = [-0.87266463, 0.1134464, 0.064577185]
    }
    let model = MobLayers.copperGolem
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture("entity/copper_golem/copper_golem\(suffix)")),
        .init(
          model: model,
          texture: MobContext.texture("entity/copper_golem/copper_golem_eyes\(suffix)"),
          order: 1, emissive: true),
      ])
    let pixels = scaling(SIMD3(repeating: 16))
    let leftHanded = context.entity.mainArm == "LEFT"
    for slot in hands {
      guard let item = context.entity.equipment[slot] else { continue }
      let left = (slot == "HAND") == leftHanded
      guard let arm = model.transform(of: left ? "left_arm" : "right_arm", pose: pose) else {
        continue
      }
      // translateToHand in the idle state, then ItemInHandLayer.
      let place =
        arm * pixels * rotation((left ? 90 : -90) * .pi / 180, [0, 1, 0])
        * translation([0, 0, 0.125]) * rotation(-.pi / 2, [1, 0, 0]) * rotation(.pi, [0, 1, 0])
        * translation([(left ? -1 : 1) / 16.0, 2 / 16.0, -10 / 16.0])
      drawing.extra += context.drawn(item) {
        try ItemEntityModel.item(
          item, assets: context.assets,
          context: left ? "thirdperson_lefthand" : "thirdperson_righthand",
          skin: context.assets.skins[context.entity.id + ":" + slot],
          appearance: context.entity.equipmentAppearance?[slot])
      }.transformed { MobModel.apply(place, $0) }
    }
    guard let head = model.transform(of: "head", pose: pose) else { return drawing }
    if let item = context.entity.equipment["SADDLE"],
      let quads = swallowedBlock(item, assets: context.assets), !quads.isEmpty
    {
      // BlockDecorationLayer: 1.75 blocks above the head, the block upside down about its
      // middle with its bottom centre there.
      let place =
        head * pixels * translation([0, -1.75, 0]) * translation([-0.5, 0, -0.5])
        * translation([0.5, 0.5, 0.5]) * rotation(.pi, [0, 0, 1])
        * translation([-0.5, -0.5, -0.5])
      drawing.extra += quads.transformed { MobModel.apply(place, $0) }
    }
    if let item = context.entity.equipment["HEAD"] {
      // CustomHeadLayer with CopperGolemModel.translateToHead: 0.125 down, 1.0625 times.
      let onHead = head * pixels * translation([0, 0.125, 0]) * scaling(SIMD3(repeating: 1.0625))
      let skin = context.assets.skins[context.entity.id + ":HEAD"]
      if SpecialBlockModels.isSkull(item) {
        let place =
          onHead * scaling(SIMD3(repeating: 1.1875)) * scaling([-1, -1, 1])
          * translation([-0.5, 0, -0.5])
        drawing.extra += context.drawn(item) {
          try SpecialBlockModels.quads(
            block: Block(x: 0, y: 0, z: 0, material: "stone", rawState: item), snbt: nil,
            assets: context.assets, skin: skin)
        }.transformed { MobModel.apply(place, $0) }
      } else {
        let place =
          onHead * translation([0, -0.25, 0]) * rotation(.pi, [0, 1, 0])
          * scaling([0.625, -0.625, -0.625])
        drawing.extra += context.drawn(item) {
          try ItemEntityModel.item(
            item, assets: context.assets, context: "head", skin: skin,
            appearance: context.entity.equipmentAppearance?["HEAD"])
        }.transformed { MobModel.apply(place, $0) }
      }
    }
    return drawing
  }

  // WardenRenderer: the head turned by the look, the body in the middle of its idle sway; the
  // translucent glowing (bioluminescent) layer full bright, and the first set of pulsating
  // spots at the strength the game starts them at (a quarter), the second set then unseen. The
  // tendrils and heart glow only after a vibration or with each heartbeat, so they are not lit.
  static func warden(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(
      pose: headPose(context),
      layers: [
        .init(model: MobLayers.warden, texture: MobContext.texture("entity/warden/warden")),
        .init(
          model: MobLayers.wardenBioluminescent,
          texture: MobContext.texture("entity/warden/warden_bioluminescent_layer"), order: 1,
          translucent: true, emissive: true),
        .init(
          model: MobLayers.wardenPulsatingSpots,
          texture: MobContext.texture("entity/warden/warden_pulsating_spots_1"), order: 1,
          translucent: true, emissive: true, opacity: 0.25),
      ])
  }

  // WitherBossRenderer and WitherArmorLayer: twice as large, lit at full block light (drawn
  // here full bright); the middle head turned by the look, the side heads facing ahead as
  // they do with no target; the ribcage and tail in the middle of their sway. At or below half
  // of its 300 `Health` it wears its swirling armour, drawn half blended over it as the
  // creeper's charge. While a newly made wither charges (`Invul` ticks, 220 at the start) it is
  // smaller and blue, flashing in its last 80 ticks.
  static func wither(_ context: MobContext) throws -> MobDrawing {
    var pose = headPose(context, part: "center_head")
    let ribcage = 0.065 * Float.pi
    pose.turn["ribcage"] = [ribcage, 0, 0]
    pose.at["tail"] = [-2, 6.9 + cos(ribcage) * 10, -0.5 + sin(ribcage) * 10]
    pose.turn["tail"] = [0.265 * .pi, 0, 0]
    let invulnerable = whole(context.data["Invul"], in: 0...220, default: 0)
    let blue = invulnerable > 0 && (invulnerable > 80 || invulnerable / 5 % 2 != 1)
    let scale = 2 - Float(invulnerable) / 220 * 0.5
    let matrix = placement(post: scaling(SIMD3(repeating: scale)))
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: placed(MobLayers.wither, matrix),
          texture: MobContext.texture("entity/wither/wither" + (blue ? "_invulnerable" : "")),
          emissive: true)
      ])
    let health = min(max(context.data["Health"]?.number ?? 300, 0), 300)
    if health <= 150 {
      drawing.layers.append(
        .init(
          model: placed(MobLayers.witherArmor, matrix),
          texture: MobContext.texture("entity/wither/wither_armor"), order: 1, translucent: true,
          emissive: true, showsWhenInvisible: true, opacity: 0.5))
    }
    return drawing
  }

  // EnderDragonRenderer and EnderDragonModel for a dragon flying straight and level (its
  // flight history all one place): the body turned to its yaw and moved a block forward, the
  // neck and tail curving only by the game's own wave, the wings and jaw at the start of the
  // flapping; the eyes full bright.
  static func enderDragon(_ context: MobContext) throws -> MobDrawing {
    let flap: Float = 0
    var pose = MobPose()
    pose.turn["jaw"] = [(sin(flap) + 1) * 0.2, 0, 0]
    var bounce = sin(flap - 1) + 1
    bounce = (bounce * bounce + bounce * 2) * 0.05
    pose.at["root"] = [0, (bounce - 2) * 16, -48]
    pose.turn["root"] = [bounce * 2 * .pi / 180, 0, 0]
    var at = SIMD3<Float>(0, 20, -12)
    for i in 0..<5 {
      let x = cos(Float(i) * 0.45 + flap) * 0.15
      pose.turn["neck\(i)"] = [x, 0, 0]
      pose.at["neck\(i)"] = at
      at += [0, sin(x) * 10, -cos(x) * 10]
    }
    pose.at["head"] = at
    pose.turn["head"] = .zero
    let wing = SIMD3<Float>(0.125 - cos(flap) * 0.2, -0.25, -(sin(flap) + 0.125) * 0.8)
    let tip = (sin(flap + 2) + 0.5) * 0.75
    pose.turn["left_wing"] = wing
    pose.turn["left_wing_tip"] = [0, 0, tip]
    pose.turn["right_wing"] = [wing.x, -wing.y, -wing.z]
    pose.turn["right_wing_tip"] = [0, 0, -tip]
    for side in ["left", "right"] {
      pose.turn["\(side)_hind_leg"] = [1 + bounce * 0.1, 0, 0]
      pose.turn["\(side)_hind_leg_tip"] = [0.5 + bounce * 0.1, 0, 0]
      pose.turn["\(side)_hind_foot"] = [0.75 + bounce * 0.1, 0, 0]
      pose.turn["\(side)_front_leg"] = [1.3 + bounce * 0.1, 0, 0]
      pose.turn["\(side)_front_leg_tip"] = [-0.5 - bounce * 0.1, 0, 0]
      pose.turn["\(side)_front_foot"] = [0.75 + bounce * 0.1, 0, 0]
    }
    var tailX: Float = 0
    at = [0, 10, 60]
    for i in 0..<12 {
      tailX += sin(Float(i) * 0.45 + flap) * 0.05
      pose.turn["tail\(i)"] = [tailX, .pi, 0]
      pose.at["tail\(i)"] = at
      at += [0, sin(tailX) * 10, cos(tailX) * 10]
    }
    // The renderer turns by -yaw and moves a block forward, where living mobs turn by
    // 180° - yaw. It is not a living mob's renderer, so it draws an invisible dragon too.
    let model = placed(
      MobLayers.enderDragon,
      placement(pre: rotation(.pi, [0, 1, 0]) * translation([0, 0, 1])))
    return MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model, texture: MobContext.texture("entity/enderdragon/dragon"),
          showsWhenInvisible: true),
        eyes(model, "entity/enderdragon/dragon_eyes"),
      ])
  }
}
