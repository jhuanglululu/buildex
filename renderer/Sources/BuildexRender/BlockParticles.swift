import Foundation
import Synchronization
import simd

/// The particles a game client standing near the blocks of a capture would have alive at one
/// instant, made from the block states alone: torch and candle flames, campfire smoke, falling
/// leaves, drips, portals and the rest of what blocks emit in 26.3 without a player or an
/// entity acting on them.
///
/// - The game calls a block's `animateTick` at random: each tick it picks 667 cells within 16
///   blocks of the player and 667 within 32, each axis offset the difference of two uniform
///   draws. A block within 8 blocks of the player, on average over that cube, is picked
///   `animateRate` times a tick; every block of the capture is taken to be that near.
/// - Block entities that tick on the client (campfires, spawners, trial spawners, vaults) emit
///   every tick.
/// - For each emitter the calls of the last `window` ticks are drawn from a Poisson process of
///   that rate, each call spawns what the block's code spawns, and each particle (and what it
///   spawns: a lava pop's smoke, a drip's fall and splash) is moved tick by tick to the
///   picture's instant as its class moves it. What is still alive is drawn.
/// - The random generator of an emitter is seeded from its position and state name only, so a
///   picture is the same every run and one block's particles do not change when a block far
///   from it does (the limits below aside).
struct BlockParticles {
  /// One particle at the picture's instant.
  struct Instance {
    var type: ParticleType
    var position: SIMD3<Double>
    /// Half the quad's side.
    var size: Float
    var roll: Float
    /// Colour and alpha, 0 to 1.
    var color: SIMD4<Float>
    /// The sprite's texture, `minecraft:particle/<name>`.
    var texture: String
    /// Sky and block light × 16 (0 to 240).
    var light: SIMD2<UInt8>
    var translucent: Bool
    var age: Int
  }

  /// `animateTick` calls a tick of a block within 8 blocks of the player: 667 × (P16 + P32),
  /// where P(r) is the chance a draw of radius r lands on the block, averaged over offsets −8
  /// to 8 on each axis.
  static let animateRate: Double = {
    func axis(_ r: Int) -> Double {
      (-8...8).reduce(0.0) { $0 + Double(r - abs($1)) } / 17 / Double(r * r)
    }
    return 667 * (pow(axis(16), 3) + pow(axis(32), 3))
  }()

  /// The game's limit on spore blossom air particles alive at once.
  static let sporeBlossomLimit = 1000
  /// Why no particle is drawn with assets extracted before particles were.
  static let noDefinitions = "Particles are not drawn: the assets hold no particle definitions"
  /// At most this many particles are drawn, the youngest kept.
  static let limit = 262_144

  var instances: [Instance] = []
  var unsupported: Set<String> = []

  /// The sprite textures of each type, from the assets' `particles/<id>.json`; nil when the
  /// assets hold no particle definitions (extracted before particles were drawn).
  static func sprites(_ assets: VanillaAssets) -> [ParticleType: [String]]? {
    let key = assets.root.path
    if let kept = spriteCache.withLock({ $0[key] }) { return kept }
    let read = readSprites(assets)
    spriteCache.withLock { $0[key] = read }
    return read
  }

  // The sprites read of each assets folder: read once per process.
  private static let spriteCache = Mutex<[String: [ParticleType: [String]]?]>([:])

  private static func readSprites(_ assets: VanillaAssets) -> [ParticleType: [String]]? {
    var result: [ParticleType: [String]] = [:]
    for type in ParticleType.allCases {
      let url = assets.root.appendingPathComponent(
        "assets/minecraft/particles/\(type.rawValue).json")
      guard let data = try? Data(contentsOf: url),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let textures = json["textures"] as? [String], !textures.isEmpty
      else { return nil }
      result[type] = textures.map { name in
        let path = name.hasPrefix("minecraft:") ? String(name.dropFirst(10)) : name
        return "minecraft:particle/" + path
      }
    }
    return result
  }

  /// The particles of `record` at time of day `time` (ticks), of the types `types`.
  static func generate(
    _ record: SnapshotRecord, time: Int64, types: Set<ParticleType>, assets: VanillaAssets
  ) -> BlockParticles {
    var result = BlockParticles()
    guard !types.isEmpty else { return result }
    guard let sprites = sprites(assets) else {
      result.unsupported.insert(noDefinitions + "; extract them again (buildex assets extract)")
      return result
    }
    let world = ParticleWorld(record: record, time: time, assets: assets)
    var made: [Instance] = []
    let core = record.coreBounds
    for (offset, section) in record.sections.enumerated() {
      let base = record.position(ofSection: offset)
      guard base.x + 15 >= core.minX, base.x <= core.maxX, base.y + 15 >= core.minY,
        base.y <= core.maxY, base.z + 15 >= core.minZ, base.z <= core.maxZ
      else { continue }
      let blocks = section.blocks
      if let uniform = blocks.uniform {
        guard world.relevant[Int(uniform)] else { continue }
      } else if !blocks.states.contains(where: { world.relevant[Int($0)] }) {
        continue
      }
      let x0 = max(core.minX, base.x) - base.x
      let x1 = min(core.maxX, base.x + 15) - base.x
      let y0 = max(core.minY, base.y) - base.y
      let y1 = min(core.maxY, base.y + 15) - base.y
      let z0 = max(core.minZ, base.z) - base.z
      let z1 = min(core.maxZ, base.z + 15) - base.z
      // A section of one fluid and nothing else can only pop at its top or drip at its
      // bottom.
      var layers = Array(y0...y1)
      if let uniform = blocks.uniform, case .none = world.emitters[Int(uniform)] {
        layers = y0 == y1 ? [y0] : [y0, y1]
      }
      // The state of each cell from the section's storage, and of the cell below it while
      // that is in the section: a block whose emission needs an open (or a solid) cell below
      // is passed over here when it has none, the most common case by far.
      let palette: [UInt16]
      let indices: [UInt8]
      if case .byte(let p, let i) = blocks.storage {
        (palette, indices) = (p, i)
      } else {
        // Uniform or wide: one palette entry per cell value.
        (palette, indices) = ([], [])
      }
      if palette.isEmpty {
        for y in layers {
          for z in z0...z1 {
            for x in x0...x1 {
              let cell = y << 8 | z << 4 | x
              let state = blocks[cell]
              guard world.relevant[Int(state)] else { continue }
              if y > 0, world.passes(state, over: blocks[cell - 256]) == false { continue }
              world.emit(
                x: base.x + x, y: base.y + y, z: base.z + z, state: state, types: types,
                sprites: sprites, into: &made)
            }
          }
        }
        continue
      }
      let wanted = palette.map { world.relevant[Int($0)] }
      let gates = palette.map { world.gates[Int($0)] }
      let closed = palette.map { world.solids[Int($0)] && world.fluids[Int($0)] == 0 }
      var hits: [(cell: Int, state: UInt16)] = []
      indices.withUnsafeBufferPointer { indices in
        wanted.withUnsafeBufferPointer { wanted in
          gates.withUnsafeBufferPointer { gates in
            closed.withUnsafeBufferPointer { closed in
              for y in layers {
                for z in z0...z1 {
                  let row = y << 8 | z << 4
                  for x in x0...x1 {
                    let local = Int(indices[row | x])
                    guard wanted[local] else { continue }
                    let gate = gates[local]
                    if gate != 0, y > 0 {
                      let below = closed[Int(indices[(row | x) - 256])]
                      if gate == 1 ? below : !below { continue }
                    }
                    hits.append((row | x, palette[local]))
                  }
                }
              }
            }
          }
        }
      }
      for hit in hits {
        world.emit(
          x: base.x + (hit.cell & 15), y: base.y + (hit.cell >> 8),
          z: base.z + ((hit.cell >> 4) & 15),
          state: hit.state, types: types, sprites: sprites, into: &made)
      }
    }
    // Particles that have left the box sideways or below it are in the world round the
    // capture, which is not drawn; those above it are in the open sky and stay.
    let low = SIMD3(Double(core.minX), Double(core.minY), Double(core.minZ))
    let high = SIMD3(Double(core.maxX + 1), .infinity, Double(core.maxZ + 1))
    made.removeAll { any($0.position .< low) || any($0.position .>= high) }
    // The game keeps at most 1000 spore blossom air particles; the youngest stay.
    let spores = made.indices.filter { made[$0].type == .sporeBlossomAir }
    if spores.count > sporeBlossomLimit {
      let kept = Set(
        spores.sorted { (made[$0].age, $0) < (made[$1].age, $1) }.prefix(sporeBlossomLimit))
      made = made.indices.compactMap {
        made[$0].type != .sporeBlossomAir || kept.contains($0) ? made[$0] : nil
      }
    }
    if made.count > limit {
      let kept = Set(made.indices.sorted { (made[$0].age, $0) < (made[$1].age, $1) }.prefix(limit))
      made = made.indices.compactMap { kept.contains($0) ? made[$0] : nil }
      result.unsupported.insert(
        "Particles past \(limit) are not drawn (the youngest \(limit) are)")
    }
    result.instances = made
    return result
  }
}

