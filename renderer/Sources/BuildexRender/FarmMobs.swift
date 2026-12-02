import simd

/// Farm animals: cows, mooshrooms, pigs, sheep, chickens, horses, donkeys, mules, goats,
/// rabbits, llamas, trader llamas and camels, adult and baby, from the 26.3 renderers
/// (`CowRenderer`, `HorseRenderer` and the rest) and the `setupAnim` of their models for a mob
/// standing still.
enum FarmMobs {
  static let drawings: [String: (MobContext) throws -> MobDrawing] = [
    "cow": cow, "mooshroom": mooshroom, "pig": pig, "sheep": sheep, "chicken": chicken,
    "horse": horse, "donkey": donkey, "mule": donkey, "goat": goat, "rabbit": rabbit,
    "llama": llama, "trader_llama": llama, "camel": camel,
  ]

  /// The `variant` of a cow, pig or chicken without its namespace; `temperate` when absent or
  /// not one of the game's three (data/minecraft/<type>_variant/).
  private static func temperature(_ context: MobContext) -> String {
    let saved = (context.data["variant"]?.text ?? "").replacingOccurrences(
      of: "minecraft:", with: "")
    return ["temperate", "warm", "cold"].contains(saved) ? saved : "temperate"
  }

  /// The texture of a `<type>_variant`: `entity/<type>/<type>_<variant>`, `_baby` for babies.
  private static func variantTexture(_ context: MobContext, _ type: String) -> String {
    MobContext.texture(
      "entity/\(type)/\(type)_\(temperature(context))" + (context.baby ? "_baby" : ""))
  }

  /// QuadrupedModel.setupAnim: the head turned by the look.
  private static func headPose(_ context: MobContext, part: String = "head") -> MobPose {
    var pose = MobPose()
    pose.turn[part] = context.look
    return pose
  }

  // CowRenderer: the variant's model (warm and cold cows have their own) and texture.
  static func cow(_ context: MobContext) throws -> MobDrawing {
    let model: MobModel
    switch (context.baby, temperature(context)) {
    case (true, _): model = MobLayers.cowBaby
    case (false, "warm"): model = MobLayers.warmCow
    case (false, "cold"): model = MobLayers.coldCow
    default: model = MobLayers.cow
    }
    return MobDrawing(
      pose: headPose(context), layers: [.init(model: model, texture: variantTexture(context, "cow"))])
  }

