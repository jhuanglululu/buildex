import simd

enum BookBlockModel {
  static func quads(block: Block, tick: Int, assets: VanillaAssets) throws -> [BakedBlockQuad] {
    let enchanting = block.blockType == "minecraft:enchanting_table"
    guard
      enchanting
        || (block.blockType == "minecraft:lectern" && block.blockState["has_book"] == "true")
    else { return [] }
    let texture = "entity/enchantment/enchanting_table_book"
    let openness: Float = enchanting ? 1.25 : 1.5
    let zRotation = simd_quatf(angle: (enchanting ? 80 : 67.5) * .pi / 180, axis: [0, 0, 1])
    let yaw =
      enchanting
      ? simd_quatf(angle: Float(tick % 628) * 0.01, axis: [0, 1, 0])
      : SpecialBlockModels.yaw(block) * simd_quatf(angle: -.pi / 2, axis: [0, 1, 0])
    let center: SIMD3<Float> = [0.5, enchanting ? 0.85 : 1.0625, 0.5]
    func part(
      _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ uv: SIMD2<Float>, _ angle: Float,
      _ offset: SIMD3<Float>
    ) throws -> [BakedBlockQuad] {
      let rotation = simd_quatf(angle: angle, axis: [0, 1, 0])
      return try SpecialBlockModels.box(a, b, uv, texture, assets: assets)
        .transformed { rotation.act($0) + offset }
    }
    var result =
      try part([-6, -5, -0.005], [0, 5, 0], [0, 0], .pi + openness, [0, 0, -1])
      + part([0, -5, -0.005], [6, 5, 0], [16, 0], -openness, [0, 0, 1])
      + part([-1, -5, 0], [1, 5, 0.005], [12, 0], .pi / 2, .zero)
      + part([0, -4, -0.99], [5, 4, 0.01], [0, 10], openness, [sin(openness), 0, 0])
      + part([0, -4, -0.01], [5, 4, 0.99], [12, 10], -openness, [sin(openness), 0, 0])
    let flipStart = result.count
    for flip in [Float(0.1), 0.9] {
      result += try part(
        [0, -4, 0], [5, 4, 0.005], [24, 10], openness * (1 - 2 * flip), [sin(openness), 0, 0])
    }
    result = result.transformed {
      yaw.act(zRotation.act($0 / 16 + (enchanting ? .zero : SIMD3(0, -0.125, 0)))) + center
    }
    if enchanting {
      for i in result.indices {
        result[i].motion = ModelMotion(
          pivot: center, axis: [0, 1, 0], amplitude: 0,
          period: 31.415927, phase: Float(tick % 628) * 0.1, bob: 0.01, spin: true, bobPeriod: .pi)
        if i >= flipStart {
          result[i].motion?.hinge = ModelMotion.HingeMotion(
            pivot: yaw.act(zRotation.act(SIMD3(sin(openness), 0, 0) / 16)) + center,
            axis: yaw.act(zRotation.act([0, 1, 0])), amplitude: openness * 0.8, period: 3,
            phase: i < flipStart + 6 ? 0 : .pi)
        }
      }
    }
    return result
  }
}