/// What a block emits, worked out once per state.
enum ParticleEmitter {
  case none
  case torch(ParticleType)
  case wallTorch(ParticleType, SIMD3<Int>)
  case redstoneTorch
  case redstoneWallTorch(SIMD3<Int>)
  case candles([SIMD3<Double>])
  case campfire(signal: Bool, lava: Bool)
  case furnace(SIMD3<Int>, height: Double, flame: Bool)
  case smoker
  case fire(soul: Bool)
  case netherPortal
  case endRod(SIMD3<Int>)
  case enchantingTable
  case redstoneWire(power: Int, sides: [(SIMD3<Int>, String)])
  case repeater(SIMD3<Int>, delay: Int)
  case lever(SIMD3<Double>)
  case redstoneOre
  case sporeBlossom
  case mycelium
  case cryingObsidian
  case respawnAnchor
  case brewingStand
  case sculkSensor
  case wetSponge
  case bubbleColumn(down: Bool)
  case enderChest
  case endGateway
  case endPortal
  case fallingBlock(SIMD3<Float>, brushable: Bool)
  case witherRose
  case beehive
  case driedGhast(waterlogged: Bool)
  case fireflyBush
  case potentSulfur
  case pointedDripstone
  case icicle
  case leaves(ParticleType, chance: Float, color: SIMD3<Float>?)
  case spawner
  case trialSpawner(state: String, ominous: Bool)
  case vault(active: Bool, ominous: Bool)

  /// Whether it emits every tick (a ticking block entity) rather than on `animateTick` calls.
  var ticks: Bool {
    switch self {
    case .campfire, .spawner, .trialSpawner, .vault: return true
    default: return false
    }
  }
}

/// The capture as particles see it: per state what it emits, whether it stops particles, its
/// fluid, and the tags the emitters ask about.
final class ParticleWorld: ParticleSpace {
  let record: SnapshotRecord
  let emitters: [ParticleEmitter]
  /// States worth looking at: an emitter, or a fluid (lava pops, drips under blocks).
  let relevant: [Bool]
  /// What a state's emission needs of the cell below: 1 a cell that is not a full cube without
  /// fluid (leaves, falling blocks), 2 one that is (water's drips), 0 nothing known.
  let gates: [UInt8]
  let solids: [Bool]
  private let solidRender: [Bool]
  private let airs: [Bool]
  let fluids: [UInt8]
  private let heights: [Float]
  private let sources: [Bool]
  private let types: [String]
  private let replaceable: [Bool]
  private let impermeable: [Bool]
  private let bookshelf: [Bool]
  private let transmitter: [Bool]
  private let flammable: [Bool]
  private let colors: [BiomeColors]
  private let nameSeeds: [UInt64]
  private let skyDarken: Int
  private let nether: Bool
  private let tiles: [SIMD3<Int>: String]
  private let captured: SnapshotBounds

  init(record: SnapshotRecord, time: Int64, assets: VanillaAssets) {
    self.record = record
    captured = record.capturedBounds
    let states = record.domain.states
    let tags = BlockTags(assets: assets)
    let replaceableNames = tags.resolve("replaceable")
    let impermeableNames = tags.resolve("impermeable")
    let providerNames = tags.resolve("enchantment_power_provider")
    let transmitterNames = tags.resolve("enchantment_power_transmitter")
    types = states.map(\.blockType)
    airs = states.map { $0.isAir || $0.name == PaletteDomain.uncaptured }
    solids = states.map { $0.light?.collisionFull == true }
    solidRender = states.map { $0.light?.solidRender ?? $0.opaque }
    var fluids: [UInt8] = []
    var heights: [Float] = []
    var sources: [Bool] = []
    for entry in states {
      let fluid = Self.fluid(entry)
      fluids.append(fluid.kind)
      heights.append(fluid.height)
      sources.append(fluid.source)
    }
    self.fluids = fluids
    self.heights = heights
    self.sources = sources
    replaceable = states.map { replaceableNames.contains($0.blockType) || $0.isAir }
    impermeable = states.map { impermeableNames.contains($0.blockType) }
    bookshelf = states.map { providerNames.contains($0.blockType) }
    transmitter = states.map { transmitterNames.contains($0.blockType) || $0.isAir }
    flammable = states.map { Self.flammable($0.blockType) }
    colors = (try? record.domain.biomeColors(assets: assets)) ?? []
    nameSeeds = states.map { Self.hash($0.name) }
    let emitters = states.map { Self.emitter($0) }
    self.emitters = emitters
    relevant = zip(emitters, fluids).map { emitter, fluid in
      if case .none = emitter { return fluid != 0 }
      return true
    }
    gates = zip(emitters, fluids).map { emitter, fluid in
      switch emitter {
      case .fallingBlock: return 1
      case .leaves: return fluid == 0 ? 1 : 0
      case .none: return fluid == 1 ? 2 : 0
      default: return 0
      }
    }
    skyDarken = Self.skyDarken(time)
    nether = record.world.environment == "NETHER" || record.world.key.hasSuffix("the_nether")
    var tiles: [SIMD3<Int>: String] = [:]
    for (offset, section) in record.sections.enumerated() where section.tiles != nil {
      let base = record.position(ofSection: offset)
      for tile in record.tiles(inSection: base.x >> 4, base.y >> 4, base.z >> 4) {
        tiles[SIMD3(tile.x, tile.y, tile.z)] = tile.clientSnbt
      }
    }
    self.tiles = tiles
  }

  // MARK: Cells

  @inline(__always) func index(_ x: Int, _ y: Int, _ z: Int) -> Int {
    Int(record.state(x, y, z))
  }
  func solid(_ x: Int, _ y: Int, _ z: Int) -> Bool { solids[index(x, y, z)] }
  func air(_ x: Int, _ y: Int, _ z: Int) -> Bool { airs[index(x, y, z)] }
  func fluid(_ x: Int, _ y: Int, _ z: Int) -> (kind: UInt8, height: Float, source: Bool) {
    let i = index(x, y, z)
    return (fluids[i], heights[i], sources[i])
  }
  func type(_ x: Int, _ y: Int, _ z: Int) -> String { types[index(x, y, z)] }
  /// `FallingBlock.isFree`.
  func free(_ x: Int, _ y: Int, _ z: Int) -> Bool {
    let i = index(x, y, z)
    return airs[i] || fluids[i] != 0 && !solids[i] || replaceable[i] || types[i].hasSuffix("fire")
  }

  /// Sky and block light × 16 at a point: above the captured sections open sky, elsewhere the
  /// captured cell nearest it.
  func light(_ point: SIMD3<Double>) -> SIMD2<Int> {
    let cell = floor(point)
    guard cell.y <= Double(captured.maxY) else { return SIMD2(240, 0) }
    let x = min(max(Int(cell.x), captured.minX), captured.maxX)
    let y = max(Int(cell.y), captured.minY)
    let z = min(max(Int(cell.z), captured.minZ), captured.maxZ)
    let packed = Int(record.light(x, y, z))
    return SIMD2((packed >> 4) * 16, (packed & 15) * 16)
  }

