import Foundation

extension DevelopmentScenes {
  /// A mob's entity record as the plugin writes it: standing on the floor at y 65, its body
  /// and head facing `yaw` unless `head` turns the head, no equipment.
  static func mob(
    _ n: Int, _ type: String, x: Double, z: Double, yaw: Float = 0, head: Float? = nil,
    pitch: Float = 0, snbt: String = "{}", baby: Bool = false, extra: [String: Any] = [:]
  ) -> [String: Any] {
    var record: [String: Any] = [
      "id": mobID(n), "type": "minecraft:" + type, "x": x, "y": 65.0, "z": z,
      "yaw": head ?? yaw, "pitch": pitch, "bodyYaw": yaw, "pose": "STANDING", "snbt": snbt,
      "textures": [String](), "equipment": [String: String](), "equipmentAppearance": [:],
      "riding": false, "mainArm": "RIGHT", "invisible": false, "baby": baby,
    ]
    for (key, value) in extra { record[key] = value }
    return record
  }

  static func mobID(_ n: Int) -> String {
    String(format: "6a1c0d36-94a4-4a8e-9c84-6a3c7a1f%04d", n)
  }

  /// An item appearance as the plugin writes it for a plain item.
  static func plainAppearance(_ item: String, dyed: Int? = nil) -> [String: Any] {
    var appearance: [String: Any] = [
      "textures": [String](), "sherds": [String](), "itemModel": item, "modelRemoved": false,
      "glint": false, "damage": 0, "maxDamage": 0, "count": 1, "broken": false,
      "chargeType": "none", "bannerPatterns": [Any](), "componentTypes": [String](),
    ]
    if let dyed { appearance["dyedColor"] = dyed }
    return appearance
  }

  /// `equipment` and `equipmentAppearance` for items by slot.
  static func worn(_ items: [String: String], dyed: [String: Int] = [:]) -> [String: Any] {
    [
      "equipment": items,
      "equipmentAppearance": items.mapValues { plainAppearance($0, dyed: dyed[$0]) },
    ]
  }

