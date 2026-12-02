import simd

/// Animals that are not farm animals: wolves, cats, ocelots, foxes, pandas, polar bears,
/// armadillos, sniffers, frogs, parrots, bees, bats, turtles, axolotls, tadpoles, fish, squids,
/// dolphins, nautiluses and the undead mounts, adult and baby, from the 26.3 renderers (`WolfRenderer`,
/// `CatRenderer` and the rest) and the `setupAnim` of their models for a mob standing still.
/// Where a model moves with time, the picture is the pose at age 0 (`ageInTicks` 0).
enum AnimalMobs {
  static let drawings: [String: (MobContext) throws -> MobDrawing] = [
    "wolf": wolf, "cat": cat, "ocelot": ocelot, "fox": fox, "panda": panda,
    "polar_bear": polarBear, "armadillo": armadillo, "sniffer": sniffer, "frog": frog,
    "parrot": parrot, "bee": bee, "bat": bat, "turtle": turtle, "axolotl": axolotl,
    "tadpole": tadpole, "cod": cod, "salmon": salmon, "tropical_fish": tropicalFish,
    "pufferfish": pufferfish, "squid": squid, "glow_squid": glowSquid, "dolphin": dolphin,
    "nautilus": nautilus, "zombie_nautilus": zombieNautilus, "skeleton_horse": skeletonHorse,
    "zombie_horse": zombieHorse, "camel_husk": camelHusk,
  ]

  /// LivingEntity.getAgeScale: 0.5 for a baby, 1 for an adult, unless the type sets its own.
  private static func ageScale(_ context: MobContext, baby: Float = 0.5) -> Float {
    context.baby ? baby : 1
  }

  /// A registry variant's name without its namespace (`minecraft:snowy` is `snowy`), or nil.
  private static func variant(_ context: MobContext, _ key: String = "variant") -> String? {
    context.data[key]?.text?.replacingOccurrences(of: "minecraft:", with: "")
  }

  /// A whole number from the record without trapping: nil when absent or not a finite number,
  /// else truncated and clamped to the range of a 32-bit integer, as the game stores them.
  /// Callers still clamp it to the values the game allows.
  private static func integer(_ value: SNBTValue?) -> Int? {
    guard let number = value?.number, number.isFinite else { return nil }
    return Int(min(max(number, -2_147_483_648), 2_147_483_647).rounded(.towardZero))
  }

  /// DyeColor.getTextureDiffuseColor of a dye id (a collar's `CollarColor`); `fallback` when
  /// the id is not a dye.
  private static func dyeColor(_ id: Int?, fallback: Int) -> SIMD3<Float> {
    let index = (0..<16).contains(id ?? -1) ? id! : fallback
    return MobContext.color(BannerModel.dyes[MobContext.dyeNames[index]] ?? 0xFFFFFF)
  }

  /// The texture of a layer: `entity/<path>`.
  private static func texture(_ path: String) -> String { MobContext.texture("entity/" + path) }

  // WolfRenderer, WolfCollarLayer and WolfArmorLayer: the variant's wild, tame or angry
  // texture; the tail at the angle Wolf.getTailAngle gives (a tame wolf's assumes full health,
  // which the record does not hold); the sitting pose for `Sitting`; the dyed collar on a tame
  // wolf; the armour of the body slot on an adult, with its cracks.
  static func wolf(_ context: MobContext) throws -> MobDrawing {
    let files = [
      "pale": "wolf", "spotted": "wolf_spotted", "snowy": "wolf_snowy", "black": "wolf_black",
      "ashen": "wolf_ashen", "rusty": "wolf_rusty", "woods": "wolf_woods",
      "chestnut": "wolf_chestnut", "striped": "wolf_striped",
    ]
    let file = files[variant(context) ?? ""] ?? "wolf"
    let tame = context.entity.tame == true
    let angry = context.entity.angry == true
    let state = tame ? "_tame" : angry ? "_angry" : ""
    let baby = context.baby
    let model = baby ? MobLayers.wolfBaby : MobLayers.wolf
    var pose = MobPose()
    if context.data["Sitting"]?.flag == true {
      // WolfModel.setSittingPose, and the adult's and baby's additions to it.
      let scale = ageScale(context)
      pose.add(model, "body", at: [0, 4 * scale, -2 * scale])
      pose.set(model, "body", x: .pi / 4)
      pose.add(model, "tail", at: [0, 9 * scale, -2 * scale])
      for leg in ["right_hind_leg", "left_hind_leg"] {
        pose.add(model, leg, at: [0, 6.7 * scale, -5 * scale])
        pose.set(model, leg, x: .pi * 3 / 2)
      }
      pose.add(model, "right_front_leg", at: [0.01 * scale, scale, 0])
      pose.add(model, "left_front_leg", at: [-0.01 * scale, scale, 0])
      pose.set(model, "right_front_leg", x: 5.811947)
      pose.set(model, "left_front_leg", x: 5.811947)
      if baby {
        pose.add(model, "body", turn: [-1, 0, 0])
      } else {
        pose.add(model, "upper_body", at: [0, 2, 0])
        pose.set(model, "upper_body", x: .pi * 2 / 5, y: 0)
      }
    }
    pose.set(model, "head", x: context.look.x, y: context.look.y)
    pose.set(model, "tail", x: angry ? 1.5393804 : tame ? 0.55 * .pi : .pi / 5, y: 0)
    var drawing = MobDrawing(
      pose: pose,
      layers: [.init(model: model, texture: texture("wolf/\(file)\(state)" + (baby ? "_baby" : "")))])
    if tame {
      drawing.layers.append(
        .init(
          model: model, texture: texture("wolf/wolf_collar" + (baby ? "_baby" : "")),
          color: dyeColor(integer(context.data["CollarColor"]), fallback: 14),
          order: 1))
    }
    if !baby, let body = context.equipment("BODY") {
      drawing.layers += try context.equipmentLayers(
        body.asset, appearance: body.appearance, layerType: "wolf_body",
        model: MobLayers.wolfArmor)
      // Crackiness.WOLF_ARMOR: cracks below 95 %, 69 % and 32 % of the armour's durability.
      if let damage = body.appearance?.damage, let maxDamage = body.appearance?.maxDamage,
        maxDamage > 0
      {
        let left = (Float(maxDamage) - Float(damage)) / Float(maxDamage)
        let level = left < 0.32 ? "high" : left < 0.69 ? "medium" : left < 0.95 ? "low" : nil
        if let level {
          drawing.layers.append(
            .init(
              model: MobLayers.wolfArmor,
              texture: texture("wolf/wolf_armor_crackiness_\(level)"), order: 2,
              translucent: true, equipment: true))
        }
      }
    }
    return drawing
  }