  /// The foliage colour of the biomes round a cell, as the game tints leaves.
  func foliage(_ x: Int, _ y: Int, _ z: Int) -> SIMD3<Float> {
    var sum = SIMD3<Float>.zero
    var count: Float = 0
    for dz in -1...1 {
      for dx in -1...1 where captured.contains(x: x + dx, y: y, z: z + dz) {
        let biome = Int(record.biome(x + dx, y, z + dz))
        guard biome < colors.count else { continue }
        sum += colors[biome].foliage
        count += 1
      }
    }
    return count > 0 ? sum / count : SIMD3(0.47, 0.67, 0.19)
  }

  // MARK: Emitting

  private struct Run {
    var types: Set<ParticleType>
    var sprites: [ParticleType: [String]]
    var random: ParticleRandom
  }

  /// The particles the block at a position (of `state`) has alive now, appended to `out`.
  func emit(
    x: Int, y: Int, z: Int, state: UInt16, types: Set<ParticleType>,
    sprites: [ParticleType: [String]], into out: inout [BlockParticles.Instance]
  ) {
    let emitter = emitters[Int(state)]
    // Blocks that emit only over an open cell below (and fluids that cannot pop or drip),
    // the most common of them, are skipped here before any random draw.
    switch emitter {
    case .none:
      if !fluidEmits(x: x, y: y, z: z, kind: fluids[Int(state)]) { return }
    case .leaves:
      if solid(x, y - 1, z), fluids[Int(state)] == 0 { return }
    case .fallingBlock:
      if !free(x, y - 1, z) { return }
    default: break
    }
    var seed = nameSeeds[Int(state)]
    seed = ParticleRandom.mix(seed ^ UInt64(bitPattern: Int64(x)))
    seed = ParticleRandom.mix(seed ^ UInt64(bitPattern: Int64(y)) &* 0x1000_0000_01B3)
    seed = ParticleRandom.mix(seed ^ UInt64(bitPattern: Int64(z)) &* 0x9E37_79B9)
    var run = Run(types: types, sprites: sprites, random: ParticleRandom(seed: seed))
    let p = SIMD3(x, y, z)
    if emitter.ticks {
      let window = Self.window(emitter)
      for t in stride(from: -(window - 1), through: 0, by: 1) {
        tickEntity(emitter, p, t: t, run: &run, out: &out)
      }
    }
    // The block's `animateTick` calls. Where a call spawns nothing but at a fixed chance, or
    // only when a neighbour allows it, the calls are thinned to those that spawn and the case
    // below does not roll again.
    var rate = BlockParticles.animateRate
    var window = emitter.ticks ? 0 : Self.window(emitter)
    switch emitter {
    case .leaves(_, let chance, _):
      rate *= Double(chance)
      if solid(x, y - 1, z) { window = 0 }
    case .mycelium: rate /= 10
    case .icicle: rate *= 0.02
    case .fallingBlock:
      rate /= 16
      if !free(x, y - 1, z) { window = 0 }
    case .campfire(_, let lava):
      // CampfireBlock.animateTick: a lava pop in one call of five (not from soul campfires).
      rate /= 5
      window = lava ? 120 : 0
    default: break
    }
    if window > 0 {
      for t in Self.calls(rate: rate, window: window, random: &run.random) {
        if case .campfire = emitter {
          spawn(
            .lava, Double(x) + 0.5, Double(y) + 0.5, Double(z) + 0.5, t: t, run: &run, out: &out)
        } else {
          animate(emitter, p, state: Int(state), t: t, run: &run, out: &out)
        }
      }
    }
    let fluid = fluids[Int(state)]
    guard fluid != 0 else { return }
    // FluidState.animateTick of lava: a pop in one call of a hundred under open air.
    let above = index(x, y + 1, z)
    if fluid == 2, airs[above], !solidRender[above] {
      for t in Self.calls(rate: BlockParticles.animateRate / 100, window: 120, random: &run.random)
      {
        spawn(
          .lava, Double(x) + run.random.nextDouble(), Double(y) + 1,
          Double(z) + run.random.nextDouble(), t: t, run: &run, out: &out)
      }
    }
    // ClientLevel.trySpawnDripParticles, in one call of ten: under the full cube below the
    // fluid, when the cell under that holds no fluid and is open.
    let b = index(x, y - 1, z)
    let c = index(x, y - 2, z)
    guard fluids[b] == 0, solids[b], !impermeable[b], !solids[c], fluids[c] == 0,
      !self.types[c].hasSuffix("fence"), !self.types[c].hasSuffix("wall")
    else { return }
    for t in Self.calls(rate: BlockParticles.animateRate / 10, window: 450, random: &run.random) {
      spawn(
        fluid == 2 ? .drippingLava : .drippingWater, Double(x) + run.random.nextDouble(),
        Double(y) - 1.05, Double(z) + run.random.nextDouble(), t: t, run: &run, out: &out)
    }
  }

  /// Whether a block of `state` may emit over a cell of state `below`, as far as its gate
  /// tells.
  func passes(_ state: UInt16, over below: UInt16) -> Bool {
    let gate = gates[Int(state)]
    guard gate != 0 else { return true }
    let closed = solids[Int(below)] && fluids[Int(below)] == 0
    return gate == 1 ? !closed : closed
  }

  /// Whether a fluid cell can pop (lava under open air) or drip (over a full cube over open
  /// space).
  private func fluidEmits(x: Int, y: Int, z: Int, kind: UInt8) -> Bool {
    let b = index(x, y - 1, z)
    if fluids[b] == 0, solids[b] { return true }
    guard kind == 2 else { return false }
    let above = index(x, y + 1, z)
    return airs[above] && !solidRender[above]
  }

  /// The ticks (0 or less, oldest first) of the calls of a Poisson process of `rate` calls a
  /// tick over the last `window` ticks.
  static func calls(rate: Double, window: Int, random: inout ParticleRandom) -> [Int] {
    let count = random.poisson(rate * Double(window))
    guard count > 0 else { return [] }
    var times: [Int] = []
    times.reserveCapacity(count)
    for _ in 0..<count { times.append(-random.nextInt(window)) }
    return times.sorted()
  }

  /// How many ticks back an emitter's particles (and what they spawn) can still be alive.
  static func window(_ emitter: ParticleEmitter) -> Int {
    switch emitter {
    case .none: return 0
    case .campfire(let signal, _): return signal ? 330 : 130
    case .sporeBlossom: return 1000
    case .beehive: return 1070
    case .cryingObsidian: return 570
    case .pointedDripstone, .wetSponge: return 450
    case .leaves, .fireflyBush: return 300
    case .potentSulfur, .bubbleColumn: return 400
    case .fallingBlock, .icicle: return 150
    case .fire: return 100
    case .driedGhast, .mycelium: return 100
    case .endRod: return 72
    case .netherPortal, .enderChest, .endGateway, .respawnAnchor: return 64
    default: return 48
    }
  }

  /// Makes a particle of `type` at `t` (ticks before now, 0 or less) and moves it to now with
  /// what it spawns; what lives is appended to `out`.
  private func spawn(
    _ type: ParticleType, _ at: SIMD3<Double>, _ speed: SIMD3<Double> = .zero,
    options: ParticleOptions = .none, t: Int, run: inout Run, out: inout [BlockParticles.Instance]
  ) {
    let sprites = run.sprites[type] ?? []
    var particle = ParticleMotion.make(
      type, at.x, at.y, at.z, speed.x, speed.y, speed.z, options: options, sprites: sprites.count,
      random: &run.random)
    var time = t
    var children: [ParticleMotion.Child] = []
    while time < 0, !particle.removed {
      children.removeAll(keepingCapacity: true)
      ParticleMotion.tick(&particle, space: self, random: &run.random, children: &children)
      time += 1
      for child in children {
        spawn(child.type, child.position, child.speed, t: time, run: &run, out: &out)
      }
    }
    guard !particle.removed, run.types.contains(type), !sprites.isEmpty else { return }
    let position = SIMD3(particle.xo, particle.yo, particle.zo)
    let cell = light(position)
    let light: SIMD2<Int>
    switch particle.light {
    case .cell: light = cell
    case .blockFull: light = SIMD2(cell.x, 240)
    case .full: light = SIMD2(240, 240)
    case .cellPlus(let emission):
      light = SIMD2(cell.x, min(240, cell.y + Int(min(1, max(0, emission)) * 240)))
    case .blockOnly(let value): light = SIMD2(0, min(240, Int(value * 255)))
    }
    let size = particle.size
    guard size > 0.0001, particle.alpha > 0.004 else { return }
    out.append(
      BlockParticles.Instance(
        type: type, position: position, size: size, roll: particle.oRoll,
        color: SIMD4(simd_clamp(particle.shownColor, .zero, .one), min(1, particle.alpha)),
        texture: sprites[min(sprites.count - 1, particle.sprite)],
        light: SIMD2(UInt8(light.x), UInt8(light.y)), translucent: particle.translucent,
        age: particle.age))
  }

