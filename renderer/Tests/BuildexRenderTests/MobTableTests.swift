import Testing

@testable import BuildexRender

/// The renderer's mob table against Minecraft 26.4.1's mob types. Every type must be either drawn
/// or listed in `MobModels.notYetModelled`, so a type is never left out of pictures without
/// being named, and a type removed from that list must have a drawing.
struct MobTableTests {
  /// Every entity type of the 26.4.1 client jar whose class extends `Mob` (read from the generic
  /// types of `net.minecraft.world.entity.EntityTypes`), with its `MobCategory`: true for
  /// `MONSTER`.
  static let game: [String: Bool] = [
    "allay": false, "armadillo": false, "axolotl": false, "bat": false, "bee": false,
    "blaze": true, "bogged": true, "breeze": true, "camel": false, "camel_husk": true,
    "cat": false, "cave_spider": true, "chicken": false, "cod": false, "copper_golem": false,
    "cow": false, "creaking": true, "creeper": true, "dolphin": false, "donkey": false,
    "drowned": true, "elder_guardian": true, "ender_dragon": true, "enderman": true,
    "endermite": true, "evoker": true, "fox": false, "frog": false, "frostbite": true,
    "ghast": true, "giant": true, "glow_squid": false, "goat": false, "guardian": true, "happy_ghast": false, "hoglin": true,
    "horse": false, "husk": true, "illusioner": true, "iron_golem": false, "llama": false,
    "magma_cube": true, "mooshroom": false, "mule": false, "nautilus": false, "ocelot": false,
    "panda": false, "parched": true, "parrot": false, "phantom": true, "pig": false,
    "piglin": true, "piglin_brute": true, "pillager": true, "polar_bear": false,
    "pufferfish": false, "rabbit": false, "ravager": true, "salmon": false, "sheep": false,
    "shulker": true, "silverfish": true, "skeleton": true, "skeleton_horse": false,
    "slime": true, "sniffer": false, "snow_golem": false, "spider": true, "squid": false,
    "stray": true, "strider": false, "sulfur_cube": true, "tadpole": false,
    "trader_llama": false, "tropical_fish": false, "turtle": false, "vex": true,
    "villager": false, "vindicator": true, "wandering_trader": false, "warden": true,
    "witch": true, "wither": true, "wither_skeleton": true, "wolf": false, "zoglin": true,
    "zombie": true, "zombie_horse": true, "zombie_nautilus": true, "zombie_villager": true,
    "zombified_piglin": true,
  ]

  @Test func everyMobTypeIsDrawnOrListedAsNotYetModelled() {
    let drawn = Set(MobModels.types)
    let waiting = Set(MobModels.notYetModelled)
    #expect(drawn.isDisjoint(with: waiting), "drawn and not yet modelled: \(drawn.intersection(waiting).sorted())")
    #expect(waiting.count == MobModels.notYetModelled.count, "listed twice in notYetModelled")
    let table = drawn.union(waiting)
    let game = Set(Self.game.keys)
    #expect(game.subtracting(table).sorted() == [], "26.4.1 mob types missing from the table")
    #expect(table.subtracting(game).sorted() == [], "types in the table that are not 26.4.1 mobs")
  }

  @Test func monstersAreTheGamesMonsterCategory() {
    let monsters = Set(Self.game.filter(\.value).keys)
    #expect(MobModels.monsters == monsters)
  }
}