  /// AdultFelineModel and BabyFelineModel.setupAnim for a cat or ocelot standing still, or
  /// sitting when `sitting`.
  private static func felinePose(_ context: MobContext, model: MobModel, sitting: Bool)
    -> MobPose
  {
    var pose = MobPose()
    pose.set(model, "head", x: context.look.x, y: context.look.y)
    if !sitting {
      if !context.baby { pose.set(model, "body", x: .pi / 2) }
      for leg in ["left_hind_leg", "right_hind_leg", "left_front_leg", "right_front_leg"] {
        pose.set(model, leg, x: 0)
      }
      pose.set(model, "tail2", x: 1.7278761)
    } else if context.baby {
      pose.add(model, "body", at: [0, 1, 0], turn: [-0.43633232, 0, 0])
      pose.add(model, "head", at: [0, 0, 0.75])
      pose.add(model, "tail1", at: [0, 4, -0.9], turn: [0.5454154, 0, 0])
      pose.add(model, "left_hind_leg", at: [0, 0, -0.9])
      pose.add(model, "right_hind_leg", at: [0, 0, -0.9])
    } else {
      pose.set(model, "body", x: .pi / 4)
      pose.add(model, "body", at: [0, -4, 5])
      pose.add(model, "head", at: [0, -3.3, 1])
      pose.add(model, "tail1", at: [0, 8, -2])
      pose.add(model, "tail2", at: [0, 2, -0.8])
      pose.set(model, "tail1", x: 1.7278761)
      pose.set(model, "tail2", x: 2.670354)
      for leg in ["left_front_leg", "right_front_leg"] {
        pose.set(model, leg, x: -.pi / 20)
        pose.add(model, leg, at: [0, 2, -2])
      }
      for leg in ["left_hind_leg", "right_hind_leg"] {
        pose.set(model, leg, x: -.pi / 2)
        pose.add(model, leg, at: [0, 3, -4])
      }
    }
    return pose
  }

  // CatRenderer and CatCollarLayer: the variant's texture, the sitting pose for `Sitting`, and
  // the dyed collar on a tame cat.
  static func cat(_ context: MobContext) throws -> MobDrawing {
    let names = [
      "tabby", "black", "red", "siamese", "british_shorthair", "calico", "persian", "ragdoll",
      "white", "jellie", "all_black",
    ]
    let name = variant(context).flatMap { names.contains($0) ? $0 : nil } ?? "black"
    let baby = context.baby
    let model = baby ? MobLayers.catBaby : MobLayers.cat
    var drawing = MobDrawing(
      pose: felinePose(context, model: model, sitting: context.data["Sitting"]?.flag == true),
      layers: [.init(model: model, texture: texture("cat/cat_\(name)" + (baby ? "_baby" : "")))])
    if context.entity.tame == true {
      drawing.layers.append(
        .init(
          model: baby ? MobLayers.catBabyCollar : MobLayers.catCollar,
          texture: texture("cat/cat_collar" + (baby ? "_baby" : "")),
          color: dyeColor(integer(context.data["CollarColor"]), fallback: 14),
          order: 1))
    }
    return drawing
  }

  // OcelotRenderer: the cat's model and pose with the ocelot's texture.
  static func ocelot(_ context: MobContext) throws -> MobDrawing {
    let model = context.baby ? MobLayers.ocelotBaby : MobLayers.ocelot
    return MobDrawing(
      pose: felinePose(context, model: model, sitting: false),
      layers: [.init(model: model, texture: texture("cat/ocelot" + (context.baby ? "_baby" : "")))])
  }

