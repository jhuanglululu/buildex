import simd

enum FluidKind: String {
  case water, lava
}

struct FluidCell {
  var kind: FluidKind
  var level: Int
  var isPure: Bool
  init?(_ block: Block) {
    isPure = ["minecraft:water", "minecraft:lava", "minecraft:bubble_column"].contains(
      block.blockType)
    switch block.blockType {
    case "minecraft:water", "minecraft:bubble_column": kind = .water
    case "minecraft:lava": kind = .lava
    default:
      guard
        block.blockState["waterlogged"] == "true"
          || [
            "minecraft:seagrass", "minecraft:tall_seagrass", "minecraft:kelp",
            "minecraft:kelp_plant",
          ].contains(block.blockType)
      else { return nil }
      kind = .water
    }
    level = isPure ? min(15, max(0, Int(block.blockState["level"] ?? "0") ?? 0)) : 0
  }
  var ownHeight: Float { Float(level >= 8 ? 8 : 8 - level) / 9 }
}