  private func spawn(
    _ type: ParticleType, _ x: Double, _ y: Double, _ z: Double, _ xa: Double = 0,
    _ ya: Double = 0, _ za: Double = 0, options: ParticleOptions = .none, t: Int,
    run: inout Run, out: inout [BlockParticles.Instance]
  ) {
    spawn(type, SIMD3(x, y, z), SIMD3(xa, ya, za), options: options, t: t, run: &run, out: &out)
  }

  /// A ticking block entity's emission at tick `t`.
  private func tickEntity(
    _ emitter: ParticleEmitter, _ p: SIMD3<Int>, t: Int, run: inout Run,
    out: inout [BlockParticles.Instance]
  ) {
    let (x, y, z) = (Double(p.x), Double(p.y), Double(p.z))
    switch emitter {
    case .campfire(let signal, _):
      // CampfireBlockEntity.particleTick.
      guard run.random.nextFloat() < 0.11 else { return }
      for _ in 0..<(run.random.nextInt(2) + 2) {
        let r = run.random
        _ = r
        let px = x + 0.5 + run.random.nextDouble() / 3 * (run.random.nextBoolean() ? 1 : -1)
        let py = y + run.random.nextDouble() + run.random.nextDouble()
        let pz = z + 0.5 + run.random.nextDouble() / 3 * (run.random.nextBoolean() ? 1 : -1)
        spawn(
          signal ? .campfireSignalSmoke : .campfireCosySmoke, px, py, pz, 0, 0.07, 0, t: t,
          run: &run, out: &out)
      }
    case .spawner:
      // BaseSpawner.clientTick with a mob to show (its block entity names one) and a player
      // near.
      guard let snbt = tiles[p], snbt.contains("SpawnData"), snbt.contains("id:") else { return }
      let px = x + run.random.nextDouble()
      let py = y + run.random.nextDouble()
      let pz = z + run.random.nextDouble()
      spawn(.smoke, px, py, pz, t: t, run: &run, out: &out)
      spawn(.flame, px, py, pz, t: t, run: &run, out: &out)
    case .trialSpawner(let state, let ominous):
      func offset(_ spread: Float) -> SIMD3<Double> {
        SIMD3(
          x + 0.5 + Double((run.random.nextFloat() - 0.5) * spread),
          y + 0.5 + Double((run.random.nextFloat() - 0.5) * spread),
          z + 0.5 + Double((run.random.nextFloat() - 0.5) * spread))
      }
      switch state {
      case "waiting_for_players", "waiting_for_reward_ejection", "ejecting_reward":
        if run.random.nextInt(2) == 0 {
          spawn(ominous ? .soulFireFlame : .smallFlame, offset(0.9), t: t, run: &run, out: &out)
        }
      case "active":
        let at = offset(1)
        spawn(.smoke, at, t: t, run: &run, out: &out)
        spawn(ominous ? .soulFireFlame : .flame, at, t: t, run: &run, out: &out)
      case "cooldown":
        let at = offset(0.9)
        if run.random.nextInt(3) == 0 { spawn(.smoke, at, t: t, run: &run, out: &out) }
        // Every 20 ticks of game time; the picture's game time is taken as a multiple of 20.
        if t % 20 == 0 {
          for _ in 0..<(run.random.nextInt(4) + 20) {
            spawn(.smoke, x + 0.5, y + 1, z + 0.5, t: t, run: &run, out: &out)
          }
        }
      default: break
      }
    case .vault(let active, let ominous):
      guard run.random.nextFloat() <= 0.5 else { return }
      let px = x + 0.1 + run.random.nextDouble() * 0.8
      let py = y + 0.25 + run.random.nextDouble() * 0.5
      let pz = z + 0.1 + run.random.nextDouble() * 0.8
      spawn(.smoke, px, py, pz, t: t, run: &run, out: &out)
      if active {
        spawn(ominous ? .soulFireFlame : .smallFlame, px, py, pz, t: t, run: &run, out: &out)
      }
    default: break
    }
  }