  // FoxRenderer and FoxModel: the red or snow texture of `Type`, the sleeping texture and pose
  // for `Sleeping`, and the poses for `Crouching` (fully crouched) and `Sitting`. The item in
  // its mouth (the `HAND` slot) as FoxHeldItemLayer draws it.
  static func fox(_ context: MobContext) throws -> MobDrawing {
    let snow = context.data["Type"]?.text == "snow"
    let sleeping = context.data["Sleeping"]?.flag == true
    let crouching = context.data["Crouching"]?.flag == true
    let sitting = context.data["Sitting"]?.flag == true
    let baby = context.baby
    let model = baby ? MobLayers.foxBaby : MobLayers.fox
    let scale = ageScale(context)
    var pose = MobPose()
    if crouching {
      // Fully crouched (Fox.crouchAmount at its most, 5), wiggling as at age 0.
      let crouch: Float = 5
      let wiggle: Float = 0.05
      pose.add(model, "body", at: [0, baby ? crouch / 6 : crouch, 0], turn: [0.10471976, 0, 0])
      pose.set(model, "body", y: wiggle)
      pose.add(model, "head", at: [0, crouch * scale, 0])
      pose.set(model, "right_hind_leg", z: wiggle)
      pose.set(model, "left_hind_leg", z: wiggle)
      pose.set(model, "right_front_leg", z: wiggle / 2)
      pose.set(model, "left_front_leg", z: wiggle / 2)
    } else if sleeping {
      pose.hidden = ["right_hind_leg", "left_hind_leg", "right_front_leg", "left_front_leg"]
      if baby {
        pose.set(model, "body", x: -.pi / 18, z: -.pi / 2)
        pose.add(model, "body", at: [-1, 1, -1])
        pose.set(model, "tail", x: -2.1816616)
        pose.add(model, "tail", at: [-0.7, 0.9, 0.6])
        pose.add(model, "head", at: [-2, 2.8, -4])
      } else {
        pose.set(model, "body", z: -.pi / 2)
        pose.add(model, "body", at: [0, 5, 0])
        pose.set(model, "tail", x: -.pi * 5 / 6)
        pose.add(model, "head", at: [2, 2.99, 0])
      }
    } else if sitting {
      if baby {
        pose.set(model, "body", x: -0.959931)
        pose.add(model, "body", at: [0, 3 * scale, -4.5 * scale])
        pose.add(model, "tail", at: [0, -0.6, -2 * scale])
        pose.set(model, "tail", x: 0.95993114)
        pose.add(model, "head", at: [0, -0.75, 0])
        for (leg, x) in [("right_front_leg", 0.01), ("left_front_leg", -0.01)] as [(String, Float)] {
          pose.set(model, leg, x: -.pi / 12)
          pose.add(model, leg, at: [x, 0, -1])
        }
        for (leg, x) in [("right_hind_leg", 0.01), ("left_hind_leg", -0.01)] as [(String, Float)] {
          pose.add(model, leg, at: [x, 0, -3.75])
        }
      } else {
        pose.set(model, "body", x: .pi / 6)
        pose.add(model, "body", at: [0, -7, 3])
        pose.set(model, "tail", x: .pi / 4)
        pose.add(model, "tail", at: [0, 0, -1])
        pose.add(model, "head", at: [0, -6.5, 2.75])
        pose.set(model, "right_front_leg", x: -.pi / 12)
        pose.set(model, "left_front_leg", x: -.pi / 12)
        for leg in ["right_hind_leg", "left_hind_leg"] {
          pose.set(model, leg, x: -.pi * 5 / 12)
          pose.add(model, leg, at: [0, 4, -0.25])
        }
      }
    }
    if sleeping {
      pose.set(model, "head", x: 0, y: -.pi * 2 / 3, z: 1 / 22)
    } else if !crouching {
      pose.set(model, "head", x: context.look.x, y: context.look.y, z: 0)
    }
    let name = "fox/fox" + (snow ? "_snow" : "") + (sleeping ? "_sleep" : "") + (baby ? "_baby" : "")
    var drawing = MobDrawing(pose: pose, layers: [.init(model: model, texture: texture(name))])
    if context.item("HAND") != nil {
      // FoxHeldItemLayer: from the head's pivot, turned by the look (the record has no head
      // roll, the tilt of an interested fox, so it is 0), to the mouth.
      let head = pose.at["head"] ?? model.part("head")?.at ?? .zero
      var stack = MobPoseStack()
      stack.translate(head.x / 16, head.y / 16, head.z / 16)
      if baby { stack.scale(0.75, 0.75, 0.75) }
      stack.rotate([0, 1, 0], degrees: context.headYaw)
      stack.rotate([1, 0, 0], degrees: context.headPitch)
      switch (baby, sleeping) {
      case (true, true): stack.translate(0.4, 0.26, 0.15)
      case (true, false): stack.translate(0.06, 0.26, -0.5)
      case (false, true): stack.translate(0.46, 0.26, 0.22)
      case (false, false): stack.translate(0.06, 0.27, -0.5)
      }
      stack.rotate([1, 0, 0], degrees: 90)
      if sleeping { stack.rotate([0, 0, 1], degrees: 90) }
      drawing.held += context.itemQuads("HAND", display: "ground", at: stack)
    }
    return drawing
  }

  // PandaRenderer: the texture of the gene Panda.Gene.getVariantFromGenes picks from
  // `MainGene` and `HiddenGene` (a recessive main gene shows only when the hidden one matches).
  static func panda(_ context: MobContext) throws -> MobDrawing {
    let recessive: Set<String> = ["brown", "weak"]
    let genes = recessive.union(["normal", "lazy", "worried", "playful", "aggressive"])
    func gene(_ key: String) -> String {
      let name = context.data[key]?.text ?? "normal"
      return genes.contains(name) ? name : "normal"
    }
    let main = gene("MainGene")
    let shown = recessive.contains(main) && gene("HiddenGene") != main ? "normal" : main
    let baby = context.baby
    let name =
      baby
      ? (shown == "normal" ? "panda_baby" : "\(shown)_panda_baby")
      : (shown == "normal" ? "panda" : "panda_\(shown)")
    let model = baby ? MobLayers.pandaBaby : MobLayers.panda
    var pose = MobPose()
    pose.set(model, "head", x: context.look.x, y: context.look.y, z: 0)
    return MobDrawing(pose: pose, layers: [.init(model: model, texture: texture("panda/\(name)"))])
  }

