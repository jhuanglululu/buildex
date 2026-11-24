import Foundation

/// The blocks of a capture as a light engine reads them: its sections on the world grid and the
/// render properties of every state they hold. Captures carry no light, so the renderer works
/// out all of it from these.
struct LightInput {
  /// The lowest section position, and the number of sections along x, y and z. `blocks` holds
  /// every section of that grid, x fastest, then z, then y.
  let origin: SectionCoord
  let dims: (x: Int, y: Int, z: Int)
  let blocks: [BlockSection]
  /// Every state the sections name, by the index they hold. Index 0 is `buildex:uncaptured`
  /// (a cell no section covers), index 1 `minecraft:air`. `light` holds the manifest's
  /// `light_dampening`, `light_emission` and the other render properties; nil for a state the
  /// manifest did not list.
  let states: [PaletteDomain.StateEntry]

  /// The state index at a block position; 0 outside the grid.
  func state(_ x: Int, _ y: Int, _ z: Int) -> UInt16 {
    let sx = (x >> 4) - Int(origin.x)
    let sy = (y >> 4) - Int(origin.y)
    let sz = (z >> 4) - Int(origin.z)
    guard sx >= 0, sy >= 0, sz >= 0, sx < dims.x, sy < dims.y, sz < dims.z else { return 0 }
    return blocks[(sy * dims.z + sz) * dims.x + sx][SnapshotRecord.cell(x, y, z)]
  }
}

/// The light of one section: sky light × 16 + block light (each 0 to 15) per cell, in cell order
/// y × 256 + z × 16 + x.
enum SectionLight: Equatable {
  /// Every cell the same.
  case uniform(UInt8)
  /// 4096 values.
  case cells([UInt8])
}

/// Works out the light of every cell of a capture from its blocks. The mesher reads the result
/// per cell for the smooth light of faces (the cell a face looks into, and the cells round its
/// corners) and for entities (the cell they stand in); it never reads the light of a cell whose
/// state is index 0. Corner shading (ambient occlusion) comes from the states' render
/// properties, not from light.
protocol LightEngine {
  /// One `SectionLight` per section of `input`, in its order.
  func light(_ input: LightInput) -> [SectionLight]
}

/// Full sky light and no block light in every cell. Emissive blocks still glow: their own
/// faces take their `light_emission`.
struct FullSkyLight: LightEngine {
  func light(_ input: LightInput) -> [SectionLight] {
    Array(repeating: .uniform(15 << 4), count: input.blocks.count)
  }
}
