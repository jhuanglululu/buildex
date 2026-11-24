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
/// state is index 0, and a face whose neighbour lies outside the grid reads its own cell.
/// Corner shading (ambient occlusion) comes from the states' render properties, not from light.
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

/// Sky and block light worked out from the blocks, close to the game's but not the same.
///
/// - A state takes light by its `light_dampening` (0 to 15) and gives it by its
///   `light_emission`. A state the manifest does not list, and a cell no section covers, take
///   and give none: wrongly letting light through looks less wrong than black patches.
/// - Sky light is 15 above the grid. It goes straight down undimmed through cells that dampen
///   nothing; every other step, in any of the six directions, loses `max(1, dampening)` of the
///   cell it enters. Block light starts at each emitting cell's emission and spreads the same way.
/// - Light neither comes in nor goes out through the sides and bottom of the grid: the world
///   beyond is taken to continue as the edge of the grid is, which lights the edge as it stands.
///   A capture of a house on open ground is lit from above as in the world, and nothing lights
///   it from below.
/// - Blocks outside the manifest's box but inside its sections take part, as the world round the
///   box. Faces the mesher draws where the box or the sections end are lit as open sky there (see
///   `SectionMesher`), not by this engine.
struct ComputedLight: LightEngine {
  func light(_ input: LightInput) -> [SectionLight] {
    let volume = Volume(input)
    defer { volume.free() }
    volume.fill(input)
    volume.skyColumns()
    volume.spread(volume.sky, volume.skySeeds())
    volume.spread(volume.block, volume.blockSeeds)
    return volume.sections(input)
  }

  /// Every cell of the grid: x fastest, then z, then y.
  private final class Volume {
    let sizeX: Int
    let sizeY: Int
    let sizeZ: Int
    let plane: Int
    let count: Int
    let dims: (x: Int, y: Int, z: Int)
    let dampening: UnsafeMutablePointer<UInt8>
    let sky: UnsafeMutablePointer<UInt8>
    let block: UnsafeMutablePointer<UInt8>
    /// Per column (x + z × sizeX): the lowest y that has sky light 15, `sizeY` when none.
    let height: UnsafeMutablePointer<Int32>
    var blockSeeds: [[Int32]] = Array(repeating: [], count: 16)
    let damping: [UInt8]
    let emission: [UInt8]

    init(_ input: LightInput) {
      dims = input.dims
      sizeX = dims.x * 16
      sizeY = dims.y * 16
      sizeZ = dims.z * 16
      plane = sizeX * sizeZ
      count = plane * sizeY
      dampening = .allocate(capacity: count)
      sky = .allocate(capacity: count)
      block = .allocate(capacity: count)
      height = .allocate(capacity: plane)
      sky.initialize(repeating: 0, count: count)
      block.initialize(repeating: 0, count: count)
      damping = input.states.map { UInt8(clamping: max(0, min(15, $0.light?.lightDampening ?? 0))) }
      emission = input.states.map { UInt8(clamping: max(0, min(15, $0.light?.lightEmission ?? 0))) }
    }

    func free() {
      dampening.deallocate()
      sky.deallocate()
      block.deallocate()
      height.deallocate()
    }

    @inline(__always) func base(_ section: Int) -> Int {
      let sx = section % dims.x
      let sz = section / dims.x % dims.z
      let sy = section / (dims.x * dims.z)
      return (sy * 16 * sizeZ + sz * 16) * sizeX + sx * 16
    }

    /// Each cell's dampening, and the emitting cells.
    func fill(_ input: LightInput) {
      let emits = Set(emission.indices.filter { emission[$0] > 0 }.map { UInt16($0) })
      let found = Seeds()
      DispatchQueue.concurrentPerform(iterations: input.blocks.count) { section in
        let blocks = input.blocks[section]
        let start = base(section)
        if let value = blocks.uniform {
          let d = damping[Int(value)]
          for y in 0..<16 {
            for z in 0..<16 {
              (dampening + start + (y * sizeZ + z) * sizeX).initialize(repeating: d, count: 16)
            }
          }
          if emits.contains(value) {
            var local: [Int32] = []
            for cell in 0..<4096 { local.append(Int32(index(start, cell))) }
            found.add(local, level: emission[Int(value)])
          }
          return
        }
        let glowing = !emits.isDisjoint(with: blocks.states)
        var local = [[Int32]](repeating: [], count: 16)
        for cell in 0..<4096 {
          let value = Int(blocks[cell])
          let at = index(start, cell)
          dampening[at] = damping[value]
          if glowing, emission[value] > 0 { local[Int(emission[value])].append(Int32(at)) }
        }
        for level in 1..<16 where !local[level].isEmpty { found.add(local[level], level: UInt8(level)) }
      }
      blockSeeds = found.buckets
      for level in 1..<16 {
        for at in blockSeeds[level] { block[Int(at)] = UInt8(level) }
      }
    }

