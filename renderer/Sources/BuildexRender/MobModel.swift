import simd

/// A face of a `MobCube`, named as the game's `Direction` in the model's own space.
enum MobFace: CaseIterable {
  case down, up, west, north, east, south
}

/// A cuboid of a mob model, as the game's `CubeListBuilder.addBox` declares it: the texture
/// offset of its unfolded faces, its smaller corner and size in model pixels, how far it grows
/// on every side without changing its texture (`CubeDeformation`), whether its texture is
/// mirrored across x, and the faces it has.
struct MobCube {
  var uv: SIMD2<Float>
  var from: SIMD3<Float>
  var size: SIMD3<Float>
  var grow: SIMD3<Float>
  var mirror: Bool
  var faces: [MobFace]

  init(
    uv: SIMD2<Float>, from: SIMD3<Float>, size: SIMD3<Float>, grow: SIMD3<Float>,
    mirror: Bool = false, faces: [MobFace] = MobFace.allCases
  ) {
    self.uv = uv
    self.from = from
    self.size = size
    self.grow = grow
    self.mirror = mirror
    self.faces = faces
  }

  init(
    uv: SIMD2<Float>, from: SIMD3<Float>, size: SIMD3<Float>, grow: Float = 0,
    mirror: Bool = false, faces: [MobFace] = MobFace.allCases
  ) {
    self.init(
      uv: uv, from: from, size: size, grow: SIMD3(repeating: grow), mirror: mirror, faces: faces)
  }
}

/// A part of a mob model, as the game's `PartDefinition`: its pivot (`at`, in the parent's
/// pixels), its rotation in radians (applied z, then y, then x, as `PartPose`), its scale, its
/// cubes and its child parts.
struct MobPart {
  var name: String
  var at: SIMD3<Float>
  var turn: SIMD3<Float>
  var scale: SIMD3<Float>
  var cubes: [MobCube]
  var children: [MobPart]

  init(
    _ name: String, at: SIMD3<Float> = .zero, turn: SIMD3<Float> = .zero,
    scale: SIMD3<Float> = .one, cubes: [MobCube] = [], children: [MobPart] = []
  ) {
    self.name = name
    self.at = at
    self.turn = turn
    self.scale = scale
    self.cubes = cubes
    self.children = children
  }
}

/// How one picture poses a model's parts: what the game's `setupAnim` gives a mob standing
/// still, looking where it looks. Parts are named as in the model; names are unique in a model.
struct MobPose {
  /// Rotations that replace a part's own, in radians.
  var turn: [String: SIMD3<Float>] = [:]
  /// Pivots that replace a part's own.
  var at: [String: SIMD3<Float>] = [:]
  /// Parts not drawn, with their children.
  var hidden: Set<String> = []
}

/// A mob model as the game's `LayerDefinition`: the size its UVs are counted in (the texture's
/// size at 16 pixels a block, whatever the file's size), the root's pose and the parts.
/// Coordinates are the game's model space: pixels, y down, the head toward −z, the feet of a
/// standing mob at y 24.
struct MobModel {
  var texture: SIMD2<Float>
  var root: MobPart

  init(texture: SIMD2<Float>, root: MobPart = MobPart("root"), parts: [MobPart]) {
    self.texture = texture
    self.root = root
    self.root.children = parts
  }

  /// The model's quads in model space, posed by `pose`, with `texture` (a full texture name).
  func quads(texture name: String, pose: MobPose = MobPose()) -> [BakedBlockQuad] {
    var result: [BakedBlockQuad] = []
    func add(_ part: MobPart, _ parent: simd_float4x4) {
      guard !pose.hidden.contains(part.name) else { return }
      let matrix = parent * Self.matrix(part, pose)
      for cube in part.cubes {
        result += Self.quads(cube, textureSize: texture, texture: name).map { quad in
          var moved = quad
          moved.vertices = quad.vertices.map { Self.apply(matrix, $0) }
          return moved
        }
      }
      for child in part.children { add(child, matrix) }
    }
    add(root, matrix_identity_float4x4)
    return result
  }

