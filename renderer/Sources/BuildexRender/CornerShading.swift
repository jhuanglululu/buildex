import simd

/// Corner shading as the section mesher computes it (`SectionMesher`, "Corner shading"): the
/// neighbour that stands in for a diagonal both of whose edges block light.
enum CornerShading {
  static func firstNeighbor(_ face: BlockFace) -> SIMD3<Int> {
    switch face {
    case .down, .south: return [-1, 0, 0]
    case .up: return [1, 0, 0]
    case .north, .west: return [0, 1, 0]
    case .east: return [0, -1, 0]
    }
  }
}