  // PolarBearRenderer: the head turned by the look; standing up on its hind legs is not drawn.
  static func polarBear(_ context: MobContext) throws -> MobDrawing {
    let model = context.baby ? MobLayers.polarBearBaby : MobLayers.polarBear
    var pose = MobPose()
    pose.set(model, "head", x: context.look.x, y: context.look.y)
    return MobDrawing(
      pose: pose,
      layers: [
        .init(model: model, texture: texture("bear/polarbear" + (context.baby ? "_baby" : "")))
      ])
  }

  // ArmadilloRenderer and ArmadilloModel: the head turned within 32.5° and pitched −22.5° to
  // 25°. Rolled up (`state` "rolling", "scared" or "unrolling") it is the ball with the head
  // and front legs where the roll-up, peek and roll-out animations leave them: for "scared" the
  // end of the peek, for "rolling" the end of the roll-up, for "unrolling" the roll-out's start.
  static func armadillo(_ context: MobContext) throws -> MobDrawing {
    let baby = context.baby
    var model = baby ? MobLayers.armadilloBaby : MobLayers.armadillo
    var pose = MobPose()
    let state = context.data["state"]?.text ?? "idle"
    // Offsets of parts (pivot in pixels, rotation about x in degrees) the animations give, from
    // their keyframes, as `ModelPart.offsetPos` and `offsetRotation` add them.
    let rolled: [String: [String: (SIMD3<Float>, Float)]] =
      baby
      ? [
        "scared": [
          "head": ([0, 1.9, 4.1], -70), "left_front_leg": ([1, -3, 4], -90),
          "right_front_leg": ([-1, -3, 4], -90),
        ],
        "rolling": [
          "body": ([0, 1, -1], 0), "head": ([0, 0.25, 5], -72.5),
          "left_front_leg": ([1, -2, 3], -85), "right_front_leg": ([-1, -2, 3], -85),
        ],
        "unrolling": [
          "head": ([0, 1.9, 5], -50), "left_front_leg": ([1, -2, 2], -90),
          "right_front_leg": ([-1, -2, 2], -90),
        ],
      ]
      : [
        "scared": [
          "head": ([0, -0.1, 5.2], -70), "left_front_leg": ([1, -3, 4], -90),
          "right_front_leg": ([-1, -3, 4], -90),
        ],
        "rolling": [
          "body": ([0, 1, -1], 0), "head": ([0, -2, 7], -72.5),
          "left_front_leg": ([1, -2, 3], -85), "right_front_leg": ([-1, -2, 3], -85),
        ],
        "unrolling": [
          "head": ([0, -1, 5], -50), "left_front_leg": ([1, -2, 2], -90),
          "right_front_leg": ([-1, -2, 2], -90),
        ],
      ]
    if let offsets = rolled[state] {
      // The body's own cubes are skipped (its head stays), the hind legs and tail hidden and
      // the ball shown.
      model = model.withoutCubes(of: "body")
      pose.hidden = ["left_hind_leg", "right_hind_leg", "tail"]
      for (part, offset) in offsets {
        pose.add(model, part, at: offset.0, turn: [offset.1 * .pi / 180, 0, 0])
      }
    } else {
      pose.hidden = ["cube"]
      let pitch = min(max(context.headPitch, -22.5), 25)
      let yaw = min(max(context.headYaw, -32.5), 32.5)
      pose.set(model, "head", x: pitch * .pi / 180, y: yaw * .pi / 180)
    }
    return MobDrawing(
      pose: pose,
      layers: [
        .init(model: model, texture: texture("armadillo/armadillo" + (baby ? "_baby" : "")))
      ])
  }

  // SnifferRenderer: the sniffer's model or the snifflet's with the head turned by the look.
  static func sniffer(_ context: MobContext) throws -> MobDrawing {
    let model = context.baby ? MobLayers.snifferBaby : MobLayers.sniffer
    var pose = MobPose()
    pose.set(model, "head", x: context.look.x, y: context.look.y)
    return MobDrawing(
      pose: pose,
      layers: [
        .init(model: model, texture: texture("sniffer/" + (context.baby ? "snifflet" : "sniffer")))
      ])
  }

  // FrogRenderer and FrogModel: the variant's texture; the croaking throat only shows while
  // croaking. A frog has no baby (its young is the tadpole) and does not turn its head.
  static func frog(_ context: MobContext) throws -> MobDrawing {
    let name = variant(context).flatMap { ["temperate", "warm", "cold"].contains($0) ? $0 : nil }
    var pose = MobPose()
    pose.hidden = ["croaking_body"]
    return MobDrawing(
      pose: pose,
      layers: [
        .init(model: MobLayers.frog, texture: texture("frog/frog_\(name ?? "temperate")"))
      ])
  }

