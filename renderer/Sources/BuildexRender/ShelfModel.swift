import Foundation
import simd

/// Vanilla 26.2 ShelfRenderer: ON_SHELF transform, quarter scale, and bounds alignment.
enum ShelfModel {
  static func quads(
    _ block: Block, snbt: String?, assets: VanillaAssets,
    appearances: [String: RenderEntity.ItemAppearance]? = nil
  ) throws -> [BakedBlockQuad] {
    guard let snbt else { return [] }
    let data = try SNBTValue.parse(snbt)
    let bottom =
      data["align_items_to_bottom"]?.number == 1
      || data["align_items_to_bottom"]?.text == "true"
    let rotation = SpecialBlockModels.yaw(block)
    var result: [BakedBlockQuad] = []
    for item in (data["Items"]?.items ?? []).prefix(3) {
      guard let slot = item["Slot"]?.number, slot >= 0, slot < 3,
        let id = item["id"]?.text
      else { continue }
      let key = String(Int(slot))
      let quads = try ItemEntityModel.item(
        id, assets: assets, context: "on_shelf",
        skin: assets.skins[block.id + ":shelf:" + key],
        appearance: appearances?[key] ?? appearance(item))
      let ys = quads.flatMap(\.vertices).map(\.y)
      guard let minY = ys.min(), let maxY = ys.max() else { continue }
      let offsetY = bottom ? -minY : -(minY + maxY) / 2
      let offset = SIMD3<Float>((slot - 1) * 0.3125, bottom ? -0.25 : 0, -0.25)
      result += quads.transformed {
        rotation.act(($0 + SIMD3(0, offsetY, 0)) * 0.25 + offset) + SIMD3(repeating: 0.5)
      }
    }
    return result
  }

  /// Older snapshots and schematic SNBT have no separately captured appearance payload.
  static func appearance(_ item: SNBTValue) -> RenderEntity.ItemAppearance {
    let components = item["components"]
    let profile = components?["minecraft:profile"]
    let textures = (profile?["properties"]?.items ?? []).compactMap { property -> String? in
      property["name"]?.text == "textures" ? property["value"]?.text : nil
    }
    var result = RenderEntity.ItemAppearance(
      textures: textures, profile: profile?.text ?? profile?["name"]?.text,
      sherds: components?["minecraft:pot_decorations"].map(SpecialBlockModels.potSides) ?? [])
    result.itemModel = components?["minecraft:item_model"]?.text
    result.dyedColor = components?["minecraft:dyed_color"]?.number.map(Int.init)
    let glint = components?["minecraft:enchantment_glint_override"]
    result.glint = glint?.number == 1 || glint?.text == "true"
    result.baseColor = components?["minecraft:base_color"]?.text
    result.bannerPatterns = (components?["minecraft:banner_patterns"]?.items ?? []).compactMap {
      guard let pattern = $0["pattern"]?.text, let color = $0["color"]?.text else { return nil }
      return .init(pattern: pattern, color: color)
    }
    result.count = item["count"]?.number.map(Int.init)
    return result
  }
}
