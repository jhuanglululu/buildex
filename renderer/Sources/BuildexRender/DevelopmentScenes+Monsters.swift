import Foundation

extension DevelopmentScenes {
  // Monsters and golems on a stone floor, in rows from north to south, most facing south. Row
  // 1: creepers (one charged, one charged and invisible), spiders (one invisible, showing its
  // eyes) and cave spiders, phantoms of two sizes (one pitched), guardians, the creaking and the
  // breeze. Row 2: silverfish, endermites, slimes and magma cubes of three sizes (one slime
  // invisible), sulfur cubes plain, holding a block or a head, and babies; shulkers of several
  // colours, closed, peeking and open, on the floor, a wall and a ceiling.
  static func monstersScene() -> Scene {
    var scene = Scene(box: [0, 64, 0, 47, 72, 39])
    for x in 0...47 {
      for z in 0...39 { scene.blocks[SIMD3(x, 64, z)] = "minecraft:stone" }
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
    scene.entities = mobs
    return scene
  }
}