  /// A block's `animateTick` call at tick `t`.
  private func animate(
    _ emitter: ParticleEmitter, _ p: SIMD3<Int>, state: Int, t: Int, run: inout Run,
    out: inout [BlockParticles.Instance]
  ) {
    let (x, y, z) = (Double(p.x), Double(p.y), Double(p.z))
    func below() -> SIMD3<Int> { p &- SIMD3(0, 1, 0) }
    switch emitter {
    case .none, .campfire, .spawner, .trialSpawner, .vault: break
    case .torch(let flame):
      spawn(.smoke, x + 0.5, y + 0.7, z + 0.5, t: t, run: &run, out: &out)
      spawn(flame, x + 0.5, y + 0.7, z + 0.5, t: t, run: &run, out: &out)
    case .wallTorch(let flame, let facing):
      let px = x + 0.5 - 0.27 * Double(facing.x)
      let pz = z + 0.5 - 0.27 * Double(facing.z)
      spawn(.smoke, px, y + 0.92, pz, t: t, run: &run, out: &out)
      spawn(flame, px, y + 0.92, pz, t: t, run: &run, out: &out)
    case .redstoneTorch:
      let px = x + 0.5 + (run.random.nextDouble() - 0.5) * 0.2
      let py = y + 0.7 + (run.random.nextDouble() - 0.5) * 0.2
      let pz = z + 0.5 + (run.random.nextDouble() - 0.5) * 0.2
      spawn(.dust, px, py, pz, options: Self.redstone, t: t, run: &run, out: &out)
    case .redstoneWallTorch(let facing):
      let px = x + 0.5 + (run.random.nextDouble() - 0.5) * 0.2 - 0.27 * Double(facing.x)
      let py = y + 0.7 + (run.random.nextDouble() - 0.5) * 0.2 + 0.22
      let pz = z + 0.5 + (run.random.nextDouble() - 0.5) * 0.2 - 0.27 * Double(facing.z)
      spawn(.dust, px, py, pz, options: Self.redstone, t: t, run: &run, out: &out)
    case .candles(let offsets):
      for offset in offsets {
        let at = SIMD3(x, y, z) + offset
        if run.random.nextFloat() < 0.3 { spawn(.smoke, at, t: t, run: &run, out: &out) }
        spawn(.smallFlame, at, t: t, run: &run, out: &out)
      }
    case .furnace(let facing, let height, let flame):
      let side = run.random.nextDouble() * 0.6 - 0.3
      let dx = facing.x != 0 ? Double(facing.x) * 0.52 : side
      let dy = run.random.nextDouble() * height / 16
      let dz = facing.z != 0 ? Double(facing.z) * 0.52 : side
      spawn(.smoke, x + 0.5 + dx, y + dy, z + 0.5 + dz, t: t, run: &run, out: &out)
      if flame { spawn(.flame, x + 0.5 + dx, y + dy, z + 0.5 + dz, t: t, run: &run, out: &out) }
    case .smoker:
      spawn(.smoke, x + 0.5, y + 1.1, z + 0.5, t: t, run: &run, out: &out)
    case .fire(let soul):
      let b = below()
      if !soul, !flammable[index(b.x, b.y, b.z)], !solid(b.x, b.y, b.z) {
        let sides: [(SIMD3<Int>, (inout ParticleRandom) -> SIMD3<Double>)] = [
          (SIMD3(-1, 0, 0), { r in SIMD3(r.nextDouble() * 0.1, r.nextDouble(), r.nextDouble()) }),
          (
            SIMD3(1, 0, 0), { r in SIMD3(1 - r.nextDouble() * 0.1, r.nextDouble(), r.nextDouble()) }
          ),
          (SIMD3(0, 0, -1), { r in SIMD3(r.nextDouble(), r.nextDouble(), r.nextDouble() * 0.1) }),
          (
            SIMD3(0, 0, 1), { r in SIMD3(r.nextDouble(), r.nextDouble(), 1 - r.nextDouble() * 0.1) }
          ),
          (
            SIMD3(0, 1, 0), { r in SIMD3(r.nextDouble(), 1 - r.nextDouble() * 0.1, r.nextDouble()) }
          ),
        ]
        for (step, place) in sides {
          let n = p &+ step
          guard flammable[index(n.x, n.y, n.z)] else { continue }
          for _ in 0..<2 {
            spawn(.largeSmoke, SIMD3(x, y, z) + place(&run.random), t: t, run: &run, out: &out)
          }
        }
      } else {
        for _ in 0..<3 {
          let px = x + run.random.nextDouble()
          let py = y + run.random.nextDouble() * 0.5 + 0.5
          let pz = z + run.random.nextDouble()
          spawn(.largeSmoke, px, py, pz, t: t, run: &run, out: &out)
        }
      }
    case .netherPortal:
      let alongZ =
        types[index(p.x - 1, p.y, p.z)] == "minecraft:nether_portal"
        || types[index(p.x + 1, p.y, p.z)] == "minecraft:nether_portal"
      for _ in 0..<4 {
        var px = x + run.random.nextDouble()
        let py = y + run.random.nextDouble()
        var pz = z + run.random.nextDouble()
        var xa = Double((run.random.nextFloat() - 0.5) * 0.5)
        let ya = Double((run.random.nextFloat() - 0.5) * 0.5)
        var za = Double((run.random.nextFloat() - 0.5) * 0.5)
        let flip = Double(run.random.nextInt(2) * 2 - 1)
        if !alongZ {
          px = x + 0.5 + 0.25 * flip
          xa = Double(run.random.nextFloat() * 2) * flip
        } else {
          pz = z + 0.5 + 0.25 * flip
          za = Double(run.random.nextFloat() * 2) * flip
        }
        spawn(.portal, px, py, pz, xa, ya, za, t: t, run: &run, out: &out)
      }
    case .endRod(let facing):
      let px = x + 0.55 - Double(run.random.nextFloat() * 0.1)
      let py = y + 0.55 - Double(run.random.nextFloat() * 0.1)
      let pz = z + 0.55 - Double(run.random.nextFloat() * 0.1)
      let reach = Double(0.4 - (run.random.nextFloat() + run.random.nextFloat()) * 0.4)
      if run.random.nextInt(5) == 0 {
        spawn(
          .endRod, px + Double(facing.x) * reach, py + Double(facing.y) * reach,
          pz + Double(facing.z) * reach, run.random.nextGaussian() * 0.005,
          run.random.nextGaussian() * 0.005, run.random.nextGaussian() * 0.005, t: t, run: &run,
          out: &out)
      }
    case .enchantingTable:
      for offset in Self.bookshelfOffsets where run.random.nextInt(16) == 0 {
        let shelf = p &+ offset
        let between = p &+ SIMD3(offset.x / 2, offset.y, offset.z / 2)
        guard bookshelf[index(shelf.x, shelf.y, shelf.z)],
          transmitter[index(between.x, between.y, between.z)]
        else { continue }
        spawn(
          .enchant, x + 0.5, y + 2, z + 0.5,
          Double(offset.x) + Double(run.random.nextFloat()) - 0.5,
          Double(offset.y) - Double(run.random.nextFloat()) - 1,
          Double(offset.z) + Double(run.random.nextFloat()) - 0.5, t: t, run: &run, out: &out)
      }
    case .redstoneWire(let power, let sides):
      let color = Self.wireColor(power)
      func line(_ side: SIMD3<Int>, _ along: SIMD3<Int>, _ from: Float, _ to: Float) {
        let span = to - from
        guard run.random.nextFloat() < 0.2 * span else { return }
        let at = from + span * run.random.nextFloat()
        let px = 0.5 + 0.4375 * Double(side.x) + Double(at) * Double(along.x)
        let py = 0.5 + 0.4375 * Double(side.y) + Double(at) * Double(along.y)
        let pz = 0.5 + 0.4375 * Double(side.z) + Double(at) * Double(along.z)
        spawn(
          .dust, x + px, y + py, z + pz, options: ParticleOptions(color: color), t: t, run: &run,
          out: &out)
      }
      let down = SIMD3(0, -1, 0)
      for (direction, connection) in sides {
        switch connection {
        case "up":
          line(direction, SIMD3(0, 1, 0), -0.5, 0.5)
          line(down, direction, 0, 0.5)
        case "side": line(down, direction, 0, 0.5)
        default: line(down, direction, 0, 0.3)
        }
      }
    case .repeater(let facing, let delay):
      let px = x + 0.5 + (run.random.nextDouble() - 0.5) * 0.2
      let py = y + 0.4 + (run.random.nextDouble() - 0.5) * 0.2
      let pz = z + 0.5 + (run.random.nextDouble() - 0.5) * 0.2
      var offset: Float = -5
      if run.random.nextBoolean() { offset = Float(delay * 2 - 1) }
      offset /= 16
      spawn(
        .dust, px + Double(offset) * Double(facing.x), py, pz + Double(offset) * Double(facing.z),
        options: Self.redstone, t: t, run: &run, out: &out)
    case .lever(let at):
      if run.random.nextFloat() < 0.25 {
        spawn(
          .dust, SIMD3(x, y, z) + at, options: ParticleOptions(color: SIMD3(1, 0, 0), scale: 0.5),
          t: t, run: &run, out: &out)
      }
    case .redstoneOre:
      for direction in Self.directions {
        let n = p &+ direction
        guard !solidRender[index(n.x, n.y, n.z)] else { continue }
        let px =
          direction.x != 0 ? 0.5 + 0.5625 * Double(direction.x) : Double(run.random.nextFloat())
        let py =
          direction.y != 0 ? 0.5 + 0.5625 * Double(direction.y) : Double(run.random.nextFloat())
        let pz =
          direction.z != 0 ? 0.5 + 0.5625 * Double(direction.z) : Double(run.random.nextFloat())
        spawn(.dust, x + px, y + py, z + pz, options: Self.redstone, t: t, run: &run, out: &out)
      }
    case .sporeBlossom:
      spawn(
        .fallingSporeBlossom, x + run.random.nextDouble(), y + 0.7, z + run.random.nextDouble(),
        t: t, run: &run, out: &out)
      for _ in 0..<14 {
        let ax = p.x + run.random.between(-10, 10)
        let ay = p.y - run.random.nextInt(10)
        let az = p.z + run.random.between(-10, 10)
        // Cells outside the captured ones are unknown and get no spores.
        guard captured.contains(x: ax, y: ay, z: az), !solid(ax, ay, az) else { continue }
        spawn(
          .sporeBlossomAir, Double(ax) + run.random.nextDouble(),
          Double(ay) + run.random.nextDouble(), Double(az) + run.random.nextDouble(), t: t,
          run: &run, out: &out)
      }
    case .mycelium:
      spawn(
        .mycelium, x + run.random.nextDouble(), y + 1.1, z + run.random.nextDouble(), t: t,
        run: &run, out: &out)
    case .cryingObsidian:
      guard run.random.nextInt(5) == 0 else { return }
      let direction = Self.directions[run.random.nextInt(6)]
      guard direction.y != 1 else { return }
      let n = p &+ direction
      guard !solid(n.x, n.y, n.z) else { return }
      func along(_ step: Int) -> Double {
        step == 0 ? run.random.nextDouble() : 0.5 + Double(step) * 0.6
      }
      let ox = along(direction.x)
      let oy = along(direction.y)
      let oz = along(direction.z)
      spawn(.drippingObsidianTear, x + ox, y + oy, z + oz, t: t, run: &run, out: &out)
    case .respawnAnchor:
      let px = x + 0.5 + (0.5 - run.random.nextDouble())
      let pz = z + 0.5 + (0.5 - run.random.nextDouble())
      let ya = Double(run.random.nextFloat()) * 0.04
      spawn(.reversePortal, px, y + 1, pz, 0, ya, 0, t: t, run: &run, out: &out)
    case .brewingStand:
      let px = x + 0.4 + Double(run.random.nextFloat()) * 0.2
      let py = y + 0.7 + Double(run.random.nextFloat()) * 0.3
      let pz = z + 0.4 + Double(run.random.nextFloat()) * 0.2
      spawn(.smoke, px, py, pz, t: t, run: &run, out: &out)
    case .sculkSensor:
      let direction = Self.directions[run.random.nextInt(6)]
      guard direction.y == 0 else { return }
      let px =
        x + 0.5 + (direction.x == 0 ? 0.5 - run.random.nextDouble() : Double(direction.x) * 0.6)
      let pz =
        z + 0.5 + (direction.z == 0 ? 0.5 - run.random.nextDouble() : Double(direction.z) * 0.6)
      let ya = Double(run.random.nextFloat()) * 0.04
      spawn(
        .dustColorTransition, px, y + 0.25, pz, 0, ya, 0,
        options: ParticleOptions(
          color: ParticleOptions.rgb(3_790_560), toColor: ParticleOptions.rgb(16_711_680)),
        t: t, run: &run, out: &out)
    case .wetSponge:
      let direction = Self.directions[run.random.nextInt(6)]
      guard direction.y != 1 else { return }
      let n = p &+ direction
      guard !solid(n.x, n.y, n.z) else { return }
      var px = x
      var py = y
      var pz = z
      if direction.y == -1 {
        py -= 0.05
        px += run.random.nextDouble()
        pz += run.random.nextDouble()
      } else {
        py += run.random.nextDouble() * 0.8
        if direction.x != 0 {
          pz += run.random.nextDouble()
          px += direction.x > 0 ? 1.1 : 0.05
        } else {
          px += run.random.nextDouble()
          pz += direction.z > 0 ? 1.1 : 0.05
        }
      }
      spawn(.drippingWater, px, py, pz, t: t, run: &run, out: &out)
    case .bubbleColumn(let down):
      if down {
        spawn(.currentDown, x + 0.5, y + 0.8, z, t: t, run: &run, out: &out)
      } else {
        spawn(.bubbleColumnUp, x + 0.5, y, z + 0.5, 0, 0.04, 0, t: t, run: &run, out: &out)
        spawn(
          .bubbleColumnUp, x + Double(run.random.nextFloat()), y + Double(run.random.nextFloat()),
          z + Double(run.random.nextFloat()), 0, 0.04, 0, t: t, run: &run, out: &out)
      }
    case .enderChest:
      for _ in 0..<3 {
        let fx = Double(run.random.nextInt(2) * 2 - 1)
        let fz = Double(run.random.nextInt(2) * 2 - 1)
        let px = x + 0.5 + 0.25 * fx
        let py = y + Double(run.random.nextFloat())
        let pz = z + 0.5 + 0.25 * fz
        let xa = Double(run.random.nextFloat()) * fx
        let ya = Double(run.random.nextFloat() - 0.5) * 0.125
        let za = Double(run.random.nextFloat()) * fz
        spawn(.portal, px, py, pz, xa, ya, za, t: t, run: &run, out: &out)
      }
    case .endGateway:
      // One particle per face the gateway shows: a face next to anything but another gateway.
      var faces = 0
      for direction in Self.directions {
        let n = p &+ direction
        if types[index(n.x, n.y, n.z)] != "minecraft:end_gateway" { faces += 1 }
      }
      for _ in 0..<faces {
        var px = x + run.random.nextDouble()
        let py = y + run.random.nextDouble()
        var pz = z + run.random.nextDouble()
        var xa = (run.random.nextDouble() - 0.5) * 0.5
        let ya = (run.random.nextDouble() - 0.5) * 0.5
        var za = (run.random.nextDouble() - 0.5) * 0.5
        let flip = Double(run.random.nextInt(2) * 2 - 1)
        if run.random.nextBoolean() {
          pz = z + 0.5 + 0.25 * flip
          za = Double(run.random.nextFloat() * 2) * flip
        } else {
          px = x + 0.5 + 0.25 * flip
          xa = Double(run.random.nextFloat() * 2) * flip
        }
        spawn(.portal, px, py, pz, xa, ya, za, t: t, run: &run, out: &out)
      }
    case .endPortal:
      spawn(
        .smoke, x + run.random.nextDouble(), y + 0.8, z + run.random.nextDouble(), t: t,
        run: &run, out: &out)
    case .fallingBlock(let color, _):
      spawn(
        .fallingDust, x + run.random.nextDouble(), y - 0.05, z + run.random.nextDouble(),
        options: ParticleOptions(color: color), t: t, run: &run, out: &out)
    case .witherRose:
      // The shape's centre: the flower's box is centred on its block.
      for _ in 0..<3 where run.random.nextBoolean() {
        spawn(
          .smoke, x + 0.5 + run.random.nextDouble() / 5, y + (0.5 - run.random.nextDouble()),
          z + 0.5 + run.random.nextDouble() / 5, t: t, run: &run, out: &out)
      }
    case .beehive:
      // BeehiveBlock.trySpawnDripParticles: 70% of calls, under the hive when the block below
      // is not a full cube and holds no fluid.
      let b = below()
      guard run.random.nextFloat() >= 0.3, fluids[state] == 0, !solid(b.x, b.y, b.z),
        fluids[index(b.x, b.y, b.z)] == 0
      else { return }
      spawn(
        .drippingHoney, x + run.random.nextDouble(), y - 0.05, z + run.random.nextDouble(), t: t,
        run: &run, out: &out)
    case .driedGhast(let waterlogged):
      if !waterlogged {
        if run.random.nextInt(6) == 0 {
          spawn(.whiteSmoke, x + 0.5, y + 0.5, z + 0.5, 0, 0.02, 0, t: t, run: &run, out: &out)
        }
      } else if run.random.nextInt(6) == 0 {
        spawn(
          .happyVillager, x + 0.5 + Double((run.random.nextFloat() * 2 - 1) / 3), y + 0.9,
          z + 0.5 + Double((run.random.nextFloat() * 2 - 1) / 3), 0, Double(run.random.nextFloat()),
          0, t: t, run: &run, out: &out)
      }
    case .fireflyBush:
      let packed = record.light(p.x, p.y, p.z)
      let brightness = max(Int(packed >> 4) - skyDarken, Int(packed & 15))
      guard brightness <= 13, run.random.nextDouble() <= 0.7 else { return }
      spawn(
        .firefly, x + run.random.nextDouble() * 10 - 5, y + run.random.nextDouble() * 5,
        z + run.random.nextDouble() * 10 - 5, t: t, run: &run, out: &out)
    case .potentSulfur:
      let above = fluid(p.x, p.y + 1, p.z)
      guard above.kind == 1, above.source else { return }
      for _ in 0..<2 {
        spawn(
          .sulfurBubbles, x + Double(run.random.nextFloat()),
          y + 1 + Double(run.random.nextFloat()),
          z + Double(run.random.nextFloat()), t: t, run: &run, out: &out)
      }
    case .pointedDripstone:
      let chance = run.random.nextFloat()
      guard chance <= 0.12 else { return }
      // The root is the first block above the tip that is not pointed dripstone, within ten
      // blocks through stalactites; the fluid is the one above the root.
      var root: SIMD3<Int>? = nil
      var up = p
      for _ in 1..<11 {
        up.y += 1
        let entry = record.domain.states[index(up.x, up.y, up.z)]
        if entry.blockType != "minecraft:pointed_dripstone" {
          root = up
          break
        }
        guard Self.stalactite(entry.blockType, entry.properties) else { break }
      }
      guard let root else { return }
      let above = root &+ SIMD3(0, 1, 0)
      var fluid = fluids[index(above.x, above.y, above.z)]
      if types[index(above.x, above.y, above.z)] == "minecraft:mud" && !nether { fluid = 1 }
      guard chance < 0.02 || fluid != 0 else { return }
      let lava = fluid == 2 || (fluid == 0 && nether)
      let offset = Self.offset(p, maximum: 0.125)
      spawn(
        lava ? .drippingDripstoneLava : .drippingDripstoneWater, x + 0.5 + offset.x,
        y + 0.3125 - 0.0625, z + 0.5 + offset.y, t: t, run: &run, out: &out)
    case .icicle:
      // The dust of a snow block, in its map colour.
      spawn(.fallingDust, x + 0.5, y + 0.3125 - 0.0625, z + 0.5, t: t, run: &run, out: &out)
    case .leaves(let type, _, let color):
      spawn(
        type, x + run.random.nextDouble(), y - 0.05, z + run.random.nextDouble(),
        options: ParticleOptions(color: color ?? foliage(p.x, p.y, p.z)), t: t, run: &run,
        out: &out)
    }
    _ = state
  }

