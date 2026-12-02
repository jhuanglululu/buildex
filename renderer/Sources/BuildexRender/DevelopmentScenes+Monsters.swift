import Foundation

extension DevelopmentScenes {
  // Monsters and golems on a stone floor, in rows from north to south, most facing south. Row
  // 1: creepers (one charged, one charged and invisible), spiders (one invisible, showing its
  // eyes) and cave spiders, phantoms of two sizes (one pitched), guardians, the creaking and the
  // breeze.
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
    scene.entities = mobs
    return scene
  }
}