  // ParrotRenderer and ParrotModel: the texture of `Variant` (an id, clamped as the game
  // clamps it), standing with its wings folded or sitting for `Sitting`. A flying parrot is
  // drawn standing (the record does not say it flies). A parrot has no baby.
  static func parrot(_ context: MobContext) throws -> MobDrawing {
    let variants = ["red_blue", "blue", "green", "yellow_blue", "grey"]
    let index = min(max(integer(context.data["Variant"]) ?? 0, 0), variants.count - 1)
    let model = MobLayers.parrot
    var pose = MobPose()
    if context.data["Sitting"]?.flag == true {
      // ParrotModel.prepare for SITTING; the wings keep their folded angle.
      for part in ["head", "tail", "body", "left_wing", "right_wing", "left_leg", "right_leg"] {
        pose.add(model, part, at: [0, 1, 0])
      }
      pose.add(model, "tail", turn: [.pi / 6, 0, 0])
      pose.add(model, "left_leg", turn: [1, 0, 0])
      pose.add(model, "right_leg", turn: [1, 0, 0])
    }
    pose.set(model, "head", x: context.look.x, y: context.look.y)
    pose.set(model, "left_wing", z: -0.0873)
    pose.set(model, "right_wing", z: 0.0873)
    return MobDrawing(
      pose: pose,
      layers: [.init(model: model, texture: texture("parrot/parrot_\(variants[index])"))])
  }

  // BeeRenderer and BeeModel: the texture for `angry` and `HasNectar`, the stinger unless
  // `HasStung`. Drawn flying (the record does not say it stands), as BeeModel poses it at age
  // 0: wings raised, legs tucked, and unless angry the body bobbed up and tilted.
  static func bee(_ context: MobContext) throws -> MobDrawing {
    let baby = context.baby
    let model = baby ? MobLayers.beeBaby : MobLayers.bee
    let angry = context.entity.angry == true
    let nectar = context.data["HasNectar"]?.flag == true
    var pose = MobPose()
    if context.data["HasStung"]?.flag == true { pose.hidden.insert("stinger") }
    let flap: Float = .pi * 0.15
    let rightWingX = model.part("right_wing")?.turn.x ?? 0
    pose.set(model, "right_wing", y: 0, z: flap)
    pose.set(model, "left_wing", x: rightWingX, y: 0, z: -flap)
    for legs in ["front_legs", "middle_legs", "back_legs"] { pose.set(model, legs, x: .pi / 4) }
    if !angry {
      // BeeModel.bobUpAndDown with cos(0) = 1.
      pose.set(model, "bone", x: 0.1 + .pi * 0.025)
      pose.add(model, "bone", at: [0, -0.9, 0])
      pose.set(model, "front_legs", x: -.pi * 0.1 + .pi / 8)
      pose.set(model, "back_legs", x: -.pi * 0.05 + .pi / 4)
      if !baby {
        pose.set(model, "left_antenna", x: .pi * 0.03)
        pose.set(model, "right_antenna", x: .pi * 0.03)
      }
    }
    let name = "bee/bee" + (angry ? "_angry" : "") + (nectar ? "_nectar" : "") + (baby ? "_baby" : "")
    return MobDrawing(pose: pose, layers: [.init(model: model, texture: texture(name))])
  }

  // BatRenderer and BatModel: hanging upside down with folded wings when `BatFlags` has its
  // resting bit, the head turned by the look; else flying, as the resting and flying
  // animations pose it at their start.
  static func bat(_ context: MobContext) throws -> MobDrawing {
    let model = MobLayers.bat
    var pose = MobPose()
    let flags = integer(context.data["BatFlags"]) ?? 0
    let degrees: Float = .pi / 180
    if flags & 1 != 0 {
      pose.add(model, "body", at: [0, -0.5, 0], turn: [180 * degrees, 0, 0])
      pose.add(model, "head", at: [0, -0.5, 0])
      pose.set(model, "head", x: .pi, y: context.headYaw * degrees)
      pose.add(model, "left_wing", at: [0, 0, 1], turn: [0, 10 * degrees, 0])
      pose.add(model, "right_wing", at: [0, 0, 1], turn: [0, -10 * degrees, 0])
      pose.add(model, "left_wing_tip", turn: [0, 120 * degrees, 0])
      pose.add(model, "right_wing_tip", turn: [0, -120 * degrees, 0])
    } else {
      pose.add(model, "body", turn: [40 * degrees, 0, 0])
      pose.add(model, "feet", turn: [10 * degrees, 0, 0])
      pose.add(model, "left_wing", turn: [0, -85 * degrees, 0])
      pose.add(model, "right_wing", turn: [0, 85 * degrees, 0])
      pose.add(model, "left_wing_tip", turn: [0, -10.5 * degrees, 0])
      pose.add(model, "right_wing_tip", turn: [0, 10.5 * degrees, 0])
    }
    return MobDrawing(pose: pose, layers: [.init(model: model, texture: texture("bat/bat"))])
  }

  // TurtleRenderer and TurtleModel: the head turned by the look; an adult with `has_egg`
  // shows its egg belly and stands a pixel higher.
  static func turtle(_ context: MobContext) throws -> MobDrawing {
    let baby = context.baby
    let model = baby ? MobLayers.turtleBaby : MobLayers.turtle
    var pose = MobPose()
    pose.set(model, "head", x: context.look.x, y: context.look.y)
    if !baby, context.data["has_egg"]?.flag == true {
      pose.at["root"] = model.root.at - [0, 1, 0]
    } else {
      pose.hidden.insert("egg_belly")
    }
    return MobDrawing(
      pose: pose,
      layers: [.init(model: model, texture: texture("turtle/turtle" + (baby ? "_baby" : "")))])
  }