  /// The transform from part `name`'s space to model space under `pose`, as the game's
  /// `translateAndRotate` of the part and its parents gives it.
  func transform(of name: String, pose: MobPose = MobPose()) -> simd_float4x4? {
    func find(_ part: MobPart, _ parent: simd_float4x4) -> simd_float4x4? {
      let matrix = parent * Self.matrix(part, pose)
      if part.name == name { return matrix }
      for child in part.children {
        if let found = find(child, matrix) { return found }
      }
      return nil
    }
    return find(root, matrix_identity_float4x4)
  }

  static func apply(_ matrix: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> {
    let r = matrix * SIMD4(p, 1)
    return SIMD3(r.x, r.y, r.z)
  }

  private static func matrix(_ part: MobPart, _ pose: MobPose) -> simd_float4x4 {
    let at = pose.at[part.name] ?? part.at
    let turn = pose.turn[part.name] ?? part.turn
    var matrix = matrix_identity_float4x4
    matrix.columns.3 = SIMD4(at, 1)
    if turn != .zero { matrix = matrix * simd_float4x4(EntityModels.rotation(turn)) }
    if part.scale != .one {
      matrix = matrix * simd_float4x4(diagonal: SIMD4(part.scale, 1))
    }
    return matrix
  }

  /// The faces of `cube` as the game's `ModelPart.Cube` makes them: the texture unfolded from
  /// `uv`, mirrored across x when the cube is mirrored.
  static func quads(_ cube: MobCube, textureSize: SIMD2<Float>, texture: String)
    -> [BakedBlockQuad]
  {
    var low = cube.from - cube.grow
    var high = cube.from + cube.size + cube.grow
    if cube.mirror { swap(&low.x, &high.x) }
    let t0 = SIMD3<Float>(low.x, low.y, low.z)
    let t1 = SIMD3<Float>(high.x, low.y, low.z)
    let t2 = SIMD3<Float>(high.x, high.y, low.z)
    let t3 = SIMD3<Float>(low.x, high.y, low.z)
    let l0 = SIMD3<Float>(low.x, low.y, high.z)
    let l1 = SIMD3<Float>(high.x, low.y, high.z)
    let l2 = SIMD3<Float>(high.x, high.y, high.z)
    let l3 = SIMD3<Float>(low.x, high.y, high.z)
    let size = cube.size
    // The game truncates the texture offset to whole pixels.
    let u = cube.uv.x.rounded(.towardZero)
    let v = cube.uv.y.rounded(.towardZero)
    let u1 = u + size.z
    let u2 = u1 + size.x
    let u22 = u2 + size.x
    let u3 = u2 + size.z
    let u4 = u3 + size.x
    let v1 = v + size.z
    let v2 = v1 + size.y
    var result: [BakedBlockQuad] = []
    let extent = high - low
    for face in cube.faces {
      // A face of no area (the edge of a flat cube) draws nothing in the game.
      let area: Float
      switch face {
      case .down, .up: area = extent.x * extent.z
      case .west, .east: area = extent.z * extent.y
      case .north, .south: area = extent.x * extent.y
      }
      guard area != 0 else { continue }
      let vertices: [SIMD3<Float>]
      let r: (Float, Float, Float, Float)
      switch face {
      case .down: (vertices, r) = ([l1, l0, t0, t1], (u1, v, u2, v1))
      case .up: (vertices, r) = ([t2, t3, l3, l2], (u2, v1, u22, v))
      case .west: (vertices, r) = ([t0, l0, l3, t3], (u, v1, u1, v2))
      case .north: (vertices, r) = ([t1, t0, t3, t2], (u1, v1, u2, v2))
      case .east: (vertices, r) = ([l1, t1, t2, l2], (u2, v1, u3, v2))
      case .south: (vertices, r) = ([l0, l1, l2, l3], (u3, v1, u4, v2))
      }
      var uv: [SIMD2<Float>] = [[r.2, r.1], [r.0, r.1], [r.0, r.3], [r.2, r.3]]
        .map { $0 / textureSize }
      var corners = vertices
      if cube.mirror {
        corners.reverse()
        uv.reverse()
      }
      result.append(
        BakedBlockQuad(
          vertices: corners, uv: uv, texture: texture, cull: nil, shade: 1, tinted: false,
          translucent: false))
    }
    return result
  }
}
