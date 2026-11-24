import Foundation
import simd

enum MovingPistonModel {
  static func quads(_ block: Block, snbt: String?, assets: VanillaAssets) throws -> [BakedBlockQuad]
  {
    guard let snbt, let data = try SNBTValue.parse(snbt)["blockState"],
      let name = data["Name"]?.text
    else {
      throw ModelError.invalidAsset("moving piston state")
    }
    if ["minecraft:air", "minecraft:cave_air", "minecraft:void_air"].contains(name) { return [] }
    let root = try SNBTValue.parse(snbt)
    var properties: [String: String] = [:]
    if case .compound(let values) = data["Properties"] {
      properties = values.compactMapValues(\.text)
    }
    let text = root["progress"]?.text ?? "0"
    let progress = min(
      1, max(0, Float(text.trimmingCharacters(in: CharacterSet(charactersIn: "fFdD"))) ?? 0))
    let extending = ["1b", "1", "true"].contains(root["extending"]?.text ?? "")
    let source = ["1b", "1", "true"].contains(root["source"]?.text ?? "")
    let directions: [BlockFace] = [.down, .up, .north, .south, .west, .east]
    let index = Int(root["facing"]?.text ?? "") ?? -1
    let face =
      directions.indices.contains(index)
      ? directions[index]
      : BlockFace(rawValue: block.blockState["facing"] ?? "north") ?? .north
    let offset = face.normal * (extending ? progress - 1 : 1 - progress)
    let baker = BlockModelBaker(assets: assets)
    func bake(_ name: String, _ state: [String: String]) throws -> [BakedBlockQuad] {
      var result: [BakedBlockQuad] = []
      var random = BlockModelRandom(x: block.x, y: block.y, z: block.z)
      for group in try assets.state(name).matching(state) {
        let total = group.values.reduce(0) { $0 + ($1.weight ?? 1) }
        guard total > 0 else { throw ModelError.invalidAsset("moving piston model") }
        var target = random.nextInt(total)
        for variant in group.values {
          target -= variant.weight ?? 1
          if target < 0 {
            result += try baker.bake(variant)
            break
          }
        }
      }
      for i in result.indices { result[i].cull = nil }
      return result
    }
    if source && !extending {
      properties["extended"] = "true"
      let base = try bake(name, properties)
      let head = try bake(
        "minecraft:piston_head",
        [
          "facing": face.rawValue, "type": name.contains("sticky") ? "sticky" : "normal",
          "short": progress >= 0.5 ? "true" : "false",
        ])
      return base + head.transformed { $0 + offset }
    }
    if name == "minecraft:piston_head" { properties["short"] = progress <= 0.5 ? "true" : "false" }
    return try bake(name, properties).transformed { $0 + offset }
  }
}