  // AxolotlRenderer, AdultAxolotlModel and BabyAxolotlModel: the texture of `Variant` (an id;
  // others are the default, lucy). Drawn hovering still in water (the record does not say
  // whether it is in water), as the models pose it at age 0: the adult's body turned by the
  // head's yaw with the hovering pose and its legs mirrored, the baby in its idle underwater
  // animation's first frame.
  static func axolotl(_ context: MobContext) throws -> MobDrawing {
    let variants = ["lucy", "wild", "gold", "cyan", "blue"]
    let id = integer(context.data["Variant"]) ?? 0
    let name = variants[(0..<variants.count).contains(id) ? id : 0]
    let baby = context.baby
    let model = baby ? MobLayers.axolotlBaby : MobLayers.axolotl
    var pose = MobPose()
    let degrees: Float = .pi / 180
    if baby {
      // BabyAxolotlAnimation.IDLE_UNDERWATER at its start.
      pose.add(model, "body", turn: [-8.9 * degrees, 0, 0])
      pose.add(model, "head", turn: [11.7 * degrees, 0, 0])
      pose.add(model, "left_gills", turn: [0, -25.6 * degrees, 0])
      pose.add(model, "right_gills", turn: [0, 23 * degrees, 0])
      pose.add(model, "top_gills", turn: [-19.2 * degrees, 0, 0])
      pose.add(
        model, "left_front_leg", at: [-0.15, 0.4, 0.3], turn: [0, 20 * degrees, 50 * degrees])
      pose.add(
        model, "left_hind_leg", at: [0, 0.5, 0],
        turn: [-135 * degrees, -50 * degrees, -330 * degrees])
      pose.add(
        model, "right_front_leg", at: [0.15, 0.3391, 0.0876],
        turn: [-5 * degrees, -20 * degrees, -55 * degrees])
      pose.add(
        model, "right_hind_leg", at: [0, 0.4, 0], turn: [60 * degrees, -60 * degrees, 15 * degrees])
      pose.add(model, "tail", turn: [0, 15 * degrees, 0])
    } else {
      // AdultAxolotlModel.setupWaterHoveringAnimation with cos 1 and sin 0, then
      // applyMirrorLegRotations: the right legs add the left ones' angles, y and z negated.
      pose.add(model, "body", turn: [-0.075, context.look.y, 0])
      pose.add(model, "head", turn: [0.075, 0, 0])
      pose.add(model, "top_gills", turn: [0.2, 0, 0])
      pose.add(model, "left_gills", turn: [0, -0.49, 0])
      pose.add(model, "right_gills", turn: [0, 0.49, 0])
      pose.add(model, "left_hind_leg", turn: [.pi * 3 / 4 - 0.11, 0.47123894, 1.7278761])
      pose.add(model, "left_front_leg", turn: [.pi / 4 - 0.2, 2.042035, 0])
      pose.add(model, "tail", turn: [0, 0.5, 0])
      for side in ["hind", "front"] {
        let left = pose.turn["left_\(side)_leg"] ?? .zero
        pose.add(model, "right_\(side)_leg", turn: [left.x, -left.y, -left.z])
      }
    }
    return MobDrawing(
      pose: pose,
      layers: [
        .init(model: model, texture: texture("axolotl/axolotl_\(name)" + (baby ? "_baby" : "")))
      ])
  }

  // TadpoleRenderer: swimming in water, its tail straight at age 0.
  static func tadpole(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(layers: [.init(model: MobLayers.tadpole, texture: texture("tadpole/tadpole"))])
  }

  // CodRenderer: swimming in water, straight at age 0.
  static func cod(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(layers: [.init(model: MobLayers.cod, texture: texture("fish/cod"))])
  }

  // SalmonRenderer: the small, medium or large model of `type`; medium for any other value.
  static func salmon(_ context: MobContext) throws -> MobDrawing {
    let model: MobModel
    switch context.data["type"]?.text {
    case "small": model = MobLayers.salmonSmall
    case "large": model = MobLayers.salmonLarge
    default: model = MobLayers.salmon
    }
    return MobDrawing(layers: [.init(model: model, texture: texture("fish/salmon"))])
  }

  // TropicalFishRenderer and TropicalFishPatternLayer: `Variant` packs the shape (low byte:
  // 0 small, 1 large), the pattern (next byte, 0 to 5), the body's dye (third byte) and the
  // pattern's dye (high byte). The body texture is tinted with the body's dye, the pattern drawn
  // over it in the pattern's dye. A shape and pattern the game does not have is its default,
  // kob (small, pattern 1); a dye id that is not a dye is white.
  static func tropicalFish(_ context: MobContext) throws -> MobDrawing {
    let packed = integer(context.data["Variant"]) ?? 0
    var shape = packed & 0xFF
    var pattern = (packed >> 8) & 0xFF
    if shape > 1 || pattern > 5 {
      (shape, pattern) = (0, 0)
    }
    let large = shape == 1
    let letter = large ? "b" : "a"
    return MobDrawing(layers: [
      .init(
        model: large ? MobLayers.tropicalFishLarge : MobLayers.tropicalFishSmall,
        texture: texture("fish/tropical_\(letter)"),
        color: dyeColor((packed >> 16) & 0xFF, fallback: 0)),
      .init(
        model: large ? MobLayers.tropicalFishLargePattern : MobLayers.tropicalFishSmallPattern,
        texture: texture("fish/tropical_\(letter)_pattern_\(pattern + 1)"),
        color: dyeColor((packed >> 24) & 0xFF, fallback: 0), order: 1),
    ])
  }

