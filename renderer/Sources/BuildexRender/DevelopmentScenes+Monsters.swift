import Foundation

extension DevelopmentScenes {
  // Monsters and golems on a stone floor, in rows from north to south, most facing south. Row
  // 1: creepers (one charged, one charged and invisible), spiders (one invisible, showing its
  // eyes) and cave spiders, phantoms of two sizes (one pitched), guardians, the creaking and the
  // breeze. Row 2: silverfish, endermites, slimes and magma cubes of three sizes (one slime
  // invisible), sulfur cubes plain, holding a block or a head, and babies; shulkers of several
  // colours, closed, peeking and open, on the floor, a wall and a ceiling. Row 3: blazes,
  // hoglins and zoglins with babies, striders warm and cold, saddled (one ridden) and babies.
  // Row 4: a ghast, happy ghasts with harnesses (one ridden) and without, and ghastlings. Row 5:
  // iron, snow and copper golems. Row 6: wardens, withers and, south of them, the ender dragon.
  static func monstersScene() -> Scene {
    var scene = Scene(box: [0, 64, 0, 47, 79, 55])
    for x in 0...47 {
      for z in 0...55 { scene.blocks[SIMD3(x, 64, z)] = "minecraft:stone" }
    }
    var n = 0
    func next() -> Int {
      n += 1
      return n
    }
    var mobs: [[String: Any]] = []
    func invisible(_ record: [String: Any]) -> [String: Any] {
      var record = record
      record["invisible"] = true
      return record
    }
    // Row 1.
    mobs.append(mob(next(), "creeper", x: 2.5, z: 3.5))
    mobs.append(mob(next(), "creeper", x: 4.5, z: 3.5, head: 40, pitch: 30, snbt: "{powered:1b}"))
    mobs.append(invisible(mob(next(), "creeper", x: 6.5, z: 3.5, snbt: "{powered:1b}")))
    mobs.append(mob(next(), "spider", x: 9.5, z: 3.5))
    mobs.append(mob(next(), "spider", x: 12.5, z: 3.5, yaw: 45, head: 75, pitch: -20))
    mobs.append(invisible(mob(next(), "spider", x: 15.5, z: 3.5)))
    mobs.append(mob(next(), "cave_spider", x: 18.0, z: 3.5))
    mobs.append(mob(next(), "cave_spider", x: 20.0, z: 3.5, head: -40))
    mobs.append(mob(next(), "phantom", x: 22.5, z: 3.5, snbt: "{size:0}"))
    mobs.append(mob(next(), "phantom", x: 25.5, z: 3.5, yaw: 30, pitch: 20, snbt: "{size:4}"))
    mobs.append(mob(next(), "guardian", x: 28.5, z: 3.5, head: 30, pitch: 20))
    mobs.append(mob(next(), "elder_guardian", x: 32.5, z: 3.5))
    mobs.append(mob(next(), "creaking", x: 36.5, z: 3.5, head: 30, pitch: 20))
    mobs.append(mob(next(), "creaking", x: 38.5, z: 3.5))
    mobs.append(mob(next(), "breeze", x: 40.5, z: 3.5))
    mobs.append(invisible(mob(next(), "breeze", x: 42.5, z: 3.5)))
    // Row 2.
    mobs.append(mob(next(), "silverfish", x: 2.5, z: 9.5))
    mobs.append(mob(next(), "silverfish", x: 3.5, z: 9.5, yaw: 60))
    mobs.append(mob(next(), "endermite", x: 5.0, z: 9.5))
    mobs.append(mob(next(), "slime", x: 7.0, z: 9.5, snbt: "{Size:0}"))
    mobs.append(mob(next(), "slime", x: 8.5, z: 9.5, yaw: 30, snbt: "{Size:1}"))
    mobs.append(mob(next(), "slime", x: 11.0, z: 9.5, snbt: "{Size:3}"))
    mobs.append(invisible(mob(next(), "slime", x: 13.5, z: 9.5, snbt: "{Size:1}")))
    mobs.append(mob(next(), "magma_cube", x: 15.0, z: 9.5, snbt: "{Size:0}"))
    mobs.append(mob(next(), "magma_cube", x: 16.5, z: 9.5, snbt: "{Size:1}"))
    mobs.append(mob(next(), "magma_cube", x: 19.0, z: 9.5, snbt: "{Size:3}"))
    mobs.append(mob(next(), "sulfur_cube", x: 22.0, z: 9.5, snbt: "{Size:1}"))
    mobs.append(
      mob(
        next(), "sulfur_cube", x: 24.0, z: 9.5, snbt: "{Size:1}",
        extra: worn(["BODY": "minecraft:gold_block"])))
    mobs.append(
      mob(
        next(), "sulfur_cube", x: 26.0, z: 9.5, snbt: "{Size:1}",
        extra: worn(["BODY": "minecraft:creeper_head"])))
    mobs.append(mob(next(), "sulfur_cube", x: 28.0, z: 9.5, snbt: "{Size:0}", baby: true))
    mobs.append(
      mob(
        next(), "sulfur_cube", x: 29.5, z: 9.5, snbt: "{Size:0}", baby: true,
        extra: worn(["BODY": "minecraft:oak_log"])))
    mobs.append(mob(next(), "shulker", x: 31.5, z: 9.5, snbt: "{Color:16b,Peek:0b,AttachFace:0b}"))
    mobs.append(
      mob(next(), "shulker", x: 33.5, z: 9.5, head: 30, snbt: "{Color:14b,Peek:30b,AttachFace:0b}"))
    mobs.append(
      mob(next(), "shulker", x: 35.5, z: 9.5, pitch: -20, snbt: "{Color:11b,Peek:100b,AttachFace:0b}"))
    // A shulker on the wall to its north and one under a ceiling.
    scene.blocks[SIMD3(37, 65, 8)] = "minecraft:stone"
    mobs.append(
      mob(next(), "shulker", x: 37.5, z: 9.5, snbt: "{Color:4b,Peek:60b,AttachFace:2b}"))
    scene.blocks[SIMD3(39, 67, 9)] = "minecraft:stone"
    mobs.append(
      mob(
        next(), "shulker", x: 39.5, z: 9.5, snbt: "{Color:0b,Peek:60b,AttachFace:1b}",
        extra: ["y": 66.0]))
    func rider(_ id: Int, _ vehicle: Int, x: Double, y: Double, z: Double, yaw: Float = 0)
      -> [String: Any]
    {
      [
        "id": mobID(id), "type": "minecraft:player", "name": "Rider\(id)", "x": x, "y": y,
        "z": z, "yaw": yaw, "pitch": 0, "bodyYaw": yaw, "pose": "STANDING", "snbt": "{}",
        "textures": [String](), "equipment": [String: String](), "riding": true,
        "vehicle": mobID(vehicle), "mainArm": "RIGHT",
      ]
    }
    func ridden(_ record: [String: Any], by riderID: Int) -> [String: Any] {
      var record = record
      record["passengers"] = [mobID(riderID)]
      return record
    }
    // Row 3.
    mobs.append(mob(next(), "blaze", x: 2.5, z: 16.5))
    mobs.append(mob(next(), "blaze", x: 4.5, z: 16.5, head: 40, pitch: 25))
    mobs.append(mob(next(), "hoglin", x: 7.5, z: 16.5))
    mobs.append(mob(next(), "hoglin", x: 10.5, z: 16.5, yaw: 30, head: -10, pitch: 30))
    mobs.append(mob(next(), "hoglin", x: 13.0, z: 16.5, baby: true))
    mobs.append(mob(next(), "zoglin", x: 15.5, z: 16.5))
    mobs.append(mob(next(), "zoglin", x: 18.0, z: 16.5, baby: true))
    mobs.append(mob(next(), "strider", x: 20.5, z: 16.5, extra: ["cold": false]))
    mobs.append(mob(next(), "strider", x: 22.5, z: 16.5, head: 30, pitch: 20, extra: ["cold": true]))
    let strider = next()
    let striderRider = next()
    mobs.append(
      ridden(
        mob(
          strider, "strider", x: 24.5, z: 16.5, head: 30,
          extra: worn(["SADDLE": "minecraft:saddle"]).merging(["cold": false]) { a, _ in a }),
        by: striderRider))
    mobs.append(rider(striderRider, strider, x: 24.5, y: 66.05, z: 16.5))
    mobs.append(
      mob(next(), "strider", x: 26.5, z: 16.5, extra: worn(["SADDLE": "minecraft:saddle"])))
    mobs.append(mob(next(), "strider", x: 28.0, z: 16.5, baby: true, extra: ["cold": false]))
    mobs.append(mob(next(), "strider", x: 29.5, z: 16.5, baby: true, extra: ["cold": true]))
    // Row 4: a ghast and happy ghasts, one harnessed and ridden, and ghastlings.
    mobs.append(mob(next(), "ghast", x: 4.5, z: 24.5))
    let happy = next()
    let happyRider = next()
    mobs.append(
      ridden(
        mob(happy, "happy_ghast", x: 11.5, z: 24.5, extra: worn(["BODY": "minecraft:blue_harness"])),
        by: happyRider))
    mobs.append(rider(happyRider, happy, x: 11.5, y: 68.4, z: 24.5))
    mobs.append(
      mob(next(), "happy_ghast", x: 17.5, z: 24.5, extra: worn(["BODY": "minecraft:red_harness"])))
    mobs.append(mob(next(), "happy_ghast", x: 23.5, z: 24.5, yaw: 30))
    mobs.append(
      mob(
        next(), "happy_ghast", x: 27.5, z: 24.5, baby: true,
        extra: worn(["BODY": "minecraft:yellow_harness"])))
    mobs.append(mob(next(), "happy_ghast", x: 29.5, z: 24.5, baby: true))
    // Row 5: iron golems at full health and at each crack level, snow golems with and without
    // the pumpkin, copper golems of each weathering, one holding items, one with a block on its
    // antenna and one wearing a head.
    for (i, health) in [100, 70, 45, 20].enumerated() {
      mobs.append(
        mob(
          next(), "iron_golem", x: 2.5 + Double(i) * 2.5, z: 31.5, head: i == 1 ? 35 : nil,
          pitch: i == 1 ? 20 : 0, snbt: "{Health:\(health).0f}"))
    }
    mobs.append(mob(next(), "snow_golem", x: 12.5, z: 31.5, head: 40, snbt: "{Pumpkin:1b}"))
    mobs.append(mob(next(), "snow_golem", x: 14.5, z: 31.5, snbt: "{Pumpkin:0b}"))
    for (i, state) in ["unaffected", "exposed", "weathered", "oxidized"].enumerated() {
      mobs.append(
        mob(
          next(), "copper_golem", x: 16.5 + Double(i) * 1.5, z: 31.5, head: i == 0 ? -40 : nil,
          snbt: "{weather_state:\"\(state)\"}"))
    }
    mobs.append(
      mob(
        next(), "copper_golem", x: 23.0, z: 31.5, snbt: "{weather_state:\"unaffected\"}",
        extra: worn(["HAND": "minecraft:poppy", "OFF_HAND": "minecraft:iron_ingot"])))
    mobs.append(
      mob(
        next(), "copper_golem", x: 24.5, z: 31.5, snbt: "{weather_state:\"exposed\"}",
        extra: worn(["SADDLE": "minecraft:lantern"])))
    mobs.append(
      mob(
        next(), "copper_golem", x: 26.0, z: 31.5, snbt: "{weather_state:\"weathered\"}",
        extra: worn(["HEAD": "minecraft:zombie_head"])))
    // Row 6: wardens (one invisible, showing nothing), withers at full health, with armour and
    // charging after being made, and the ender dragon with yaw -90, its head to the west (the
    // game's dragon faces away from its yaw).
    mobs.append(mob(next(), "warden", x: 3.5, z: 37.5))
    mobs.append(mob(next(), "warden", x: 7.0, z: 37.5, yaw: 20, head: 50, pitch: 25))
    mobs.append(invisible(mob(next(), "warden", x: 10.0, z: 37.5)))
    mobs.append(mob(next(), "wither", x: 14.5, z: 37.5, snbt: "{Health:300.0f}"))
    mobs.append(
      mob(next(), "wither", x: 19.5, z: 37.5, head: 30, pitch: 20, snbt: "{Health:150.0f}"))
    mobs.append(mob(next(), "wither", x: 24.5, z: 37.5, snbt: "{Health:1.0f,Invul:200}"))
    mobs.append(mob(next(), "ender_dragon", x: 26.5, z: 48.5, yaw: -90))
    scene.entities = mobs
    return scene
  }
}
