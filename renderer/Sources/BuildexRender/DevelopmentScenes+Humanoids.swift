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
    var scene = Scene(box: [0, 64, 0, 41, 70, 31])
    for x in 0...41 {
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
    scene.entities = mobs
    return scene
  }
}
