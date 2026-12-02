import simd

/// Animals that are not farm animals: wolves, cats, ocelots, foxes, pandas, polar bears,
/// armadillos, sniffers, frogs, parrots, bees and bats, adult and baby, from the 26.3 renderers (`WolfRenderer`,
/// `CatRenderer` and the rest) and the `setupAnim` of their models for a mob standing still.
/// Where a model moves with time, the picture is the pose at age 0 (`ageInTicks` 0).
enum AnimalMobs {
  static let drawings: [String: (MobContext) throws -> MobDrawing] = [
    "wolf": wolf, "cat": cat, "ocelot": ocelot, "fox": fox, "panda": panda,
    "polar_bear": polarBear, "armadillo": armadillo, "sniffer": sniffer, "frog": frog,
    "parrot": parrot, "bee": bee, "bat": bat,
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
  // its mouth is not drawn.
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
    return MobDrawing(pose: pose, layers: [.init(model: model, texture: texture(name))])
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

  /// Part `name` of the model, as declared.
  fileprivate func part(_ name: String) -> MobPart? {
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