    @inline(__always) func index(_ start: Int, _ cell: Int) -> Int {
      start + ((cell >> 8) * sizeZ + ((cell >> 4) & 15)) * sizeX + (cell & 15)
    }

    /// Sky light straight down each column from 15 above the grid.
    func skyColumns() {
      DispatchQueue.concurrentPerform(iterations: sizeZ) { z in
        for x in 0..<sizeX {
          var level: UInt8 = 15
          var lowest = sizeY
          var y = sizeY - 1
          while y >= 0 {
            let at = (y * sizeZ + z) * sizeX + x
            let d = dampening[at]
            if !(level == 15 && d == 0) {
              let loss = max(1, d)
              level = level > loss ? level - loss : 0
            }
            if level == 0 { break }
            sky[at] = level
            if level == 15 { lowest = y }
            y -= 1
          }
          height[z * sizeX + x] = Int32(lowest)
        }
      }
    }

    /// The sky-lit cells whose light can reach a neighbour the columns did not light as much:
    /// cells below the full-light part of their column, and full-light cells beside a column
    /// whose full light ends higher.
    func skySeeds() -> [[Int32]] {
      var buckets = [[Int32]](repeating: [], count: 16)
      for z in 0..<sizeZ {
        for x in 0..<sizeX {
          let low = Int(height[z * sizeX + x])
          var y = low - 1
          while y >= 0 {
            let at = (y * sizeZ + z) * sizeX + x
            let level = sky[at]
            if level == 0 { break }
            buckets[Int(level)].append(Int32(at))
            y -= 1
          }
          var top = low
          for (dx, dz) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
            let nx = x + dx
            let nz = z + dz
            guard nx >= 0, nz >= 0, nx < sizeX, nz < sizeZ else { continue }
            top = max(top, Int(height[nz * sizeX + nx]))
          }
          for y in low..<top { buckets[15].append(Int32((y * sizeZ + z) * sizeX + x)) }
        }
      }
      return buckets
    }

    /// Spreads `light` from the seeds, brightest first: each step loses `max(1, dampening)` of
    /// the cell entered.
    func spread(_ light: UnsafeMutablePointer<UInt8>, _ seeds: [[Int32]]) {
      var buckets = seeds
      for level in stride(from: 15, through: 2, by: -1) {
        var next = 0
        while next < buckets[level].count {
          let at = Int(buckets[level][next])
          next += 1
          guard light[at] == UInt8(level) else { continue }
          let x = at % sizeX
          let z = at / sizeX % sizeZ
          let y = at / plane
          func reach(_ neighbour: Int) {
            let loss = max(1, Int(dampening[neighbour]))
            guard level > loss else { return }
            let value = UInt8(level - loss)
            if value > light[neighbour] {
              light[neighbour] = value
              if value >= 2 { buckets[Int(value)].append(Int32(neighbour)) }
            }
          }
          if x > 0 { reach(at - 1) }
          if x < sizeX - 1 { reach(at + 1) }
          if z > 0 { reach(at - sizeX) }
          if z < sizeZ - 1 { reach(at + sizeX) }
          if y > 0 { reach(at - plane) }
          if y < sizeY - 1 { reach(at + plane) }
        }
        buckets[level] = []
      }
    }

    /// The light of each section.
    func sections(_ input: LightInput) -> [SectionLight] {
      var result = [SectionLight](repeating: .uniform(0), count: input.blocks.count)
      result.withUnsafeMutableBufferPointer { output in
        let output = output
        DispatchQueue.concurrentPerform(iterations: input.blocks.count) { section in
          let start = base(section)
          var cells = [UInt8](repeating: 0, count: 4096)
          var same = true
          for cell in 0..<4096 {
            let at = index(start, cell)
            cells[cell] = sky[at] << 4 | block[at]
            if cells[cell] != cells[0] { same = false }
          }
          output[section] = same ? .uniform(cells[0]) : .cells(cells)
        }
      }
      return result
    }
  }

  /// Emitting cells found by several threads, by level.
  private final class Seeds: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var buckets = [[Int32]](repeating: [], count: 16)
    func add(_ cells: [Int32], level: UInt8) {
      lock.withLock { buckets[Int(level)] += cells }
    }
  }
}