  // MARK: Tables

  static let redstone = ParticleOptions(color: SIMD3(1, 0, 0))
  static let directions = [
    SIMD3(0, -1, 0), SIMD3(0, 1, 0), SIMD3(0, 0, -1), SIMD3(0, 0, 1), SIMD3(-1, 0, 0),
    SIMD3(1, 0, 0),
  ]
  /// EnchantingTableBlock.BOOKSHELF_OFFSETS: the ring two blocks out, at the table's height
  /// and one above.
  static let bookshelfOffsets: [SIMD3<Int>] = {
    var result: [SIMD3<Int>] = []
    for x in -2...2 {
      for y in 0...1 {
        for z in -2...2 where abs(x) == 2 || abs(z) == 2 { result.append(SIMD3(x, y, z)) }
      }
    }
    return result
  }()

  static func wireColor(_ power: Int) -> SIMD3<Float> {
    let f = Float(min(15, max(0, power))) / 15
    let red = f * 0.6 + (f > 0 ? 0.4 : 0.3)
    let green = min(1, max(0, f * f * 0.7 - 0.5))
    let blue = min(1, max(0, f * f * 0.6 - 0.7))
    return SIMD3(red, green, blue)
  }

  static func stalactite(_ type: String, _ properties: [String: String]) -> Bool {
    type == "minecraft:pointed_dripstone" && properties["vertical_direction"] == "down"
  }

