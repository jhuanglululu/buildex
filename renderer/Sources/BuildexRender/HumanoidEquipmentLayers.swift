import Foundation
import simd

enum HumanoidEquipmentLayers {
  struct Layer {
    var texture: String
    var color: SIMD3<Float>?
    var glint: Bool
    var order: Int
  }

  static func layers(
    material: String, leggings: Bool, appearance: RenderEntity.ItemAppearance?,
    assets: VanillaAssets
  ) throws -> [Layer] {
    let asset = material == "golden" ? "gold" : material == "turtle" ? "turtle_scute" : material
    let layerType = leggings ? "humanoid_leggings" : "humanoid"
    return try layers(asset: asset, layerType: layerType, appearance: appearance, assets: assets)
  }

  /// The layers equipment asset `asset` (`assets/minecraft/equipment/<asset>.json`) draws for
  /// the game's layer type `layerType` (`humanoid`, `horse_body`, `pig_saddle`...); none when
  /// the asset has no such layer.
  static func layers(
    asset: String, layerType: String, appearance: RenderEntity.ItemAppearance?,
    assets: VanillaAssets
  ) throws -> [Layer] {
    let definition = try json(
      "minecraft:" + asset, directory: "assets/minecraft/equipment", assets: assets)
    let layers = (definition["layers"] as? [String: Any])?[layerType] as? [[String: Any]] ?? []
    var result: [Layer] = []
    for layer in layers {
      guard let name = layer["texture"] as? String else { continue }
      let resource = try BlockResource(name)
      let texture = "\(resource.namespace):entity/equipment/\(layerType)/\(resource.path)"
      var color: SIMD3<Float>?
      if let dye = layer["dyeable"] as? [String: Any] {
        guard let value = appearance?.dyedColor ?? (dye["color_when_undyed"] as? NSNumber)?.intValue
        else { continue }
        color = ItemModelSelection.tint(
          ["type": "minecraft:constant", "value": value], appearance: nil)
      }
      _ = try assets.texture(texture)
      result.append(
        Layer(
          texture: texture, color: color,
          glint: result.isEmpty && appearance?.glint == true, order: result.count + 1))
    }
    // EquipmentLayerRenderer draws the trim over the same armor mesh. Untrimmed armor has foil
    // on its first layer; trimmed armor has it over every layer, the trim included, instead.
    if let pattern = appearance?.trimPattern, let material = appearance?.trimMaterial {
      let patternID = try BlockResource(pattern)
      let materialID = try BlockResource(material)
      let patternData = try json(
        pattern, directory: "data/\(patternID.namespace)/trim_pattern", assets: assets)
      let materialData = try json(
        material, directory: "data/\(materialID.namespace)/trim_material", assets: assets)
      if var textureID = patternData["asset_id"] as? String {
        var palette = materialData["palette_id"] as? String
        // EquipmentClientInfo.TrimOverride: the first match replaces the texture if it names
        // one, and always replaces the palette, leaving none if it names none.
        for override in definition["trim_overrides"] as? [[String: Any]] ?? [] {
          let when = override["when"] as? [String: Any] ?? [:]
          let matches = try [("material", materialID), ("pattern", patternID)].allSatisfy {
            key, id in try (when[key] as? String).map { try BlockResource($0) == id } ?? true
          }
          guard matches else { continue }
          textureID = override["texture"] as? String ?? textureID
          palette = override["palette"] as? String
          break
        }
        let id = try BlockResource(textureID)
        var texture = "\(id.namespace):trims/entity/\(layerType)/\(id.path)"
        if let palette {
          // TrimTexture names a palette by its path below `trim/`.
          let paletteID = try BlockResource(palette)
          guard paletteID.namespace == "minecraft", paletteID.path.hasPrefix("trim/") else {
            throw ModelError.invalidAsset(palette)
          }
          texture += "_" + paletteID.path.dropFirst("trim/".count)
        }
        _ = try assets.texture(texture)
        if appearance?.glint == true {
          for index in result.indices { result[index].glint = true }
        }
        result.append(
          Layer(
            texture: texture, color: nil, glint: appearance?.glint == true,
            order: result.count + 1))
      }
    }
    return result
  }

  private static func json(_ name: String, directory: String, assets: VanillaAssets) throws
    -> [String: Any]
  {
    let id = try BlockResource(name)
    let file = assets.root.appendingPathComponent(directory + "/" + id.path + ".json")
    return try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] ?? [:]
  }
}
