import simd

enum BlockEntityMotion {
  static func animation(
    for block: Block, captures: [String: SnapshotTile.Animation],
    blocks: [SIMD3<Int>: Block]
  ) -> SnapshotTile.Animation? {
    let own = captures[block.id]
    guard block.blockType.hasSuffix("chest"),
      let kind = block.blockState["type"], kind == "left" || kind == "right",
      let facing = block.blockState["facing"], let face = BlockFace(rawValue: facing)
    else { return own }
    let clockwise = SIMD3(-Int(face.normal.z), 0, Int(face.normal.x))
    let offset = kind == "left" ? clockwise : .zero &- clockwise
    guard let other = blocks[SIMD3(block.x, block.y, block.z) &+ offset],
      other.blockType == block.blockType, other.blockState["facing"] == facing,
      other.blockState["type"] == (kind == "left" ? "right" : "left"),
      let neighbor = captures[other.id]
    else { return own }
    var result = own ?? neighbor
    result.openTarget = own?.openTarget == true || neighbor.openTarget == true
    if own?.openProgress != nil || neighbor.openProgress != nil {
      result.openProgress = max(own?.openProgress ?? 0, neighbor.openProgress ?? 0)
    }
    return result
  }

  static func shulkerLid(_ quads: [BakedBlockQuad], animation: SnapshotTile.Animation?)
    -> [BakedBlockQuad]
  {
    let progress = min(1, max(0, animation?.openProgress ?? 0))
    let pivot = SIMD3<Float>(0, 24 - progress * 8, 0)
    let angle = progress * 1.5 * Float.pi
    let turn = simd_quatf(angle: angle, axis: [0, 1, 0])
    var result = quads.transformed { turn.act($0 - SIMD3(0, 24, 0)) + pivot }
    let status = animation?.openingState?.uppercased()
    guard status == "OPENING" || status == "CLOSING" else { return result }
    let target: Float = status == "OPENING" ? 1 : 0
    let duration = abs(target - progress) * 0.5
    guard duration > 0 else { return result }
    let frames = (0...max(1, Int(ceil(duration * 20)))).map { index -> ModelMotion.Keyframe in
      let time = min(duration, Float(index) / 20)
      let delta = (target - progress) * time / duration
      return ModelMotion.Keyframe(
        time: time,
        rotation: simd_quatf(angle: delta * 1.5 * .pi, axis: [0, 1, 0]).vector,
        translation: [0, -delta * 8, 0])
    }
    for i in result.indices {
      result[i].motion = ModelMotion(
        pivot: pivot, axis: [0, 1, 0], amplitude: 0,
        period: duration, keyframes: frames, repeats: false)
    }
    return result
  }

  static func bell(_ quads: [BakedBlockQuad], animation: SnapshotTile.Animation?)
    -> [BakedBlockQuad]
  {
    guard animation?.shaking == true else { return quads }
    let ticks = Float(min(50, max(0, animation?.ticks ?? 0)))
    guard ticks < 50 else { return quads }
    let axis: SIMD3<Float>
    switch animation?.direction?.uppercased() {
    case "NORTH": axis = [-1, 0, 0]
    case "SOUTH": axis = [1, 0, 0]
    case "EAST": axis = [0, 0, -1]
    case "WEST": axis = [0, 0, 1]
    default: return quads
    }
    func angle(_ t: Float) -> Float { t >= 50 ? 0 : sin(t / .pi) / (4 + t / 3) }
    let initial = angle(ticks)
    let pivot = SIMD3<Float>(8, 12, 8) / 16
    let turn = simd_quatf(angle: initial, axis: axis)
    var result = quads.transformed { turn.act($0 - pivot) + pivot }
    let frames = (0...Int(50 - ticks)).map { tick in
      ModelMotion.Keyframe(
        time: Float(tick) / 20,
        rotation: simd_quatf(angle: angle(ticks + Float(tick)) - initial, axis: axis).vector)
    }
    for i in result.indices {
      result[i].motion = ModelMotion(
        pivot: pivot, axis: axis, amplitude: 0,
        period: (50 - ticks) / 20, keyframes: frames, repeats: false)
    }
    return result
  }
}
