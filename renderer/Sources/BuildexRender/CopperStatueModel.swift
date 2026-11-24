import simd

enum CopperStatueModel {
  struct Pose {
    var offset: SIMD3<Float>
    var angles: SIMD3<Float> = .zero
    func apply(_ p: SIMD3<Float>) -> SIMD3<Float> {
      let rotation =
        simd_quatf(angle: angles.z, axis: [0, 0, 1])
        * simd_quatf(angle: angles.y, axis: [0, 1, 0])
        * simd_quatf(angle: angles.x, axis: [1, 0, 0])
      return rotation.act(p) + offset
    }
  }

  static func quads(_ block: Block, assets: VanillaAssets) throws -> [BakedBlockQuad] {
    let stage = ["exposed", "weathered", "oxidized"].first { block.blockType.contains($0) }
    let texture = "entity/copper_golem/copper_golem" + (stage.map { "_" + $0 } ?? "")
    let pose = block.blockState["copper_golem_pose"] ?? "standing"
    var result: [BakedBlockQuad] = []
    func add(
      _ a: SIMD3<Float>, _ size: SIMD3<Float>, _ uv: SIMD2<Float>, _ poses: [Pose],
      inflate: Float = 0
    ) throws {
      let center = a + size / 2
      result += try SpecialBlockModels.box(a, a + size, uv, texture, assets: assets).transformed {
        p in
        let expanded = (p - center) * (size + SIMD3(repeating: inflate * 2)) / size + center
        return poses.reduce(expanded) { $1.apply($0) }
      }
    }
    let body = Pose(
      offset: pose == "running"
        ? [-1.064, -5, 0] : pose == "sitting" ? [0, -3, 2.325] : [0, -5, 0])
    if pose == "sitting" {
      try add([-3, -4, -4.525], [6, 1, 6], [3, 19], [body])
      try add([-4, -3, -3.525], [8, 6, 6], [0, 15], [body])
      try add(
        [-4, -3, -2.2], [8, 6, 3], [3, 18],
        [Pose(offset: [0, -1, -4.325], angles: [0, 0, -3.1416]), body])
      let head = [Pose(offset: [0, -6, -0.2]), body]
      try add([-1, -7, -3.3], [2, 4, 2], [37, 8], head, inflate: -0.015)
      try add([-2, -11, -4.3], [4, 4, 4], [37, 0], head, inflate: -0.015)
      try add([-4, -3, -7.325], [8, 5, 10], [0, 0], head)
      try add([-1, 0, -8.325], [2, 3, 2], [56, 0], head)
      try add(
        [-3.075, -0.9733, -1.9966], [3, 10, 4], [36, 16],
        [
          Pose(offset: [0, 0.0893, 0.1198], angles: [-1.0472, 0, 0]),
          Pose(offset: [-4, -5.6, -1.8], angles: [0.4363, 0, 0]), body,
        ])
      try add(
        [0.075, -1.0443, -1.8997], [3, 10, 4], [50, 16],
        [
          Pose(offset: [0, -0.0015, -0.0808], angles: [-1.0472, 0, 0]),
          Pose(offset: [4, -5.6, -1.7], angles: [0.4363, 0, 0]), body,
        ])
      try add(
        [-2, 0.975, 0], [4, 5, 4], [0, 27],
        [
          Pose(offset: [0.05, -1.9, 1.075], angles: [-1.5708, 0, 0]),
          Pose(offset: [-2.1, -2.1, -2.075]),
        ])
      try add(
        [-2, 0.975, 0], [4, 5, 4], [16, 27],
        [
          Pose(offset: [0.05, -2, 1.075], angles: [-1.5708, 0, 0]), Pose(offset: [2, -2, -2.075]),
        ])
    } else {
      let running = pose == "running"
      let star = pose == "star"
      try add(
        running ? [-4.02, -6.116, -3.5] : [-4, -6, -3], [8, 6, 6], [0, 15],
        running
          ? [Pose(offset: [1.1, 0.1, 0.7], angles: [0.1204, -0.0064, -0.0779]), body] : [body])
      let head = [Pose(offset: running ? [0.7, -5.6, -1.8] : [0, -6, 0]), body]
      try add(
        running ? [-4, -5.1, -5] : [-4, -5, -5], [8, 5, 10], [0, 0], head,
        inflate: running || star ? 0 : 0.015)
      try add(running ? [-1.02, -2.1, -6] : [-1, -2, -6], [2, 3, 2], [56, 0], head)
      try add(
        running ? [-1.02, -9.1, -1] : [-1, -9, -1], [2, 4, 2], [37, 8], head, inflate: -0.015)
      try add(
        running ? [-2, -13.1, -2] : [-2, -13, -2], [4, 4, 4], [37, 0], head, inflate: -0.015)
      if running {
        try add(
          [-3.052, -1.11, -2.036], [3, 10, 4], [36, 16],
          [
            Pose(offset: [0.7, -0.248, -1.62], angles: [1.0036, 0, 0]), Pose(offset: [-4, -6, 0]),
            body,
          ])
        try add(
          [0.032, -1.1, -2], [3, 10, 4], [50, 16],
          [
            Pose(offset: [0.732, 0, 0], angles: [-0.8715, -0.0535, -0.0449]),
            Pose(offset: [4, -6, 0]), body,
          ])
        try add(
          [-1.856, -0.1, -1.09], [4, 5, 4], [0, 27],
          [
            Pose(offset: [1.048, 0, -0.9], angles: [-0.8727, 0, 0]), Pose(offset: [-3.064, -5, 0]),
          ])
        try add(
          [-2.088, -0.1, -2], [4, 5, 4], [16, 27],
          [Pose(offset: [1, 0, 0], angles: [0.7854, 0, 0]), Pose(offset: [0.936, -5, 0])])
      } else if star {
        try add(
          [-1.5, -5, -2], [3, 10, 4], [36, 16],
          [Pose(offset: [1, 1, 0], angles: [0, 0, 1.9199]), Pose(offset: [-4, -6, 0]), body])
        try add(
          [-1.5, -5, -2], [3, 10, 4], [50, 16],
          [Pose(offset: [-1, 1, 0], angles: [0, 0, -1.9199]), Pose(offset: [4, -6, 0]), body])
        try add(
          [-2, -2.5, -2], [4, 5, 4], [0, 27],
          [Pose(offset: [0.35, 2, 0.01], angles: [0, 0, 0.2618]), Pose(offset: [-3, -5, 0])])
        try add(
          [-2, -2.5, -2], [4, 5, 4], [16, 27],
          [Pose(offset: [1.65, 2, 0], angles: [0, 0, -0.2618]), Pose(offset: [1, -5, 0])])
      } else {
        try add([-3, -1, -2], [3, 10, 4], [36, 16], [Pose(offset: [-4, -6, 0]), body])
        try add([0, -1, -2], [3, 10, 4], [50, 16], [Pose(offset: [4, -6, 0]), body])
        try add([-4, 0, -2], [4, 5, 4], [0, 27], [Pose(offset: [0, -5, 0])])
        try add([0, 0, -2], [4, 5, 4], [16, 27], [Pose(offset: [0, -5, 0])])
      }
    }
    let yaw = SpecialBlockModels.yaw(block) * simd_quatf(angle: .pi, axis: [0, 1, 0])
    return result.transformed { yaw.act($0 * SIMD3(-1, -1, 1) / 16) + SIMD3(0.5, 0, 0.5) }
  }
}