  /// A block's random horizontal model offset (`BlockBehaviour.OffsetType.XZ`).
  static func offset(_ p: SIMD3<Int>, maximum: Double) -> SIMD2<Double> {
    let x = Int64(Int32(truncatingIfNeeded: p.x &* 3_129_871))
    var seed = x ^ Int64(p.z) &* 116_129_781 ^ 0
    seed = seed &* seed &* 42_317_861 &+ seed &* 11
    seed >>= 16
    let dx = (Double(Float(seed & 15) / 15) - 0.5) * 0.5
    let dz = (Double(Float((seed >> 8) & 15) / 15) - 0.5) * 0.5
    return SIMD2(min(max(dx, -maximum), maximum), min(max(dz, -maximum), maximum))
  }

  static func hash(_ text: String) -> UInt64 {
    var value: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in text.utf8 {
      value ^= UInt64(byte)
      value = value &* 0x100_0000_01B3
    }
    return value
  }

  /// The world's sky darkening at `time` (0 at noon, 11 at midnight), clear weather.
  static func skyDarken(_ time: Int64) -> Int {
    let day = Double(((time % 24000) + 24000) % 24000) / 24000 - 0.25
    let d = day - floor(day)
    let e = 0.5 - cos(d * .pi) / 2
    let angle = (d * 2 + e) / 3
    let f = 0.5 + 2 * min(0.25, max(-0.25, cos(angle * .pi * 2)))
    return Int((1 - f) * 11)
  }

  static func fluid(_ entry: PaletteDomain.StateEntry) -> (kind: UInt8, height: Float, source: Bool)
  {
    let level = Int(entry.properties["level"] ?? "0") ?? 0
    let amount = level == 0 || level >= 8 ? 8 : 8 - level
    switch entry.blockType {
    case "minecraft:water": return (1, Float(amount) / 9, level == 0)
    case "minecraft:lava": return (2, Float(amount) / 9, level == 0)
    case "minecraft:bubble_column", "minecraft:kelp", "minecraft:kelp_plant", "minecraft:seagrass",
      "minecraft:tall_seagrass":
      return (1, 8.0 / 9, true)
    default:
      return entry.properties["waterlogged"] == "true" ? (1, 8.0 / 9, true) : (0, 0, false)
    }
  }

  /// Whether fire burns a block (`FireBlock.canBurn`), from its name: wood of the overworld,
  /// wool, leaves, plants and the other blocks fire spreads to.
  static func flammable(_ type: String) -> Bool {
    let name = type.hasPrefix("minecraft:") ? String(type.dropFirst(10)) : type
    if name.contains("crimson") || name.contains("warped") || name.hasPrefix("potted_") {
      return false
    }
    let words = [
      "oak", "spruce", "birch", "jungle", "acacia", "mangrove", "cherry", "bamboo", "poplar",
      "wool", "carpet", "leaves", "bookshelf", "hay_block", "tnt", "vine", "coal_block",
      "dried_kelp_block", "target", "scaffolding", "short_grass", "tall_grass", "fern",
      "dead_bush", "azalea", "lectern", "composter", "beehive", "bee_nest",
    ]
    return words.contains { name.contains($0) }
  }