  // PufferfishRenderer: the small, medium or big model of `PuffState` (0, 1, anything else),
  // raised 0.08 blocks and with its fins as at age 0.
  static func pufferfish(_ context: MobContext) throws -> MobDrawing {
    let state = integer(context.data["PuffState"]) ?? 0
    let model =
      state == 0
      ? MobLayers.pufferfishSmall : state == 1 ? MobLayers.pufferfishMedium : MobLayers.pufferfishBig
    var pose = MobPose()
    let fins = state == 0 ? ("right_fin", "left_fin") : ("right_blue_fin", "left_blue_fin")
    pose.set(model, fins.0, z: -0.2)
    pose.set(model, fins.1, z: 0.2)
    return MobDrawing(
      pose: pose,
      layers: [.init(model: model.raised(blocks: 0.08), texture: texture("fish/pufferfish"))])
  }

  /// SquidRenderer.setupRotations for a squid upright in still water (its body tilts and its
  /// tentacles swing only while it moves): 0.7 blocks down, 0.35 for a baby.
  private static func squidModel(_ context: MobContext, adult: MobModel, baby: MobModel)
    -> MobModel
  {
    context.baby ? baby.raised(blocks: 0.25 - 0.6) : adult.raised(blocks: 0.5 - 1.2)
  }

  // SquidRenderer: upright, tentacles straight down.
  static func squid(_ context: MobContext) throws -> MobDrawing {
    MobDrawing(layers: [
      .init(
        model: squidModel(context, adult: MobLayers.squid, baby: MobLayers.squidBaby),
        texture: texture("squid/squid" + (context.baby ? "_baby" : "")))
    ])
  }

  // GlowSquidRenderer: the squid with its own texture, lit at full brightness as the game
  // lights it while it glows (the record does not hold `DarkTicksRemaining`, the time it stays
  // dark after being hurt).
  static func glowSquid(_ context: MobContext) throws -> MobDrawing {
    let model = squidModel(context, adult: MobLayers.glowSquid, baby: MobLayers.glowSquidBaby)
    let name = texture("squid/glow_squid" + (context.baby ? "_baby" : ""))
    _ = try context.assets.texture(name)
    var drawing = MobDrawing()
    drawing.extra = model.quads(texture: name).map { quad in
      var bright = quad
      bright.emissive = true
      return bright
    }
    return drawing
  }

