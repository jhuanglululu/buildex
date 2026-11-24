import simd

enum DisplayEntityModel {
  static func quaternion(_ data: SNBTValue?) -> simd_quatf {
    if let items = data?.items, items.count == 4 {
      let v = items.compactMap(\.number)
      if v.count == 4, v.allSatisfy(\.isFinite) {
        let q = simd_quatf(vector: [v[0], v[1], v[2], v[3]])
        if simd_length(q.vector) > 0 { return q.normalized }
      }
    }
    if let axis = data?["axis"]?.vector, simd_length_squared(axis) > 0,
      let angle = data?["angle"]?.number, angle.isFinite
    {
      return simd_quatf(angle: angle, axis: simd_normalize(axis))
    }
    return simd_quatf(angle: 0, axis: [0, 1, 0])
  }

  static func quads(_ entity: RenderEntity, data: SNBTValue, assets: VanillaAssets) throws
    -> [BakedBlockQuad]
  {
    var result: [BakedBlockQuad]
    switch entity.type {
    case "minecraft:block_display":
      result = try ItemEntityModel.block(
        ItemEntityModel.blockState(data["block_state"]) ?? "minecraft:air", assets: assets)
    case "minecraft:item_display":
      result = try ItemEntityModel.item(
        entity.displayItem ?? data["item"]?["id"]?.text ?? "minecraft:air", assets: assets,
        context: data["item_display"]?.text ?? "none", skin: assets.skins[entity.id],
        appearance: entity.displayAppearance)
    default:
      result = try SignTextModel(assets: assets).displayText(data)
    }
    let transform = data["transformation"]
    let left = quaternion(transform?["left_rotation"])
    let right = quaternion(transform?["right_rotation"])
    let scale = transform?["scale"]?.vector ?? SIMD3(repeating: 1)
    let translation = transform?["translation"]?.vector ?? .zero
    let billboard = data["billboard"]?.text ?? "fixed"
    let yawPitch = EntityModels.rotation([
      billboard == "center" || billboard == "horizontal" ? 0 : entity.pitch * .pi / 180,
      billboard == "center" || billboard == "vertical" ? 0 : -entity.yaw * .pi / 180, 0,
    ])
    var matrix: simd_float4x4?
    if let list = transform?.items, list.count == 16 {
      let values = list.compactMap(\.number)
      if values.count == 16, values.allSatisfy(\.isFinite) {
        matrix = simd_float4x4(
          columns: (
            [values[0], values[4], values[8], values[12]],
            [values[1], values[5], values[9], values[13]],
            [values[2], values[6], values[10], values[14]],
            [values[3], values[7], values[11], values[15]]
          ))
      }
    }
    result = result.transformed { point in
      let local: SIMD3<Float>
      if let matrix {
        let value = matrix * SIMD4(point, 1)
        local = SIMD3(value.x, value.y, value.z)
      } else {
        local = left.act(right.act(point) * scale) + translation
      }
      return yawPitch.act(local) + entity.position
    }
    for i in result.indices {
      if (matrix.map(simd_determinant) ?? (scale.x * scale.y * scale.z)) < 0 {
        result[i].vertices.reverse()
        result[i].uv.reverse()
      }
      result[i].cull = nil
      if data["brightness"]?["block"]?.number == 15 { result[i].emissive = true }
      if let billboard = data["billboard"]?.text, billboard != "fixed" {
        result[i].motion = ModelMotion(
          pivot: entity.position, axis: [0, 1, 0], amplitude: 0,
          period: 1, billboard: true, billboardAxes: billboard)
      }
    }
    return result
  }
}