  // MushroomCowRenderer and MushroomCowMushroomLayer: the cow model with the red or brown
  // texture, and on adults three mushroom blocks, two on the back and one on the head.
  static func mooshroom(_ context: MobContext) throws -> MobDrawing {
    let brown = context.data["Type"]?.text == "brown"
    let color = brown ? "brown" : "red"
    let pose = headPose(context)
    let model = context.baby ? MobLayers.cowBaby : MobLayers.cow
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture(
            "entity/cow/mooshroom_\(color)" + (context.baby ? "_baby" : "")))
      ])
    guard !context.baby else { return drawing }
    let mushroom = try ItemEntityModel.block("minecraft:\(color)_mushroom", assets: context.assets)
    func degrees(_ angle: Float) -> simd_float4x4 {
      simd_float4x4(simd_quatf(angle: angle * .pi / 180, axis: [0, 1, 0]))
    }
    func move(_ x: Float, _ y: Float, _ z: Float) -> simd_float4x4 {
      var matrix = matrix_identity_float4x4
      matrix.columns.3 = [x, y, z, 1]
      return matrix
    }
    // Each block: scale(-1, -1, 1) and translate(-0.5, -0.5, -0.5) after the placement, in
    // blocks of model space; the model's pixels are 16 to a block.
    let block = simd_float4x4(diagonal: [-1, -1, 1, 1]) * move(-0.5, -0.5, -0.5)
    let pixels = simd_float4x4(diagonal: [16, 16, 16, 1])
    let back = move(0.2, -0.35, 0.5)
    var places = [
      pixels * back * degrees(-48) * block,
      pixels * back * degrees(42) * move(0.1, 0, -0.6) * degrees(-48) * block,
    ]
    if let head = model.transform(of: "head", pose: pose) {
      let headBlocks = simd_float4x4(diagonal: [1.0 / 16, 1.0 / 16, 1.0 / 16, 1]) * head * pixels
      places.append(pixels * headBlocks * move(0, -0.7, -0.2) * degrees(-78) * block)
    }
    for place in places {
      drawing.extra += mushroom.transformed { MobModel.apply(place, $0) }
    }
    return drawing
  }

  // PigRenderer: the variant's model (cold pigs have their own) and texture, and the saddle.
  static func pig(_ context: MobContext) throws -> MobDrawing {
    let model =
      context.baby
      ? MobLayers.pigBaby : temperature(context) == "cold" ? MobLayers.coldPig : MobLayers.pig
    var drawing = MobDrawing(
      pose: headPose(context), layers: [.init(model: model, texture: variantTexture(context, "pig"))])
    if !context.baby, let saddle = context.equipment("SADDLE") {
      drawing.layers += try context.equipmentLayers(
        saddle.asset, appearance: saddle.appearance, layerType: "pig_saddle",
        model: MobLayers.pigSaddle)
    }
    return drawing
  }

  /// Type.SHEEP.getColor: white wool is 0xE6E6E6, any other dye its texture colour at 0.75.
  static func woolColor(_ dye: Int) -> SIMD3<Float> {
    let name = MobContext.dyeNames[min(max(dye, 0), 15)]
    guard name != "white", let packed = BannerModel.dyes[name] else {
      return MobContext.color(0xE6E6E6)
    }
    let channels = [(packed >> 16) & 255, (packed >> 8) & 255, packed & 255].map {
      Float(min(max(Int((Float($0) * 0.75).rounded(.down)), 0), 255)) / 255
    }
    return SIMD3(channels[0], channels[1], channels[2])
  }

  // SheepRenderer, SheepWoolUndercoatLayer and SheepWoolLayer: the shorn body, the dyed
  // undercoat on adults of a colour other than white, and the dyed wool unless sheared.
  static func sheep(_ context: MobContext) throws -> MobDrawing {
    let dye = Int(context.data["Color"]?.number ?? 0)
    let color = woolColor(dye)
    var drawing = MobDrawing(pose: headPose(context))
    if context.baby {
      drawing.layers = [
        .init(model: MobLayers.sheepBaby, texture: MobContext.texture("entity/sheep/sheep_baby"))
      ]
    } else {
      drawing.layers = [
        .init(model: MobLayers.sheep, texture: MobContext.texture("entity/sheep/sheep"))
      ]
      if dye != 0 {
        drawing.layers.append(
          .init(
            model: MobLayers.sheep,
            texture: MobContext.texture("entity/sheep/sheep_wool_undercoat"), color: color,
            order: 1))
      }
    }
    if context.data["Sheared"]?.flag != true {
      drawing.layers.append(
        context.baby
          ? .init(
            model: MobLayers.sheepBaby, texture: MobContext.texture("entity/sheep/sheep_wool_baby"),
            color: color, order: 1)
          : .init(
            model: MobLayers.sheepWool, texture: MobContext.texture("entity/sheep/sheep_wool"),
            color: color))
    }
    return drawing
  }

  // ChickenRenderer: the variant's model (cold chickens have their own) and texture. A baby
  // chick's model has no head of its own to turn.
  static func chicken(_ context: MobContext) throws -> MobDrawing {
    let model =
      context.baby
      ? MobLayers.chickenBaby
      : temperature(context) == "cold" ? MobLayers.coldChicken : MobLayers.chicken
    return MobDrawing(
      pose: context.baby ? MobPose() : headPose(context),
      layers: [.init(model: model, texture: variantTexture(context, "chicken"))])
  }

  /// AbstractEquineModel.setupAnim for a horse standing still: the head and neck at 30° plus
  /// the pitch, turned by the yaw up to 20° either way; the tail at its offset plus 30°. (It
  /// also gives the right front leg the left one's height and depth, which only the baby
  /// donkey's and mule's models have different.)
  private static func equinePose(_ context: MobContext, tailOffset: Float, pitch: Float? = nil)
    -> MobPose
  {
    var pose = MobPose()
    let yaw = min(max(context.headYaw, -20), 20) * .pi / 180
    let pitch = (pitch ?? context.headPitch) * .pi / 180
    pose.turn["head_parts"] = [.pi / 6 + pitch, yaw, 0]
    pose.turn["tail"] = [tailOffset + .pi / 6, 0, 0]
    return pose
  }

  /// The equipment of a horse, donkey or mule: body armour (horses only) and the saddle, adults
  /// only, with the saddle's reins only while ridden.
  private static func equineEquipment(
    _ context: MobContext, drawing: inout MobDrawing, armor: MobModel?, saddle: MobModel,
    saddleLayer: String, order: Int
  ) throws {
    guard !context.baby else { return }
    if let armor, let body = context.equipment("BODY") {
      drawing.layers += try context.equipmentLayers(
        body.asset, appearance: body.appearance, layerType: "horse_body", model: armor, order: 2)
    }
    if let item = context.equipment("SADDLE") {
      drawing.layers += try context.equipmentLayers(
        item.asset, appearance: item.appearance, layerType: saddleLayer, model: saddle,
        order: order)
      if !context.ridden {
        drawing.pose.hidden.formUnion(["left_saddle_line", "right_saddle_line"])
      }
    }
  }

  // HorseRenderer and HorseMarkingLayer: the coat colour and markings packed in `Variant`
  // (colour in the low byte, markings in the next), body armour and the saddle.
  static func horse(_ context: MobContext) throws -> MobDrawing {
    let variant = Int(context.data["Variant"]?.number ?? 0)
    let coats = ["white", "creamy", "chestnut", "brown", "black", "gray", "darkbrown"]
    let markings = [nil, "white", "whitefield", "whitedots", "blackdots"]
    let coat = coats[(0..<coats.count).contains(variant & 255) ? variant & 255 : 0]
    let marking = markings[(0..<markings.count).contains((variant >> 8) & 255) ? (variant >> 8) & 255 : 0]
    let suffix = context.baby ? "_baby" : ""
    let model = context.baby ? MobLayers.horseBaby : MobLayers.horse
    var drawing = MobDrawing(
      pose: equinePose(context, tailOffset: context.baby ? -.pi / 2 : 0),
      layers: [
        .init(model: model, texture: MobContext.texture("entity/horse/horse_\(coat)\(suffix)"))
      ])
    if let marking {
      // The game blends the markings, then draws the armour over them. Translucent quads are
      // drawn after all others here, so under armour the markings are cut out instead.
      drawing.layers.append(
        .init(
          model: model,
          texture: MobContext.texture("entity/horse/horse_markings_\(marking)\(suffix)"),
          order: 1, translucent: context.baby || context.equipment("BODY") == nil))
    }
    try equineEquipment(
      context, drawing: &drawing, armor: MobLayers.horseArmor, saddle: MobLayers.horseSaddle,
      saddleLayer: "horse_saddle", order: 2)
    return drawing
  }

  // DonkeyRenderer for donkeys and mules: the chests when `ChestedHorse`, and the saddle. A
  // baby's head is held level whatever its pitch (BabyDonkeyModel sets the pitch to −30°).
  static func donkey(_ context: MobContext) throws -> MobDrawing {
    let mule = context.type == "mule"
    let model =
      context.baby
      ? (mule ? MobLayers.muleBaby : MobLayers.donkeyBaby)
      : (mule ? MobLayers.mule : MobLayers.donkey)
    var pose = equinePose(
      context, tailOffset: context.baby ? -.pi / 4 : 0, pitch: context.baby ? -30 : nil)
    if context.baby {
      // AbstractEquineModel copies the left front leg's height and depth to the right one.
      pose.at["right_front_leg"] = [-2.4, 3.5, -5.3]
    }
    if context.data["ChestedHorse"]?.flag != true {
      pose.hidden.formUnion(["left_chest", "right_chest"])
    }
    let name = mule ? "mule" : "donkey"
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: model,
          texture: MobContext.texture("entity/horse/\(name)" + (context.baby ? "_baby" : "")))
      ])
    try equineEquipment(
      context, drawing: &drawing, armor: nil,
      saddle: mule ? MobLayers.muleSaddle : MobLayers.donkeySaddle,
      saddleLayer: "\(name)_saddle", order: 0)
    return drawing
  }

  // GoatRenderer: horns per `HasLeftHorn` and `HasRightHorn`; a kid holds its head at 22.5°.
  static func goat(_ context: MobContext) throws -> MobDrawing {
    var pose = headPose(context)
    if context.baby { pose.turn["head"]?.x = .pi / 8 }
    if context.data["HasLeftHorn"]?.flag == false { pose.hidden.insert("left_horn") }
    if context.data["HasRightHorn"]?.flag == false { pose.hidden.insert("right_horn") }
    return MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: context.baby ? MobLayers.goatBaby : MobLayers.goat,
          texture: MobContext.texture("entity/goat/goat" + (context.baby ? "_baby" : "")))
      ])
  }

  // RabbitRenderer: the texture of `RabbitType`; the head (inside the body) turned by the look.
  static func rabbit(_ context: MobContext) throws -> MobDrawing {
    let types = [
      0: "brown", 1: "white", 2: "black", 3: "white_splotched", 4: "gold", 5: "salt",
      99: "caerbannog",
    ]
    let type = types[Int(context.data["RabbitType"]?.number ?? 0)] ?? "brown"
    return MobDrawing(
      pose: headPose(context),
      layers: [
        .init(
          model: context.baby ? MobLayers.rabbitBaby : MobLayers.rabbit,
          texture: MobContext.texture(
            "entity/rabbit/rabbit_\(type)" + (context.baby ? "_baby" : "")))
      ])
  }

  // LlamaRenderer and LlamaDecorLayer for llamas and trader llamas: the texture of `Variant`,
  // chests on adults with `ChestedHorse`, the carpet of the body slot on adults, else a trader
  // llama's own blanket.
  static func llama(_ context: MobContext) throws -> MobDrawing {
    let variants = ["creamy", "white", "brown", "gray"]
    let index = Int(context.data["Variant"]?.number ?? 0)
    let variant = variants[(0..<variants.count).contains(index) ? index : 0]
    var pose = headPose(context)
    if context.baby || context.data["ChestedHorse"]?.flag != true {
      pose.hidden.formUnion(["left_chest", "right_chest"])
    }
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: context.baby ? MobLayers.llamaBaby : MobLayers.llama,
          texture: MobContext.texture(
            "entity/llama/llama_\(variant)" + (context.baby ? "_baby" : "")))
      ])
    let decor = context.baby ? MobLayers.llamaBabyDecor : MobLayers.llamaDecor
    if !context.baby, let body = context.equipment("BODY") {
      drawing.layers += try context.equipmentLayers(
        body.asset, appearance: body.appearance, layerType: "llama_body", model: decor)
    } else if context.type == "trader_llama" {
      drawing.layers += try context.equipmentLayers(
        context.baby ? "trader_llama_baby" : "trader_llama", appearance: nil,
        layerType: "llama_body", model: decor)
    }
    return drawing
  }

  // CamelRenderer and CamelModel: the head turned up to 30° either way and pitched −25° to
  // 45°; the saddle on adults, with reins only while ridden.
  static func camel(_ context: MobContext) throws -> MobDrawing {
    var pose = MobPose()
    let yaw = min(max(context.headYaw, -30), 30)
    let pitch = min(max(context.headPitch, -25), 45)
    pose.turn["head"] = [pitch * .pi / 180, yaw * .pi / 180, 0]
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: context.baby ? MobLayers.camelBaby : MobLayers.camel,
          texture: MobContext.texture("entity/camel/camel" + (context.baby ? "_baby" : "")))
      ])
    if !context.baby, let saddle = context.equipment("SADDLE") {
      drawing.layers += try context.equipmentLayers(
        saddle.asset, appearance: saddle.appearance, layerType: "camel_saddle",
        model: MobLayers.camelSaddle)
      if !context.ridden { drawing.pose.hidden.insert("reins") }
    }
    return drawing
  }
}
