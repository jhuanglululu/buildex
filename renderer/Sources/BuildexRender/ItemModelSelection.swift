import Foundation
import simd

// Mirrors the static branches of vanilla's item model graph. Animation/use progress
// has no live source in a captured snapshot, so its inactive/default branch is used.
enum ItemModelSelection {
  struct Leaf {
    var model: [String: Any]
    var transform: simd_float4x4
  }
  static func leaves(
    _ model: [String: Any], appearance: RenderEntity.ItemAppearance?,
    context: String, depth: Int = 0, parent: simd_float4x4 = matrix_identity_float4x4,
    usingItem: Bool = false, useTicks: Float = 0, crossbowChargeDuration: Float = 25
  ) throws -> [Leaf] {
    guard depth < 32 else { throw ModelError.tooComplex }
    let transform = try parent * matrix(model["transformation"])
    func resolve(_ value: Any?) throws -> [Leaf] {
      guard let child = value as? [String: Any] else { return [] }
      return try leaves(
        child, appearance: appearance, context: context, depth: depth + 1, parent: transform,
        usingItem: usingItem, useTicks: useTicks, crossbowChargeDuration: crossbowChargeDuration)
    }
    let property = model["property"] as? String ?? ""
    let index = max(0, model["index"] as? Int ?? 0)
    switch model["type"] as? String {
    case "minecraft:model", "minecraft:special": return [Leaf(model: model, transform: transform)]
    case "minecraft:empty": return []
    case "minecraft:composite":
      return try (model["models"] as? [[String: Any]] ?? []).flatMap { try resolve($0) }
    case "minecraft:select":
      let value: String?
      switch property {
      case "minecraft:display_context": value = context
      case "minecraft:trim_material": value = appearance?.trimMaterial
      case "minecraft:charge_type": value = appearance?.chargeType ?? "none"
      case "minecraft:block_state":
        let block = Block(
          x: 0, y: 0, z: 0, material: "stone", rawState: appearance?.blockState ?? "minecraft:air")
        value = block.blockState[model["block_state_property"] as? String ?? ""]
      case "minecraft:main_hand": value = context.contains("lefthand") ? "left" : "right"
      case "minecraft:custom_model_data":
        let values = appearance?.customModelData?.strings ?? []
        value = index < values.count ? values[index] : nil
      default: value = nil
      }
      for entry in model["cases"] as? [[String: Any]] ?? [] {
        let matches = entry["when"] as? [String] ?? (entry["when"] as? String).map { [$0] } ?? []
        if let value, matches.contains(value) { return try resolve(entry["model"]) }
      }
      return try resolve(model["fallback"])
    case "minecraft:condition":
      let value: Bool
      switch property {
      case "minecraft:using_item": value = usingItem
      case "minecraft:broken": value = appearance?.broken ?? false
      case "minecraft:has_component":
        value = appearance?.componentTypes?.contains(model["component"] as? String ?? "") == true
      case "minecraft:custom_model_data":
        let values = appearance?.customModelData?.flags ?? []
        value = index < values.count && values[index]
      default: value = false
      }
      return try resolve(model[value ? "on_true" : "on_false"])
    case "minecraft:range_dispatch":
      var value: Float = 0
      switch property {
      case "minecraft:use_duration": value = usingItem ? useTicks : 0
      case "minecraft:crossbow/pull":
        value = usingItem ? useTicks / max(1, crossbowChargeDuration) : 0
      case "minecraft:damage":
        value = Float(appearance?.damage ?? 0)
        if model["normalize"] as? Bool != false {
          value /= Float(max(1, appearance?.maxDamage ?? 1))
        }
      case "minecraft:count": value = Float(appearance?.count ?? 1)
      case "minecraft:custom_model_data":
        let values = appearance?.customModelData?.floats ?? []
        value = index < values.count ? values[index] : 0
      default: break
      }
      value *= (model["scale"] as? NSNumber)?.floatValue ?? 1
      let entries = (model["entries"] as? [[String: Any]] ?? []).sorted {
        (($0["threshold"] as? NSNumber)?.floatValue ?? 0)
          < (($1["threshold"] as? NSNumber)?.floatValue ?? 0)
      }
      let selected = entries.last { (($0["threshold"] as? NSNumber)?.floatValue ?? 0) <= value }
      return try resolve(selected?["model"] ?? model["fallback"])
    default: throw ModelError.invalidAsset("item model type \(model["type"] ?? "unknown")")
    }
  }

  private static func matrix(_ value: Any?) throws -> simd_float4x4 {
    guard let value else { return matrix_identity_float4x4 }
    let data = try SNBTValue.parse(
      String(
        decoding: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
        as: UTF8.self))
    if let list = data.items, list.count == 16 {
      let v = list.compactMap(\.number)
      guard v.count == 16 else { throw ModelError.invalidAsset("item transform") }
      return simd_float4x4(
        columns: (
          [v[0], v[4], v[8], v[12]], [v[1], v[5], v[9], v[13]],
          [v[2], v[6], v[10], v[14]], [v[3], v[7], v[11], v[15]]
        ))
    }
    var translation = matrix_identity_float4x4
    translation.columns.3 = SIMD4(data["translation"]?.vector ?? .zero, 1)
    let scale = data["scale"]?.vector ?? SIMD3<Float>(repeating: 1)
    return translation * simd_float4x4(DisplayEntityModel.quaternion(data["left_rotation"]))
      * simd_float4x4(diagonal: SIMD4(scale, 1))
      * simd_float4x4(DisplayEntityModel.quaternion(data["right_rotation"]))
  }

  static func tint(_ source: [String: Any], appearance: RenderEntity.ItemAppearance?) -> SIMD3<
    Float
  > {
    var color = (source["default"] as? NSNumber)?.intValue ?? 0xFFFFFF
    switch source["type"] as? String {
    case "minecraft:constant": color = (source["value"] as? NSNumber)?.intValue ?? color
    case "minecraft:dye": color = appearance?.dyedColor ?? color
    case "minecraft:potion": color = appearance?.potionColor ?? color
    case "minecraft:firework": color = appearance?.fireworkColor ?? color
    case "minecraft:custom_model_data":
      let index = source["index"] as? Int ?? 0
      let colors = appearance?.customModelData?.colors ?? []
      if index >= 0, index < colors.count { color = colors[index] }
    default: break
    }
    return SIMD3(Float((color >> 16) & 255), Float((color >> 8) & 255), Float(color & 255)) / 255
  }
}
