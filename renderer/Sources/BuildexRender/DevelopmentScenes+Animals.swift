import Foundation

extension DevelopmentScenes {
  /// An item appearance for a damaged item, as the plugin writes it.
  static func damagedAppearance(_ item: String, damage: Int, maxDamage: Int) -> [String: Any] {
    var appearance = plainAppearance(item)
    appearance["damage"] = damage
    appearance["maxDamage"] = maxDamage
    return appearance
  }

  // Animals other than farm animals on a grass floor, in rows from north to south, most facing
  // south, each row ending with babies:
  // 1. wolves of every variant, tame ones with collars, angry, sitting, in armour (whole and
  //    cracked);
  // 2. cats of every variant (tame ones with collars, some sitting) and ocelots;
  // 3. foxes, red and snow, sleeping, sitting and crouching, some with an item in the mouth;
  //    pandas of every gene; polar bears;
  // 4. armadillos standing and rolled up, sniffers and frogs;
  // 5. parrots of every variant, standing and sitting, bees (nectar, angry, stung) and bats;
  // 6. turtles (one with an egg), axolotls of every variant, tadpoles and fish of every kind,
  //    size and puff state, a tropical fish with a `Variant` the game does not have;
  // 7. squids, glow squids, dolphins (some carrying an item), nautiluses and zombie nautiluses,
  //    saddled and armoured;
  // 8. skeleton horses and zombie horses, saddled and armoured, and camel husks, one saddled and
  //    ridden by a player.
  // Some heads turn and look down or up.
  static func animalsScene() -> Scene {
    var scene = Scene(box: [0, 64, 0, 39, 68, 42])
    for x in 0...39 {
      for z in 0...42 { scene.blocks[SIMD3(x, 64, z)] = "minecraft:grass_block[snowy=false]" }
    }
    var n = 1000
    func next() -> Int {
      n += 1
      return n
    }
    var mobs: [[String: Any]] = []
    // Row 1: wolves.
    let wolves = [
      "pale", "spotted", "snowy", "black", "ashen", "rusty", "woods", "chestnut", "striped",
    ]
    for (i, variant) in wolves.enumerated() {
      mobs.append(
        mob(next(), "wolf", x: 1.5 + Double(i) * 1.5, z: 2.5, snbt: "{variant:\"minecraft:\(variant)\"}"))
    }
    mobs.append(
      mob(
        next(), "wolf", x: 15.5, z: 2.5, head: 40, pitch: 25,
        snbt: "{variant:\"minecraft:woods\",CollarColor:11b}", extra: ["tame": true]))
    mobs.append(
      mob(next(), "wolf", x: 17.5, z: 2.5, snbt: "{variant:\"minecraft:pale\"}", extra: ["angry": true]))
    mobs.append(
      mob(
        next(), "wolf", x: 19.5, z: 2.5, snbt: "{variant:\"minecraft:black\",Sitting:1b}",
        extra: ["tame": true]))
    mobs.append(
      mob(
        next(), "wolf", x: 21.5, z: 2.5, yaw: 60, snbt: "{variant:\"minecraft:pale\",CollarColor:5b}",
        extra: worn(["BODY": "minecraft:wolf_armor"]).merging(["tame": true]) { _, new in new }))
    mobs.append(
      mob(
        next(), "wolf", x: 23.5, z: 2.5, snbt: "{variant:\"minecraft:rusty\"}",
        extra: [
          "tame": true, "equipment": ["BODY": "minecraft:wolf_armor"],
          "equipmentAppearance": [
            "BODY": damagedAppearance("minecraft:wolf_armor", damage: 50, maxDamage: 64)
          ],
        ]))
    var dyedArmour = plainAppearance("minecraft:wolf_armor", dyed: 0xB02E26)
    dyedArmour["damage"] = 20
    dyedArmour["maxDamage"] = 64
    mobs.append(
      mob(
        next(), "wolf", x: 25.5, z: 2.5, snbt: "{variant:\"minecraft:snowy\",Sitting:1b}",
        extra: [
          "tame": true, "equipment": ["BODY": "minecraft:wolf_armor"],
          "equipmentAppearance": ["BODY": dyedArmour],
        ]))
    mobs.append(mob(next(), "wolf", x: 27.5, z: 2.5, snbt: "{variant:\"minecraft:pale\"}", baby: true))
    mobs.append(
      mob(
        next(), "wolf", x: 29, z: 2.5, snbt: "{variant:\"minecraft:chestnut\",Sitting:1b}",
        baby: true, extra: ["tame": true]))
    mobs.append(
      mob(
        next(), "wolf", x: 30.5, z: 2.5, snbt: "{variant:\"minecraft:striped\"}", baby: true,
        extra: ["angry": true]))
    // Row 2: cats and ocelots.
    let cats = [
      "tabby", "black", "red", "siamese", "british_shorthair", "calico", "persian", "ragdoll",
      "white", "jellie", "all_black",
    ]
    for (i, variant) in cats.enumerated() {
      let tame = i % 3 == 1
      let sitting = i % 4 == 2
      mobs.append(
        mob(
          next(), "cat", x: 1.5 + Double(i) * 1.5, z: 7.5, head: i == 0 ? 35 : nil,
          snbt: "{variant:\"minecraft:\(variant)\",CollarColor:\(i)b,Sitting:\(sitting ? 1 : 0)b}",
          extra: ["tame": tame]))
    }
    mobs.append(
      mob(next(), "cat", x: 19, z: 7.5, snbt: "{variant:\"minecraft:calico\"}", baby: true))
    mobs.append(
      mob(
        next(), "cat", x: 20.5, z: 7.5, snbt: "{variant:\"minecraft:red\",Sitting:1b}", baby: true,
        extra: ["tame": true]))
    mobs.append(mob(next(), "ocelot", x: 23, z: 7.5, pitch: -20))
    mobs.append(mob(next(), "ocelot", x: 25, z: 7.5, baby: true))
    // Row 3: foxes, pandas and polar bears.
    mobs.append(mob(next(), "fox", x: 1.5, z: 12.5, snbt: "{Type:\"red\"}"))
    mobs.append(mob(next(), "fox", x: 3.5, z: 12.5, head: -30, snbt: "{Type:\"snow\"}"))
    mobs.append(mob(next(), "fox", x: 5.5, z: 12.5, snbt: "{Type:\"red\",Sleeping:1b}"))
    mobs.append(mob(next(), "fox", x: 7.5, z: 12.5, snbt: "{Type:\"snow\",Sitting:1b}"))
    mobs.append(mob(next(), "fox", x: 9.5, z: 12.5, snbt: "{Type:\"red\",Crouching:1b}"))
    mobs.append(mob(next(), "fox", x: 11.5, z: 12.5, snbt: "{Type:\"red\"}", baby: true))
    mobs.append(mob(next(), "fox", x: 12.5, z: 12.5, snbt: "{Type:\"snow\",Sleeping:1b}", baby: true))
    mobs.append(mob(next(), "fox", x: 13.5, z: 12.5, snbt: "{Type:\"red\",Sitting:1b}", baby: true))
    // Foxes with an item in the mouth: standing, looking aside and down, sleeping, sitting.
    mobs.append(
      mob(next(), "fox", x: 1.5, z: 15.5, snbt: "{Type:\"red\"}",
        extra: worn(["HAND": "minecraft:sweet_berries"])))
    mobs.append(
      mob(next(), "fox", x: 3.5, z: 15.5, head: 35, pitch: 25, snbt: "{Type:\"snow\"}",
        extra: worn(["HAND": "minecraft:emerald"])))
    mobs.append(
      mob(next(), "fox", x: 5.5, z: 15.5, snbt: "{Type:\"red\",Sleeping:1b}",
        extra: worn(["HAND": "minecraft:feather"])))
    mobs.append(
      mob(next(), "fox", x: 7.5, z: 15.5, snbt: "{Type:\"red\",Sitting:1b}",
        extra: worn(["HAND": "minecraft:rabbit_foot"])))
    mobs.append(
      mob(next(), "fox", x: 9.5, z: 15.5, snbt: "{Type:\"red\"}", baby: true,
        extra: worn(["HAND": "minecraft:egg"])))
    mobs.append(
      mob(next(), "fox", x: 10.5, z: 15.5, snbt: "{Type:\"snow\",Sleeping:1b}", baby: true,
        extra: worn(["HAND": "minecraft:sweet_berries"])))
    let genes = [
      ("normal", "normal"), ("lazy", "normal"), ("worried", "normal"), ("playful", "normal"),
      ("brown", "brown"), ("weak", "weak"), ("aggressive", "normal"), ("brown", "normal"),
    ]
    for (i, gene) in genes.enumerated() {
      mobs.append(
        mob(
          next(), "panda", x: 16.0 + Double(i) * 2, z: 12.5, head: i == 0 ? 30 : nil,
          snbt: "{MainGene:\"\(gene.0)\",HiddenGene:\"\(gene.1)\"}"))
    }
    mobs.append(
      mob(next(), "panda", x: 32, z: 12.5, snbt: "{MainGene:\"normal\",HiddenGene:\"normal\"}", baby: true))
    mobs.append(
      mob(next(), "panda", x: 33.5, z: 12.5, snbt: "{MainGene:\"weak\",HiddenGene:\"weak\"}", baby: true))
    mobs.append(mob(next(), "polar_bear", x: 36, z: 12.5, pitch: 20))
    mobs.append(mob(next(), "polar_bear", x: 38, z: 12.5, baby: true))
    // Row 4: armadillos, sniffers and frogs.
    for (i, state) in ["idle", "scared", "rolling", "unrolling"].enumerated() {
      mobs.append(
        mob(next(), "armadillo", x: 1.5 + Double(i) * 1.5, z: 18.5, head: i == 0 ? 30 : nil,
          snbt: "{state:\"\(state)\"}"))
    }
    mobs.append(mob(next(), "armadillo", x: 7.5, z: 18.5, snbt: "{state:\"idle\"}", baby: true))
    mobs.append(mob(next(), "armadillo", x: 8.5, z: 18.5, snbt: "{state:\"scared\"}", baby: true))
    mobs.append(mob(next(), "sniffer", x: 12, z: 18.5, head: 25, pitch: 20))
    mobs.append(mob(next(), "sniffer", x: 16, z: 18.5, baby: true))
    for (i, variant) in ["temperate", "warm", "cold"].enumerated() {
      mobs.append(
        mob(next(), "frog", x: 19.5 + Double(i) * 1.5, z: 18.5, snbt: "{variant:\"minecraft:\(variant)\"}"))
    }
    // Row 5: parrots, bees and bats; a resting bat hangs under a stone block.
    for variant in 0..<5 {
      mobs.append(
        mob(next(), "parrot", x: 1.5 + Double(variant), z: 23.5, head: variant == 0 ? 40 : nil,
          snbt: "{Variant:\(variant)}"))
    }
    mobs.append(mob(next(), "parrot", x: 6.5, z: 23.5, snbt: "{Variant:1,Sitting:1b}"))
    let bees: [(String, Bool)] = [
      ("{}", false), ("{HasNectar:1b}", false), ("{}", true), ("{HasNectar:1b}", true),
      ("{HasStung:1b}", false),
    ]
    for (i, bee) in bees.enumerated() {
      mobs.append(
        mob(next(), "bee", x: 9.5 + Double(i) * 1.5, z: 23.5, snbt: bee.0, extra: ["angry": bee.1]))
    }
    mobs.append(mob(next(), "bee", x: 17, z: 23.5, baby: true))
    mobs.append(
      mob(next(), "bee", x: 18, z: 23.5, snbt: "{HasNectar:1b}", baby: true, extra: ["angry": true]))
    mobs.append(mob(next(), "bat", x: 20.5, z: 23.5, extra: ["y": 65.5]))
    scene.blocks[SIMD3(22, 66, 23)] = "minecraft:stone"
    mobs.append(
      mob(next(), "bat", x: 22.5, z: 23.5, head: 30, snbt: "{BatFlags:1b}", extra: ["y": 65.1]))
    // Row 6: turtles, axolotls, tadpoles and fish, the fish swimming a little above the floor.
    mobs.append(mob(next(), "turtle", x: 1.5, z: 28.5, head: 30))
    mobs.append(mob(next(), "turtle", x: 3.5, z: 28.5, snbt: "{has_egg:1b}"))
    mobs.append(mob(next(), "turtle", x: 5, z: 28.5, snbt: "{has_egg:1b}", baby: true))
    for variant in 0..<5 {
      mobs.append(
        mob(next(), "axolotl", x: 6.5 + Double(variant) * 1.2, z: 28.5, head: variant == 0 ? 30 : nil,
          snbt: "{Variant:\(variant)}"))
    }
    mobs.append(mob(next(), "axolotl", x: 12.5, z: 28.5, snbt: "{Variant:4}", baby: true))
    func fish(_ type: String, _ x: Double, _ snbt: String = "{}") {
      mobs.append(mob(next(), type, x: x, z: 28.5, snbt: snbt, extra: ["y": 65.3]))
    }
    fish("tadpole", 14)
    fish("cod", 15)
    for (i, size) in ["small", "medium", "large"].enumerated() {
      fish("salmon", 16.5 + Double(i) * 1.2, "{type:\"\(size)\"}")
    }
    // Kob, sunstreak, flopper, clayfish, betty, and an unknown shape drawn as kob.
    for (i, variant) in [65536, 459_008, 117_440_513, 234_947_841, 918_529, 67_830_537].enumerated() {
      fish("tropical_fish", 20.5 + Double(i), "{Variant:\(variant)}")
    }
    for state in 0..<3 { fish("pufferfish", 27 + Double(state) * 1.3, "{PuffState:\(state)}") }
    // Row 7: squids, dolphins and nautiluses. The squids float high enough for their tentacles
    // to clear the floor.
    mobs.append(mob(next(), "squid", x: 1.5, z: 33.5, extra: ["y": 66.3]))
    mobs.append(mob(next(), "squid", x: 3, z: 33.5, baby: true, extra: ["y": 65.3]))
    mobs.append(mob(next(), "glow_squid", x: 4.5, z: 33.5, extra: ["y": 66.3]))
    mobs.append(mob(next(), "glow_squid", x: 6, z: 33.5, baby: true, extra: ["y": 65.3]))
    mobs.append(mob(next(), "dolphin", x: 8.5, z: 33.5, head: 30, pitch: -20, extra: ["y": 65.3]))
    mobs.append(mob(next(), "dolphin", x: 11, z: 33.5, baby: true, extra: ["y": 65.3]))
    mobs.append(mob(next(), "nautilus", x: 14, z: 33.5))
    mobs.append(
      mob(
        next(), "nautilus", x: 16.5, z: 33.5, head: 30,
        extra: worn(["SADDLE": "minecraft:saddle", "BODY": "minecraft:golden_nautilus_armor"])))
    mobs.append(mob(next(), "nautilus", x: 18.5, z: 33.5, baby: true))
    mobs.append(mob(next(), "zombie_nautilus", x: 21, z: 33.5, snbt: "{variant:\"minecraft:temperate\"}"))
    mobs.append(mob(next(), "zombie_nautilus", x: 23.5, z: 33.5, snbt: "{variant:\"minecraft:warm\"}"))
    mobs.append(
      mob(
        next(), "zombie_nautilus", x: 26, z: 33.5, snbt: "{variant:\"minecraft:warm\"}",
        extra: worn(["SADDLE": "minecraft:saddle", "BODY": "minecraft:iron_nautilus_armor"])))
    // Dolphins carrying an item: level, nose up, nose down, and a baby.
    for (i, (pitch, item, baby)) in [
      (Float(0), "cod", false), (-40, "nautilus_shell", false), (40, "emerald", false),
      (0, "cod", true),
    ].enumerated() {
      mobs.append(
        mob(
          next(), "dolphin", x: 29 + Double(i) * 2.5, z: 33.5, pitch: pitch, baby: baby,
          extra: worn(["HAND": "minecraft:" + item]).merging(["y": 65.3]) { _, new in new }))
    }
    // Row 8: the undead mounts.
    mobs.append(mob(next(), "skeleton_horse", x: 2.5, z: 39.5, head: 20, pitch: 20))
    mobs.append(
      mob(
        next(), "skeleton_horse", x: 5.5, z: 39.5,
        extra: worn(["SADDLE": "minecraft:saddle", "BODY": "minecraft:diamond_horse_armor"])))
    mobs.append(mob(next(), "skeleton_horse", x: 8, z: 39.5, baby: true))
    mobs.append(mob(next(), "zombie_horse", x: 11, z: 39.5))
    mobs.append(
      mob(
        next(), "zombie_horse", x: 14, z: 39.5, yaw: 30,
        extra: worn(["SADDLE": "minecraft:saddle", "BODY": "minecraft:golden_horse_armor"])))
    mobs.append(mob(next(), "zombie_horse", x: 16.5, z: 39.5, baby: true))
    mobs.append(mob(next(), "camel_husk", x: 20, z: 39.5, head: 20, pitch: 20))
    let husk = next()
    let huskRider = next()
    mobs.append(
      mob(
        husk, "camel_husk", x: 24, z: 39.5, extra: worn(["SADDLE": "minecraft:saddle"])
          .merging(["passengers": [mobID(huskRider)]]) { _, new in new }))
    mobs.append([
      "id": mobID(huskRider), "type": "minecraft:player", "name": "Husk_rider", "x": 24.0,
      "y": 66.4, "z": 40.0, "yaw": 0, "pitch": 0, "bodyYaw": 0, "pose": "STANDING",
      "snbt": "{}", "textures": [String](), "equipment": [String: String](), "riding": true,
      "vehicle": mobID(husk), "mainArm": "RIGHT",
    ])
    scene.entities = mobs
    return scene
  }
}