  /// What a state emits.
  static func emitter(_ entry: PaletteDomain.StateEntry) -> ParticleEmitter {
    let type = entry.blockType
    let name = type.hasPrefix("minecraft:") ? String(type.dropFirst(10)) : type
    let props = entry.properties
    let lit = props["lit"] == "true"
    func facing(_ key: String = "facing") -> SIMD3<Int> {
      switch props[key] {
      case "north": return SIMD3(0, 0, -1)
      case "south": return SIMD3(0, 0, 1)
      case "west": return SIMD3(-1, 0, 0)
      case "east": return SIMD3(1, 0, 0)
      case "up": return SIMD3(0, 1, 0)
      case "down": return SIMD3(0, -1, 0)
      default: return SIMD3(0, 0, -1)
      }
    }
    switch name {
    case "torch": return .torch(.flame)
    case "soul_torch": return .torch(.soulFireFlame)
    case "copper_torch": return .torch(.copperFireFlame)
    case "wall_torch": return .wallTorch(.flame, facing())
    case "soul_wall_torch": return .wallTorch(.soulFireFlame, facing())
    case "copper_wall_torch": return .wallTorch(.copperFireFlame, facing())
    case "redstone_torch": return lit ? .redstoneTorch : .none
    case "redstone_wall_torch": return lit ? .redstoneWallTorch(facing()) : .none
    case "campfire", "soul_campfire":
      return lit
        ? .campfire(signal: props["signal_fire"] == "true", lava: name == "campfire") : .none
    case "furnace": return lit ? .furnace(facing(), height: 6, flame: true) : .none
    case "blast_furnace": return lit ? .furnace(facing(), height: 9, flame: false) : .none
    case "smoker": return lit ? .smoker : .none
    case "fire": return .fire(soul: false)
    case "soul_fire": return .fire(soul: true)
    case "nether_portal": return .netherPortal
    case "end_rod": return .endRod(facing())
    case "enchanting_table": return .enchantingTable
    case "redstone_wire":
      let power = Int(props["power"] ?? "0") ?? 0
      guard power > 0 else { return .none }
      let sides = [
        (SIMD3(0, 0, -1), "north"), (SIMD3(1, 0, 0), "east"), (SIMD3(0, 0, 1), "south"),
        (SIMD3(-1, 0, 0), "west"),
      ].map { ($0.0, props[$0.1] ?? "none") }
      return .redstoneWire(power: power, sides: sides)
    case "repeater":
      return props["powered"] == "true"
        ? .repeater(facing(), delay: Int(props["delay"] ?? "1") ?? 1) : .none
    case "lever":
      guard props["powered"] == "true" else { return .none }
      let opposite = facing() &* -1
      let connected: SIMD3<Int> =
        props["face"] == "ceiling"
        ? SIMD3(0, -1, 0) : props["face"] == "floor" ? SIMD3(0, 1, 0) : facing()
      let away = connected &* -1
      return .lever(
        SIMD3(
          0.5 + 0.1 * Double(opposite.x) + 0.2 * Double(away.x),
          0.5 + 0.1 * Double(opposite.y) + 0.2 * Double(away.y),
          0.5 + 0.1 * Double(opposite.z) + 0.2 * Double(away.z)))
    case "redstone_ore", "deepslate_redstone_ore": return lit ? .redstoneOre : .none
    case "spore_blossom": return .sporeBlossom
    case "mycelium": return .mycelium
    case "crying_obsidian": return .cryingObsidian
    case "respawn_anchor": return (Int(props["charges"] ?? "0") ?? 0) > 0 ? .respawnAnchor : .none
    case "brewing_stand": return .brewingStand
    case "sculk_sensor", "calibrated_sculk_sensor":
      return props["sculk_sensor_phase"] == "active" ? .sculkSensor : .none
    case "wet_sponge": return .wetSponge
    case "bubble_column": return .bubbleColumn(down: props["drag"] == "true")
    case "ender_chest": return .enderChest
    case "end_gateway": return .endGateway
    case "end_portal": return .endPortal
    case "sand": return .fallingBlock(ParticleOptions.rgb(14_406_560), brushable: false)
    case "red_sand": return .fallingBlock(ParticleOptions.rgb(11_098_145), brushable: false)
    case "gravel": return .fallingBlock(ParticleOptions.rgb(0x807C7B), brushable: false)
    case "suspicious_sand": return .fallingBlock(ParticleOptions.rgb(0xF7E9A3), brushable: true)
    case "suspicious_gravel": return .fallingBlock(ParticleOptions.rgb(0x707070), brushable: true)
    case "anvil", "chipped_anvil", "damaged_anvil":
      return .fallingBlock(ParticleOptions.rgb(0xA7A7A7), brushable: false)
    case "dragon_egg": return .fallingBlock(.zero, brushable: false)
    case "wither_rose": return .witherRose
    case "beehive", "bee_nest": return props["honey_level"] == "5" ? .beehive : .none
    case "dried_ghast": return .driedGhast(waterlogged: props["waterlogged"] == "true")
    case "firefly_bush": return .fireflyBush
    case "potent_sulfur":
      return props["potent_sulfur_state"].map { $0 != "dry" } == true ? .potentSulfur : .none
    case "pointed_dripstone":
      return props["vertical_direction"] == "down" && props["thickness"] == "tip"
        && props["waterlogged"] != "true" ? .pointedDripstone : .none
    case "icicle":
      return props["vertical_direction"] == "down" && props["thickness"] == "tip"
        && props["waterlogged"] != "true" ? .icicle : .none
    case "oak_leaves", "jungle_leaves", "acacia_leaves", "dark_oak_leaves", "mangrove_leaves":
      return .leaves(.tintedLeaves, chance: 0.01, color: nil)
    case "birch_leaves":
      return .leaves(.tintedLeaves, chance: 0.01, color: ParticleOptions.rgb(0x80A755))
    case "azalea_leaves", "flowering_azalea_leaves":
      return .leaves(.tintedLeaves, chance: 0.01, color: ParticleOptions.rgb(0x70922D))
    case "cherry_leaves": return .leaves(.cherryLeaves, chance: 0.1, color: nil)
    case "pale_oak_leaves": return .leaves(.paleOakLeaves, chance: 0.02, color: nil)
    case "red_poplar_leaves": return .leaves(.redPoplarLeaves, chance: 0.01, color: nil)
    case "orange_poplar_leaves": return .leaves(.orangePoplarLeaves, chance: 0.01, color: nil)
    case "yellow_poplar_leaves": return .leaves(.yellowPoplarLeaves, chance: 0.01, color: nil)
    case "spawner": return .spawner
    case "trial_spawner":
      return .trialSpawner(
        state: props["trial_spawner_state"] ?? "inactive", ominous: props["ominous"] == "true")
    case "vault":
      return .vault(
        active: (props["vault_state"] ?? "inactive") != "inactive",
        ominous: props["ominous"] == "true")
    default: break
    }
    if name.hasSuffix("concrete_powder") {
      let dye = String(name.dropLast("_concrete_powder".count))
      return .fallingBlock(
        ParticleOptions.rgb(Self.dyeMapColors[dye] ?? 0x707070), brushable: false)
    }
    if name == "candle" || name.hasSuffix("_candle") {
      guard lit else { return .none }
      let count = min(4, max(1, Int(props["candles"] ?? "1") ?? 1))
      return .candles(Self.candleOffsets[count - 1])
    }
    if name == "candle_cake" || name.hasSuffix("_candle_cake") {
      return lit ? .candles([SIMD3(0.5, 1, 0.5)]) : .none
    }
    return .none
  }

  /// CandleBlock.PARTICLE_OFFSETS, by the number of candles.
  static let candleOffsets: [[SIMD3<Double>]] = [
    [SIMD3(8, 8, 8)], [SIMD3(6, 7, 8), SIMD3(10, 8, 7)],
    [SIMD3(8, 5, 10), SIMD3(6, 7, 8), SIMD3(9, 8, 7)],
    [SIMD3(7, 5, 9), SIMD3(10, 7, 9), SIMD3(6, 7, 6), SIMD3(9, 8, 6)],
  ].map { $0.map { $0 / 16 } }

  /// The map colours of the dyes, which concrete powder's falling dust takes.
  static let dyeMapColors: [String: Int] = [
    "white": 0xFFFFFF, "orange": 0xD87F33, "magenta": 0xB24CD8, "light_blue": 0x6699D8,
    "yellow": 0xE5E533, "lime": 0x7FCC19, "pink": 0xF27FA5, "gray": 0x4C4C4C,
    "light_gray": 0x999999, "cyan": 0x4C7F99, "purple": 0x7F3FB2, "blue": 0x334CB2,
    "brown": 0x664C33, "green": 0x667F33, "red": 0x993333, "black": 0x191919,
  ]
}

/// Block tags from the assets' `data/minecraft/tags/block/`, with the tags they name resolved.
struct BlockTags {
  let assets: VanillaAssets

  // The tags resolved of each assets folder, by folder and tag: read once per process.
  private static let cache = Mutex<[String: Set<String>]>([:])

  /// The block ids (with `minecraft:`) of tag `name`; empty when the tag cannot be read.
  func resolve(_ name: String) -> Set<String> {
    let key = assets.root.path + "|" + name
    if let kept = Self.cache.withLock({ $0[key] }) { return kept }
    let read = resolve(name, depth: 0)
    Self.cache.withLock { $0[key] = read }
    return read
  }

  private func resolve(_ name: String, depth: Int) -> Set<String> {
    guard depth < 16 else { return [] }
    let url = assets.root.appendingPathComponent("data/minecraft/tags/block/\(name).json")
    guard let data = try? Data(contentsOf: url),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let values = json["values"] as? [Any]
    else { return [] }
    var result = Set<String>()
    for value in values {
      let id = (value as? String) ?? ((value as? [String: Any])?["id"] as? String) ?? ""
      if id.hasPrefix("#") {
        let tag = String(id.dropFirst())
        result.formUnion(
          resolve(tag.hasPrefix("minecraft:") ? String(tag.dropFirst(10)) : tag, depth: depth + 1))
      } else if !id.isEmpty {
        result.insert(id.contains(":") ? id : "minecraft:" + id)
      }
    }
    return result
  }
}