  // DolphinRenderer and DolphinModel: the whole body turned by the look; the item it carries
  // (the `HAND` slot) in front of its snout, as DolphinCarryingItemLayer draws it.
  static func dolphin(_ context: MobContext) throws -> MobDrawing {
    let model = context.baby ? MobLayers.dolphinBaby : MobLayers.dolphin
    var pose = MobPose()
    pose.set(model, "body", x: context.look.x, y: context.look.y)
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(model: model, texture: texture("dolphin/dolphin" + (context.baby ? "_baby" : "")))
      ])
    if context.item("HAND") != nil {
      // DolphinCarryingItemLayer: a block in front and below, moved with the pitch only.
      let pitch = context.headPitch
      let share = abs(pitch) / 60
      var stack = MobPoseStack()
      if pitch < 0 {
        stack.translate(0, 1 - share * 0.5, -1 + share * 0.5)
      } else {
        stack.translate(0, 1 + share * 0.8, -1 + share * 0.2)
      }
      drawing.held += context.itemQuads("HAND", display: "ground", at: stack)
    }
    return drawing
  }

  /// NautilusModel.setupAnim: the body turned by the look, at most 10° each way (its idle swim
  /// animation is still at age 0); and the armour of the body slot and the saddle on an adult.
  private static func nautilusDrawing(
    _ context: MobContext, model: MobModel, texture name: String, baby: Bool
  ) throws -> MobDrawing {
    var pose = MobPose()
    let pitch = min(max(context.headPitch, -10), 10) * .pi / 180
    let yaw = min(max(context.headYaw, -10), 10) * .pi / 180
    pose.set(model, "body", x: pitch, y: yaw)
    var drawing = MobDrawing(pose: pose, layers: [.init(model: model, texture: texture(name))])
    guard !baby else { return drawing }
    if let body = context.equipment("BODY") {
      drawing.layers += try context.equipmentLayers(
        body.asset, appearance: body.appearance, layerType: "nautilus_body",
        model: MobLayers.nautilusArmor)
    }
    if let saddle = context.equipment("SADDLE") {
      drawing.layers += try context.equipmentLayers(
        saddle.asset, appearance: saddle.appearance, layerType: "nautilus_saddle",
        model: MobLayers.nautilusSaddle)
    }
    return drawing
  }

  // NautilusRenderer: the nautilus or its baby, with armour and saddle on adults.
  static func nautilus(_ context: MobContext) throws -> MobDrawing {
    try nautilusDrawing(
      context, model: context.baby ? MobLayers.nautilusBaby : MobLayers.nautilus,
      texture: "nautilus/nautilus" + (context.baby ? "_baby" : ""), baby: context.baby)
  }

  // ZombieNautilusRenderer: the `variant` "warm" has the coral model and texture (its corals
  // hidden under armour), any other the plain one. It has no baby.
  static func zombieNautilus(_ context: MobContext) throws -> MobDrawing {
    let warm = variant(context) == "warm"
    var drawing = try nautilusDrawing(
      context, model: warm ? MobLayers.zombieNautilusCoral : MobLayers.zombieNautilus,
      texture: warm ? "nautilus/zombie_nautilus_coral" : "nautilus/zombie_nautilus", baby: false)
    if context.entity.equipment["BODY"] != nil { drawing.pose.hidden.insert("corals") }
    return drawing
  }

  // UndeadHorseRenderer: the horse models (HorseModel, BabyHorseModel) posed as
  // AbstractEquineModel poses a horse standing still: the head and neck at 30° plus the pitch,
  // turned by the yaw up to 20° either way, the tail at its offset plus 30°. Adults wear the
  // undead horse armour and their own saddle, with the reins only while ridden.
  private static func undeadHorse(
    _ context: MobContext, adult: MobModel, baby: MobModel, texture name: String,
    saddle: MobModel, saddleLayer: String
  ) throws -> MobDrawing {
    var pose = MobPose()
    let yaw = min(max(context.headYaw, -20), 20) * .pi / 180
    pose.turn["head_parts"] = [.pi / 6 + context.headPitch * .pi / 180, yaw, 0]
    pose.turn["tail"] = [(context.baby ? -.pi / 2 : 0) + .pi / 6, 0, 0]
    var drawing = MobDrawing(
      pose: pose,
      layers: [
        .init(
          model: context.baby ? baby : adult,
          texture: texture("horse/\(name)" + (context.baby ? "_baby" : "")))
      ])
    guard !context.baby else { return drawing }
    if let body = context.equipment("BODY") {
      drawing.layers += try context.equipmentLayers(
        body.asset, appearance: body.appearance, layerType: "horse_body",
        model: MobLayers.undeadHorseArmor, order: 2)
    }
    if let item = context.equipment("SADDLE") {
      drawing.layers += try context.equipmentLayers(
        item.asset, appearance: item.appearance, layerType: saddleLayer, model: saddle, order: 2)
      if !context.ridden {
        drawing.pose.hidden.formUnion(["left_saddle_line", "right_saddle_line"])
      }
    }
    return drawing
  }

  static func skeletonHorse(_ context: MobContext) throws -> MobDrawing {
    try undeadHorse(
      context, adult: MobLayers.skeletonHorse, baby: MobLayers.skeletonHorseBaby,
      texture: "horse_skeleton", saddle: MobLayers.skeletonHorseSaddle,
      saddleLayer: "skeleton_horse_saddle")
  }

  static func zombieHorse(_ context: MobContext) throws -> MobDrawing {
    try undeadHorse(
      context, adult: MobLayers.zombieHorse, baby: MobLayers.zombieHorseBaby,
      texture: "horse_zombie", saddle: MobLayers.zombieHorseSaddle,
      saddleLayer: "zombie_horse_saddle")
  }

  // CamelHuskRenderer: always the adult camel model (the renderer has no baby model) with the
  // camel's head turn (up to 30° either way, pitched −25° to 45°), its own texture and its own
  // saddle, the reins only while ridden. The game skips the saddle on a baby.
  static func camelHusk(_ context: MobContext) throws -> MobDrawing {
    var pose = MobPose()
    let yaw = min(max(context.headYaw, -30), 30)
    let pitch = min(max(context.headPitch, -25), 45)
    pose.turn["head"] = [pitch * .pi / 180, yaw * .pi / 180, 0]
    var drawing = MobDrawing(
      pose: pose,
      layers: [.init(model: MobLayers.camel, texture: texture("camel/camel_husk"))])
    if !context.baby, let saddle = context.equipment("SADDLE") {
      drawing.layers += try context.equipmentLayers(
        saddle.asset, appearance: saddle.appearance, layerType: "camel_husk_saddle",
        model: MobLayers.camelHuskSaddle)
      if !context.ridden { drawing.pose.hidden.insert("reins") }
    }
    return drawing
  }
}

extension MobModel {
  /// The model with part `name`'s own cubes removed and its children kept, as the game's
  /// `ModelPart.skipDraw`.
  fileprivate func withoutCubes(of name: String) -> MobModel {
    func strip(_ part: MobPart) -> MobPart {
      var part = part
      if part.name == name { part.cubes = [] }
      part.children = part.children.map(strip)
      return part
    }
    var model = self
    model.root = strip(root)
    return model
  }

  /// The model moved up by `blocks` (down when negative), as a translation the renderer's
  /// `setupRotations` makes before the model.
  fileprivate func raised(blocks: Float) -> MobModel {
    var model = self
    model.root = MobPart("raised", at: [0, -16 * blocks, 0], children: [root])
    return model
  }
}

extension MobPose {
  /// Adds to part `name`'s pivot and rotation (radians), starting from this pose's value or
  /// else the model's own, as the game's `+=` on a part after `resetPose`.
  fileprivate mutating func add(
    _ model: MobModel, _ name: String, at: SIMD3<Float> = .zero, turn: SIMD3<Float> = .zero
  ) {
    guard let part = model.part(name) else { return }
    if at != .zero { self.at[name] = (self.at[name] ?? part.at) + at }
    if turn != .zero { self.turn[name] = (self.turn[name] ?? part.turn) + turn }
  }

  /// Sets some of part `name`'s rotation angles (radians), keeping the others, as the game's
  /// `xRot =`, `yRot =` and `zRot =`.
  fileprivate mutating func set(
    _ model: MobModel, _ name: String, x: Float? = nil, y: Float? = nil, z: Float? = nil
  ) {
    guard let part = model.part(name) else { return }
    var turn = self.turn[name] ?? part.turn
    if let x { turn.x = x }
    if let y { turn.y = y }
    if let z { turn.z = z }
    self.turn[name] = turn
  }
}
