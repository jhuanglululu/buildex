import Foundation

extension DevelopmentScenes {
  /// The SNBT of a villager's or zombie villager's `VillagerData`.
  static func villagerData(_ type: String, _ profession: String, level: Int = 1) -> String {
    "{VillagerData:{type:\"minecraft:\(type)\",profession:\"minecraft:\(profession)\",level:\(level)}}"
  }

  // Mobs of human shape on a stone floor, in rows from north to south, most facing south.
  // Row 1: villagers of every type, of professions with each kind of hat and of every level,
  // a nitwit, babies, one holding bread, one wearing a carved pumpkin, one a zombie head;
  // wandering traders; zombie villagers of several types and professions, in armour, holding
  // a sword (one left-handed) and babies.
  static func humanoidsScene() -> Scene {
    var scene = Scene(box: [0, 64, 0, 47, 80, 31])
    for x in 0...47 {
      for z in 0...31 { scene.blocks[SIMD3(x, 64, z)] = "minecraft:smooth_stone" }
    }
    var n = 1000
    func next() -> Int {
      n += 1
      return n
    }
    var mobs: [[String: Any]] = []
    // Row 1: villagers.
    let types = ["plains", "desert", "jungle", "savanna", "snow", "swamp", "taiga"]
    let professions = [
      "farmer", "librarian", "butcher", "armorer", "cleric", "fisherman", "shepherd",
    ]
    for (i, type) in types.enumerated() {
      mobs.append(
        mob(
          next(), "villager", x: 1.5 + Double(i) * 1.5, z: 2.5,
          snbt: villagerData(type, professions[i], level: i % 5 + 1)))
    }
    // The butcher's partial hat on a desert (full hat) and a plains (no hat) villager.
    mobs.append(mob(next(), "villager", x: 12.5, z: 2.5, snbt: villagerData("desert", "butcher")))
    mobs.append(mob(next(), "villager", x: 14.0, z: 2.5, snbt: villagerData("snow", "none")))
    mobs.append(mob(next(), "villager", x: 15.5, z: 2.5, snbt: villagerData("plains", "nitwit")))
    mobs.append(
      mob(
        next(), "villager", x: 17.0, z: 2.5, head: 35, pitch: 25,
        snbt: villagerData("taiga", "weaponsmith", level: 5),
        extra: worn(["HAND": "minecraft:bread"])))
    mobs.append(
      mob(
        next(), "villager", x: 18.5, z: 2.5, snbt: villagerData("swamp", "mason", level: 3),
        extra: worn(["HEAD": "minecraft:carved_pumpkin"])))
    mobs.append(
      mob(
        next(), "villager", x: 20.0, z: 2.5, snbt: villagerData("jungle", "cartographer"),
        extra: worn(["HEAD": "minecraft:zombie_head"])))
    for (i, type) in ["plains", "desert", "snow"].enumerated() {
      mobs.append(
        mob(
          next(), "villager", x: 21.5 + Double(i), z: 2.5, snbt: villagerData(type, "farmer"),
          baby: true))
    }
    mobs.append(
      mob(
        next(), "villager", x: 24.5, z: 2.5, snbt: villagerData("savanna", "none"), baby: true,
        extra: worn(["HAND": "minecraft:wheat"])))
    mobs.append(mob(next(), "wandering_trader", x: 26.5, z: 2.5))
    mobs.append(
      mob(
        next(), "wandering_trader", x: 28.0, z: 2.5, yaw: 30,
        extra: worn(["HAND": "minecraft:milk_bucket"])))
    mobs.append(
      mob(next(), "zombie_villager", x: 30.0, z: 2.5, snbt: villagerData("plains", "librarian")))
    mobs.append(
      mob(
        next(), "zombie_villager", x: 31.5, z: 2.5, snbt: villagerData("desert", "fletcher"),
        extra: worn(["HEAD": "minecraft:diamond_helmet", "CHEST": "minecraft:iron_chestplate"])))
    mobs.append(
      mob(
        next(), "zombie_villager", x: 33.0, z: 2.5, head: -30,
        snbt: villagerData("snow", "toolsmith", level: 4),
        extra: worn(["HAND": "minecraft:iron_sword", "LEGS": "minecraft:golden_leggings"])))
    var leftHanded = mob(
      next(), "zombie_villager", x: 34.5, z: 2.5, snbt: villagerData("swamp", "leatherworker"),
      extra: worn(["HAND": "minecraft:iron_shovel", "FEET": "minecraft:leather_boots"]))
    leftHanded["mainArm"] = "LEFT"
    mobs.append(leftHanded)
    mobs.append(
      mob(
        next(), "zombie_villager", x: 36.0, z: 2.5, snbt: villagerData("jungle", "none"),
        baby: true))
    mobs.append(
      mob(
        next(), "zombie_villager", x: 37.0, z: 2.5, snbt: villagerData("taiga", "none"),
        baby: true,
        extra: worn(["HAND": "minecraft:stone_sword", "HEAD": "minecraft:iron_helmet"])))
    // Row 2: zombies, husks, drowned and frostbites.
    mobs.append(mob(next(), "zombie", x: 1.5, z: 7.5))
    mobs.append(
      mob(
        next(), "zombie", x: 3.5, z: 7.5, head: 30, pitch: -20,
        extra: worn([
          "HEAD": "minecraft:iron_helmet", "CHEST": "minecraft:iron_chestplate",
          "LEGS": "minecraft:iron_leggings", "FEET": "minecraft:iron_boots",
          "HAND": "minecraft:iron_sword",
        ])))
    var dressed = mob(
      next(), "zombie", x: 5.5, z: 7.5,
      extra: worn(
        [
          "HEAD": "minecraft:leather_helmet", "CHEST": "minecraft:leather_chestplate",
          "LEGS": "minecraft:leather_leggings", "FEET": "minecraft:leather_boots",
          "OFF_HAND": "minecraft:shield",
        ],
        dyed: [
          "minecraft:leather_helmet": 0xB02E26, "minecraft:leather_chestplate": 0x3C44AA,
          "minecraft:leather_leggings": 0x3C44AA,
        ]))
    var appearances = dressed["equipmentAppearance"] as! [String: [String: Any]]
    appearances["CHEST"]?["trimMaterial"] = "minecraft:gold"
    appearances["CHEST"]?["trimPattern"] = "minecraft:sentry"
    dressed["equipmentAppearance"] = appearances
    mobs.append(dressed)
    var shiny = mob(
      next(), "zombie", x: 7.5, z: 7.5,
      extra: worn([
        "CHEST": "minecraft:diamond_chestplate", "FEET": "minecraft:netherite_boots",
        "HAND": "minecraft:iron_spear", "HEAD": "minecraft:turtle_helmet",
      ]))
    appearances = shiny["equipmentAppearance"] as! [String: [String: Any]]
    appearances["CHEST"]?["glint"] = true
    shiny["equipmentAppearance"] = appearances
    mobs.append(shiny)
    var lefty = mob(
      next(), "zombie", x: 9.5, z: 7.5,
      extra: worn([
        "HAND": "minecraft:golden_axe", "OFF_HAND": "minecraft:torch",
        "LEGS": "minecraft:chainmail_leggings", "HEAD": "minecraft:creeper_head",
      ]))
    lefty["mainArm"] = "LEFT"
    mobs.append(lefty)
    var ghost = mob(
      next(), "zombie", x: 11.5, z: 7.5,
      extra: worn([
        "HEAD": "minecraft:golden_helmet", "CHEST": "minecraft:copper_chestplate",
        "HAND": "minecraft:stone_shovel",
      ]))
    ghost["invisible"] = true
    mobs.append(ghost)
    var jockey = mob(next(), "zombie", x: 13.5, z: 7.5, baby: true)
    jockey["riding"] = true
    jockey["y"] = 65.5
    mobs.append(jockey)
    mobs.append(mob(next(), "zombie", x: 15.0, z: 7.5, baby: true))
    mobs.append(
      mob(
        next(), "zombie", x: 16.5, z: 7.5, baby: true,
        extra: worn(["HAND": "minecraft:iron_sword", "CHEST": "minecraft:iron_chestplate"])))
    mobs.append(
      mob(
        next(), "zombie", x: 18.0, z: 7.5, baby: true,
        extra: worn(["HEAD": "minecraft:leather_helmet", "FEET": "minecraft:diamond_boots"])))
    mobs.append(mob(next(), "husk", x: 20.0, z: 7.5))
    mobs.append(
      mob(
        next(), "husk", x: 22.0, z: 7.5,
        extra: worn(["HAND": "minecraft:iron_shovel", "HEAD": "minecraft:chainmail_helmet"])))
    mobs.append(mob(next(), "husk", x: 23.5, z: 7.5, baby: true))
    mobs.append(mob(next(), "drowned", x: 25.5, z: 7.5))
    mobs.append(
      mob(
        next(), "drowned", x: 27.5, z: 7.5, yaw: -30,
        extra: worn(["HAND": "minecraft:trident", "OFF_HAND": "minecraft:nautilus_shell"])))
    mobs.append(
      mob(
        next(), "drowned", x: 29.5, z: 7.5, extra: worn(["HAND": "minecraft:fishing_rod"])))
    mobs.append(mob(next(), "drowned", x: 31.0, z: 7.5, baby: true))
    mobs.append(
      mob(
        next(), "drowned", x: 32.5, z: 7.5, baby: true,
        extra: worn(["HEAD": "minecraft:iron_helmet", "LEGS": "minecraft:golden_leggings"])))
    // A drowned holding an item the renderer cannot draw (heavy_core) is drawn without it.
    mobs.append(
      mob(next(), "drowned", x: 34.0, z: 7.5, extra: worn(["HAND": "minecraft:heavy_core"])))
    // A player and an armour stand with tridents, to compare with the drowned's.
    var tridentPlayer = mob(
      next(), "player", x: 36.0, z: 7.5, yaw: -30, extra: worn(["HAND": "minecraft:trident"]))
    tridentPlayer["name"] = "Trident"
    mobs.append(tridentPlayer)
    mobs.append(
      mob(next(), "armor_stand", x: 38.0, z: 7.5, extra: worn(["OFF_HAND": "minecraft:trident"])))
    mobs.append(mob(next(), "frostbite", x: 40.0, z: 7.5))
    mobs.append(
      mob(
        next(), "frostbite", x: 42.0, z: 7.5,
        extra: worn(["HAND": "minecraft:ice_ball", "CHEST": "minecraft:iron_chestplate"])))
    mobs.append(mob(next(), "frostbite", x: 43.5, z: 7.5, baby: true))
    mobs.append(
      mob(
        next(), "frostbite", x: 45.0, z: 7.5, baby: true,
        extra: worn(["HEAD": "minecraft:creeper_head"])))
    // Row 3: skeletons.
    mobs.append(mob(next(), "skeleton", x: 1.5, z: 12.5, extra: worn(["HAND": "minecraft:bow"])))
    mobs.append(
      mob(
        next(), "skeleton", x: 3.5, z: 12.5, head: -40, pitch: 20,
        extra: worn([
          "HAND": "minecraft:bow", "HEAD": "minecraft:golden_helmet",
          "CHEST": "minecraft:chainmail_chestplate", "LEGS": "minecraft:iron_leggings",
          "FEET": "minecraft:leather_boots",
        ])))
    var leftArcher = mob(
      next(), "skeleton", x: 5.5, z: 12.5,
      extra: worn(["HAND": "minecraft:bow", "HEAD": "minecraft:carved_pumpkin"]))
    leftArcher["mainArm"] = "LEFT"
    mobs.append(leftArcher)
    mobs.append(mob(next(), "stray", x: 7.5, z: 12.5, extra: worn(["HAND": "minecraft:bow"])))
    mobs.append(
      mob(
        next(), "stray", x: 9.5, z: 12.5,
        extra: worn(["HAND": "minecraft:bow", "CHEST": "minecraft:iron_chestplate"])))
    mobs.append(mob(next(), "bogged", x: 11.5, z: 12.5, extra: worn(["HAND": "minecraft:bow"])))
    mobs.append(
      mob(
        next(), "bogged", x: 13.5, z: 12.5, snbt: "{sheared:1b}",
        extra: worn(["HAND": "minecraft:bow"])))
    mobs.append(mob(next(), "parched", x: 15.5, z: 12.5, extra: worn(["HAND": "minecraft:bow"])))
    mobs.append(
      mob(
        next(), "parched", x: 17.5, z: 12.5,
        extra: worn(["HAND": "minecraft:bow", "HEAD": "minecraft:leather_helmet"])))
    mobs.append(
      mob(
        next(), "wither_skeleton", x: 20.0, z: 12.5,
        extra: worn(["HAND": "minecraft:stone_sword"])))
    mobs.append(
      mob(
        next(), "wither_skeleton", x: 22.5, z: 12.5, head: 25,
        extra: worn([
          "HAND": "minecraft:netherite_sword", "HEAD": "minecraft:wither_skeleton_skull",
          "CHEST": "minecraft:netherite_chestplate",
        ])))
    mobs.append(mob(next(), "skeleton", x: 25.0, z: 12.5))
    // Row 4: witches, illagers, a ravager ridden by a pillager, vexes and allays.
    mobs.append(mob(next(), "witch", x: 1.5, z: 17.5))
    mobs.append(
      mob(next(), "witch", x: 3.5, z: 17.5, head: 30, extra: worn(["HAND": "minecraft:potion"])))
    mobs.append(
      mob(next(), "witch", x: 5.5, z: 17.5, extra: worn(["HAND": "minecraft:glass_bottle"])))
    mobs.append(
      mob(next(), "evoker", x: 7.5, z: 17.5, extra: worn(["HAND": "minecraft:totem_of_undying"])))
    mobs.append(
      mob(next(), "vindicator", x: 9.5, z: 17.5, head: -25, pitch: 15,
        extra: worn(["HAND": "minecraft:iron_axe"])))
    mobs.append(
      mob(next(), "vindicator", x: 11.5, z: 17.5, extra: worn(["HEAD": "minecraft:white_banner"])))
    mobs.append(
      mob(next(), "pillager", x: 13.5, z: 17.5, extra: worn(["HAND": "minecraft:crossbow"])))
    mobs.append(
      mob(next(), "pillager", x: 15.5, z: 17.5, head: 30, pitch: -15,
        extra: worn(["HAND": "minecraft:crossbow"])))
    mobs.append(mob(next(), "pillager", x: 17.5, z: 17.5))
    mobs.append(mob(next(), "illusioner", x: 19.5, z: 17.5, extra: worn(["HAND": "minecraft:bow"])))
    var hidden = mob(next(), "illusioner", x: 21.5, z: 17.5)
    hidden["invisible"] = true
    mobs.append(hidden)
    let ravager = next()
    let ravagerRider = next()
    mobs.append(
      mob(ravager, "ravager", x: 25.5, z: 17.5, yaw: 20, head: 40)
        .merging(["passengers": [mobID(ravagerRider)]]) { _, new in new })
    var riding = mob(
      ravagerRider, "pillager", x: 25.5, z: 17.5, yaw: 20, extra: worn(["HAND": "minecraft:crossbow"]))
    riding["y"] = 66.9
    riding["riding"] = true
    riding["vehicle"] = mobID(ravager)
    mobs.append(riding)
    mobs.append(mob(next(), "ravager", x: 30.5, z: 17.5, yaw: -30))
    var vex = mob(next(), "vex", x: 34.0, z: 17.5, extra: worn(["HAND": "minecraft:iron_sword"]))
    vex["y"] = 66.0
    mobs.append(vex)
    var vexLeft = mob(next(), "vex", x: 35.5, z: 17.5, head: 30, extra: worn(["HAND": "minecraft:iron_sword"]))
    vexLeft["y"] = 66.0
    vexLeft["mainArm"] = "LEFT"
    mobs.append(vexLeft)
    mobs.append(mob(next(), "allay", x: 37.0, z: 17.5))
    mobs.append(mob(next(), "allay", x: 38.5, z: 17.5, extra: worn(["HAND": "minecraft:cookie"])))
    mobs.append(
      mob(next(), "allay", x: 40.0, z: 17.5, head: -40, extra: worn(["HAND": "minecraft:diamond"])))
    // Row 5: piglins, piglin brutes, zombified piglins and endermen.
    mobs.append(mob(next(), "piglin", x: 1.5, z: 22.5))
    mobs.append(
      mob(next(), "piglin", x: 3.5, z: 22.5, head: 30, extra: worn(["HAND": "minecraft:golden_sword"])))
    var aiming = mob(
      next(), "piglin", x: 5.5, z: 22.5,
      extra: worn(["HAND": "minecraft:crossbow", "HEAD": "minecraft:golden_helmet"]))
    var aimingLook = aiming["equipmentAppearance"] as! [String: [String: Any]]
    aimingLook["HAND"]?["chargeType"] = "arrow"
    aiming["equipmentAppearance"] = aimingLook
    mobs.append(aiming)
    mobs.append(
      mob(
        next(), "piglin", x: 7.5, z: 22.5,
        extra: worn(["HAND": "minecraft:crossbow", "OFF_HAND": "minecraft:gold_ingot"])))
    var leftAdmirer = mob(
      next(), "piglin", x: 9.5, z: 22.5,
      extra: worn(["OFF_HAND": "minecraft:golden_apple", "CHEST": "minecraft:golden_chestplate"]))
    leftAdmirer["mainArm"] = "LEFT"
    mobs.append(leftAdmirer)
    mobs.append(mob(next(), "piglin", x: 11.0, z: 22.5, baby: true))
    mobs.append(
      mob(next(), "piglin", x: 12.0, z: 22.5, baby: true, extra: worn(["HAND": "minecraft:golden_sword"])))
    mobs.append(
      mob(next(), "piglin_brute", x: 13.5, z: 22.5, extra: worn(["HAND": "minecraft:golden_axe"])))
    mobs.append(mob(next(), "zombified_piglin", x: 15.5, z: 22.5, extra: worn(["HAND": "minecraft:golden_sword"])))
    mobs.append(
      mob(next(), "zombified_piglin", x: 17.0, z: 22.5, baby: true,
        extra: worn(["HEAD": "minecraft:iron_helmet"])))
    mobs.append(mob(next(), "zombified_piglin", x: 18.0, z: 22.5, baby: true))
    mobs.append(mob(next(), "enderman", x: 27.5, z: 22.5))
    mobs.append(
      mob(
        next(), "enderman", x: 30.0, z: 22.5, head: 35, pitch: 20,
        snbt: "{carriedBlockState:{Name:\"minecraft:grass_block\",Properties:{snowy:\"false\"}}}"))
    mobs.append(
      mob(
        next(), "enderman", x: 32.5, z: 22.5, yaw: 45,
        snbt: "{carriedBlockState:{Name:\"minecraft:tnt\",Properties:{unstable:\"false\"}}}"))
    var invisibleEnderman = mob(
      next(), "enderman", x: 35.0, z: 22.5,
      snbt: "{carriedBlockState:{Name:\"minecraft:pumpkin\"}}")
    invisibleEnderman["invisible"] = true
    mobs.append(invisibleEnderman)
    // The giant, at the south end.
    mobs.append(
      mob(
        next(), "giant", x: 20.5, z: 26.5,
        extra: worn(["HAND": "minecraft:iron_sword", "HEAD": "minecraft:iron_helmet"])))
    scene.entities = mobs
    return scene
  }
}