  // Farm animals on a grass floor, in rows from north to south, most facing south: cows of the
  // three variants and mooshrooms; pigs (one saddled, one invisible with a saddle) and sheep
  // (dyed, sheared); chickens and rabbits of every type; horses of every coat with markings,
  // armour and a saddled one ridden by a player, donkeys and mules with chests; goats with and
  // without horns, llamas with a carpet and chests, trader llamas and camels, one ridden. Each
  // row ends with babies. Some heads turn and look down or up.
  static func farmScene() -> Scene {
    var scene = Scene(box: [0, 64, 0, 35, 68, 31])
    for x in 0...35 {
      for z in 0...31 { scene.blocks[SIMD3(x, 64, z)] = "minecraft:grass_block[snowy=false]" }
    }
    var n = 0
    func next() -> Int {
      n += 1
      return n
    }
    var mobs: [[String: Any]] = []
    // Row 1: cows and mooshrooms.
    for (i, variant) in ["temperate", "warm", "cold"].enumerated() {
      mobs.append(
        mob(next(), "cow", x: 2.5 + Double(i) * 3, z: 3.5, snbt: "{variant:\"minecraft:\(variant)\"}"))
    }
    mobs.append(
      mob(next(), "cow", x: 11.5, z: 3.5, head: 40, pitch: 30, snbt: "{variant:\"minecraft:warm\"}"))
    mobs.append(mob(next(), "mooshroom", x: 14.5, z: 3.5, snbt: "{Type:\"red\"}"))
    mobs.append(mob(next(), "mooshroom", x: 17.5, z: 3.5, yaw: 90, snbt: "{Type:\"brown\"}"))
    for (i, variant) in ["temperate", "warm", "cold"].enumerated() {
      mobs.append(
        mob(
          next(), "cow", x: 20.5 + Double(i) * 2, z: 3.5,
          snbt: "{variant:\"minecraft:\(variant)\"}", baby: true))
    }
    mobs.append(mob(next(), "mooshroom", x: 26.5, z: 3.5, snbt: "{Type:\"red\"}", baby: true))
    // Row 2: pigs and sheep.
    for (i, variant) in ["temperate", "warm", "cold"].enumerated() {
      mobs.append(
        mob(next(), "pig", x: 2.5 + Double(i) * 2, z: 8.5, snbt: "{variant:\"minecraft:\(variant)\"}"))
    }
    mobs.append(
      mob(
        next(), "pig", x: 8.5, z: 8.5, head: -30, snbt: "{variant:\"minecraft:temperate\"}",
        extra: worn(["SADDLE": "minecraft:saddle"])))
    var ghost = mob(
      next(), "pig", x: 10.5, z: 8.5, snbt: "{variant:\"minecraft:temperate\"}",
      extra: worn(["SADDLE": "minecraft:saddle"]))
    ghost["invisible"] = true
    mobs.append(ghost)
    mobs.append(mob(next(), "pig", x: 12.5, z: 8.5, snbt: "{variant:\"minecraft:cold\"}", baby: true))
    for (i, wool) in ["{Color:0b}", "{Color:14b}", "{Color:3b,Sheared:1b}", "{Color:0b,Sheared:1b}", "{Color:15b}"].enumerated() {
      mobs.append(mob(next(), "sheep", x: 15.5 + Double(i) * 2, z: 8.5, snbt: wool))
    }
    mobs.append(mob(next(), "sheep", x: 25.5, z: 8.5, snbt: "{Color:6b}", baby: true))
    mobs.append(mob(next(), "sheep", x: 27.5, z: 8.5, snbt: "{Color:0b,Sheared:1b}", baby: true))
    // Row 3: chickens and rabbits.
    for (i, variant) in ["temperate", "warm", "cold"].enumerated() {
      mobs.append(
        mob(
          next(), "chicken", x: 2.5 + Double(i) * 1.5, z: 12.5,
          snbt: "{variant:\"minecraft:\(variant)\"}"))
    }
    for (i, variant) in ["temperate", "warm", "cold"].enumerated() {
      mobs.append(
        mob(
          next(), "chicken", x: 7.5 + Double(i), z: 12.5,
          snbt: "{variant:\"minecraft:\(variant)\"}", baby: true))
    }
    for (i, type) in [0, 1, 2, 3, 4, 5, 99].enumerated() {
      mobs.append(
        mob(
          next(), "rabbit", x: 12.5 + Double(i) * 1.5, z: 12.5, head: i == 0 ? 45 : nil,
          snbt: "{RabbitType:\(type)}"))
    }
    mobs.append(mob(next(), "rabbit", x: 23.5, z: 12.5, snbt: "{RabbitType:0}", baby: true))
    mobs.append(mob(next(), "rabbit", x: 24.5, z: 12.5, snbt: "{RabbitType:4}", baby: true))
    // Row 4: horses, every coat, with markings 0 to 4 in turn.
    for coat in 0..<7 {
      mobs.append(
        mob(
          next(), "horse", x: 2.5 + Double(coat) * 2.5, z: 17.5,
          snbt: "{Variant:\(coat | (coat % 5) << 8)}"))
    }
    let ridden = next()
    let rider = next()
    mobs.append(
      mob(
        ridden, "horse", x: 20.5, z: 17.5, yaw: 30, snbt: "{Variant:3}",
        extra: worn(["SADDLE": "minecraft:saddle", "BODY": "minecraft:iron_horse_armor"])
          .merging(["passengers": [mobID(rider)]]) { _, new in new }))
    mobs.append([
      "id": mobID(rider), "type": "minecraft:player", "name": "Rider", "x": 20.5,
      "y": 65.84375, "z": 17.5, "yaw": 30, "pitch": 0, "bodyYaw": 30, "pose": "STANDING",
      "snbt": "{}", "textures": [String](), "equipment": [String: String](), "riding": true,
      "vehicle": mobID(ridden), "mainArm": "RIGHT",
    ])
    mobs.append(
      mob(
        next(), "horse", x: 23.5, z: 17.5, head: -25, pitch: -20, snbt: "{Variant:1025}",
        extra: worn(["BODY": "minecraft:leather_horse_armor"], dyed: ["minecraft:leather_horse_armor": 0x3366CC])))
    mobs.append(mob(next(), "horse", x: 26.5, z: 17.5, snbt: "{Variant:514}", baby: true))
    // Row 5: donkeys and mules.
    mobs.append(mob(next(), "donkey", x: 2.5, z: 21.5, snbt: "{ChestedHorse:0b}"))
    mobs.append(
      mob(
        next(), "donkey", x: 5.5, z: 21.5, yaw: -45, snbt: "{ChestedHorse:1b}",
        extra: worn(["SADDLE": "minecraft:saddle"])))
    mobs.append(mob(next(), "donkey", x: 8.5, z: 21.5, snbt: "{ChestedHorse:0b}", baby: true))
    mobs.append(mob(next(), "mule", x: 11.5, z: 21.5, snbt: "{ChestedHorse:1b}"))
    mobs.append(
      mob(next(), "mule", x: 14.5, z: 21.5, extra: worn(["SADDLE": "minecraft:saddle"])))
    mobs.append(mob(next(), "mule", x: 17.5, z: 21.5, snbt: "{ChestedHorse:0b}", baby: true))
    // Row 6: goats, llamas, trader llamas, camels.
    mobs.append(mob(next(), "goat", x: 2.5, z: 26.5, snbt: "{HasLeftHorn:1b,HasRightHorn:1b}"))
    mobs.append(mob(next(), "goat", x: 4.5, z: 26.5, snbt: "{HasLeftHorn:1b,HasRightHorn:0b}"))
    mobs.append(mob(next(), "goat", x: 6.5, z: 26.5, snbt: "{HasLeftHorn:0b,HasRightHorn:0b}"))
    mobs.append(mob(next(), "goat", x: 8.5, z: 26.5, snbt: "{HasLeftHorn:1b,HasRightHorn:1b}", baby: true))
    for variant in 0..<4 {
      mobs.append(mob(next(), "llama", x: 10.5 + Double(variant) * 2, z: 26.5, snbt: "{Variant:\(variant)}"))
    }
    mobs.append(
      mob(
        next(), "llama", x: 18.5, z: 26.5, yaw: 60, snbt: "{Variant:2,ChestedHorse:1b}",
        extra: worn(["BODY": "minecraft:red_carpet"])))
    mobs.append(mob(next(), "llama", x: 20.5, z: 26.5, snbt: "{Variant:1}", baby: true))
    mobs.append(mob(next(), "trader_llama", x: 22.5, z: 26.5, snbt: "{Variant:0}"))
    mobs.append(mob(next(), "trader_llama", x: 24.5, z: 26.5, snbt: "{Variant:3}", baby: true))
    let camel = next()
    let camelRider = next()
    mobs.append(
      mob(
        camel, "camel", x: 27.5, z: 26.5, head: 20,
        extra: worn(["SADDLE": "minecraft:saddle"])
          .merging(["passengers": [mobID(camelRider)]]) { _, new in new }))
    mobs.append([
      "id": mobID(camelRider), "type": "minecraft:player", "name": "Camel_rider", "x": 27.5,
      "y": 66.4, "z": 27.0, "yaw": 0, "pitch": 0, "bodyYaw": 0, "pose": "STANDING",
      "snbt": "{}", "textures": [String](), "equipment": [String: String](), "riding": true,
      "vehicle": mobID(camel), "mainArm": "RIGHT",
    ])
    mobs.append(mob(next(), "camel", x: 31.5, z: 26.5, yaw: -30))
    mobs.append(mob(next(), "camel", x: 34.0, z: 26.5, baby: true))
    scene.entities = mobs
    return scene
  }
}
