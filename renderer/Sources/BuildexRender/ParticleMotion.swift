import Foundation
import simd

/// Every particle type the renderer draws, by the game's particle id without `minecraft:`.
enum ParticleType: String, CaseIterable, Sendable {
  case bubbleColumnUp = "bubble_column_up"
  case bubblePop = "bubble_pop"
  case campfireCosySmoke = "campfire_cosy_smoke"
  case campfireSignalSmoke = "campfire_signal_smoke"
  case cherryLeaves = "cherry_leaves"
  case copperFireFlame = "copper_fire_flame"
  case currentDown = "current_down"
  case drippingDripstoneLava = "dripping_dripstone_lava"
  case drippingDripstoneWater = "dripping_dripstone_water"
  case drippingHoney = "dripping_honey"
  case drippingLava = "dripping_lava"
  case drippingObsidianTear = "dripping_obsidian_tear"
  case drippingWater = "dripping_water"
  case dust
  case dustColorTransition = "dust_color_transition"
  case enchant
  case endRod = "end_rod"
  case fallingDripstoneLava = "falling_dripstone_lava"
  case fallingDripstoneWater = "falling_dripstone_water"
  case fallingDust = "falling_dust"
  case fallingHoney = "falling_honey"
  case fallingLava = "falling_lava"
  case fallingObsidianTear = "falling_obsidian_tear"
  case fallingSporeBlossom = "falling_spore_blossom"
  case fallingWater = "falling_water"
  case firefly
  case flame
  case happyVillager = "happy_villager"
  case landingHoney = "landing_honey"
  case landingLava = "landing_lava"
  case landingObsidianTear = "landing_obsidian_tear"
  case largeSmoke = "large_smoke"
  case lava
  case mycelium
  case orangePoplarLeaves = "orange_poplar_leaves"
  case paleOakLeaves = "pale_oak_leaves"
  case portal
  case redPoplarLeaves = "red_poplar_leaves"
  case reversePortal = "reverse_portal"
  case smallFlame = "small_flame"
  case smoke
  case soulFireFlame = "soul_fire_flame"
  case splash
  case sporeBlossomAir = "spore_blossom_air"
  case sulfurBubbles = "sulfur_bubbles"
  case tintedLeaves = "tinted_leaves"
  case whiteSmoke = "white_smoke"
  case yellowPoplarLeaves = "yellow_poplar_leaves"
}

/// What a particle is spawned with besides its place and speed: a dust's colour and scale, a
/// transition's second colour, the colour of falling dust and tinted leaves.
struct ParticleOptions {
  var color = SIMD3<Float>(1, 1, 1)
  var toColor = SIMD3<Float>(1, 1, 1)
  var scale: Float = 1

  static let none = ParticleOptions()
  static func rgb(_ value: Int) -> SIMD3<Float> {
    SIMD3(Float((value >> 16) & 255), Float((value >> 8) & 255), Float(value & 255)) / 255
  }
}

/// A random generator for particles: SplitMix64, seeded from a capture's content and a block
/// position, never from the clock. The helpers draw as the game's `RandomSource` does.
struct ParticleRandom {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  static func mix(_ value: UInt64) -> UInt64 {
    var z = value &+ 0x9E37_79B9_7F4A_7C15
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  mutating func next() -> UInt64 {
    state = state &+ 0x9E37_79B9_7F4A_7C15
    return Self.mix(state &- 0x9E37_79B9_7F4A_7C15)
  }

  /// In [0, 1).
  mutating func nextFloat() -> Float { Float(next() >> 40) / Float(1 << 24) }
  mutating func nextDouble() -> Double { Double(next() >> 11) / Double(1 << 53) }
  /// In 0 ..< bound (bound > 0).
  mutating func nextInt(_ bound: Int) -> Int { Int(next() % UInt64(max(1, bound))) }
  mutating func nextBoolean() -> Bool { next() >> 63 == 1 }
  mutating func nextGaussian() -> Double {
    let u = max(1e-12, nextDouble())
    let v = nextDouble()
    return sqrt(-2 * log(u)) * cos(2 * .pi * v)
  }
  /// In min ... max.
  mutating func between(_ low: Int, _ high: Int) -> Int { low + nextInt(high - low + 1) }
  mutating func between(_ low: Float, _ high: Float) -> Float { low + nextFloat() * (high - low) }
  /// A count from a Poisson distribution of `mean` (Knuth's method; means here stay small).
  mutating func poisson(_ mean: Double) -> Int {
    guard mean > 0 else { return 0 }
    if mean > 500 { return max(0, Int((mean + sqrt(mean) * nextGaussian()).rounded())) }
    let limit = exp(-mean)
    var product = nextDouble()
    var count = 0
    while product > limit {
      count += 1
      product *= nextDouble()
    }
    return count
  }
}

/// One particle while it lives, with the fields of the game's particle classes it needs.
struct Particle {
  enum Light {
    /// The light of the cell it is in.
    case cell
    /// The cell's light with block light 15.
    case blockFull
    /// Full bright.
    case full
    /// The cell's block light raised by `emission` (0 to 1) of full, as flames brighten.
    case cellPlus(Float)
    /// Only block light, `value` of 240 (fireflies glow by themselves).
    case blockOnly(Float)
  }

  var type: ParticleType
  var x: Double, y: Double, z: Double
  var xo: Double, yo: Double, zo: Double
  var xd = 0.0, yd = 0.0, zd = 0.0
  var age = 0
  var lifetime = 0
  var gravity: Float = 0
  var friction: Float = 0.98
  var hasPhysics = true
  var onGround = false
  var stoppedByCollision = false
  var speedUpWhenYMotionIsBlocked = false
  var removed = false
  var width: Float = 0.2
  var height: Float = 0.2
  var quadSize: Float = 0.2
  var color = SIMD3<Float>(1, 1, 1)
  var alpha: Float = 1
  var roll: Float = 0
  var oRoll: Float = 0
  /// The sprite shown, an index into the type's sprite set.
  var sprite = 0
  var spriteCount = 1
  /// Whether the sprite follows the age (`setSpriteFromAge`).
  var spriteFromAge = false
  // Values of one class or another: start positions, flow and swirl, spin, a second colour.
  var start = SIMD3<Double>.zero
  var flow = SIMD2<Double>.zero
  var swirlPeriod = 0.0
  var rotSpeed: Float = 0
  var spinAcceleration: Float = 0
  var windBig: Float = 0
  var swirl = false
  var flowAway = false
  var glowing = false
  var toColor = SIMD3<Float>(1, 1, 1)
  var fade: SIMD3<Float>? = nil
  var yEnd = 0.0
  var yPrevious = 0.0
  var sizeStart: Float = 0

  init(_ type: ParticleType, _ x: Double, _ y: Double, _ z: Double) {
    self.type = type
    self.x = x
    self.y = y
    self.z = z
    xo = x
    yo = y
    zo = z
  }

  /// The quad's half-width at the picture's instant.
  var size: Float {
    let s = Float(age) / Float(max(1, lifetime))
    switch type {
    case .flame, .soulFireFlame, .copperFireFlame, .smallFlame: return quadSize * (1 - s * s * 0.5)
    case .smoke, .largeSmoke, .whiteSmoke, .dust, .dustColorTransition, .fallingDust:
      return quadSize * min(1, max(0, s * 32))
    case .lava: return quadSize * (1 - s * s)
    case .portal:
      let t = 1 - s
      return quadSize * (1 - t * t)
    case .reversePortal: return quadSize * (1 - Float(age) / (Float(max(1, lifetime)) * 1.5))
    default: return quadSize
    }
  }

  /// How the particle is lit at the picture's instant.
  var light: Light {
    let s = Float(age) / Float(max(1, lifetime))
    switch type {
    case .flame, .soulFireFlame, .copperFireFlame, .smallFlame: return .cellPlus(s)
    case .portal, .reversePortal, .enchant: return .cellPlus(s * s * s * s)
    case .lava: return .blockFull
    case .endRod: return .full
    case .firefly: return .blockOnly(Self.fade(min(1, max(0, s)), 0.1, 0.3))
    case .drippingObsidianTear, .fallingObsidianTear, .landingObsidianTear, .drippingLava,
      .fallingLava, .landingLava, .drippingDripstoneLava, .fallingDripstoneLava:
      return .blockFull
    default: return .cell
    }
  }

  /// Whether it is drawn with the translucent particles, sorted with translucent blocks.
  var translucent: Bool {
    switch type {
    case .campfireCosySmoke, .campfireSignalSmoke, .endRod, .firefly: return true
    default: return false
    }
  }

  /// The colour at the picture's instant: a colour transition is part way.
  var shownColor: SIMD3<Float> {
    guard type == .dustColorTransition else { return color }
    let a = Float(age) / (Float(lifetime) + 1)
    return color + (toColor - color) * a
  }

  static func fade(_ progress: Float, _ fadeIn: Float, _ fadeOut: Float) -> Float {
    if progress >= 1 - fadeIn { return (1 - progress) / fadeIn }
    return progress <= fadeOut ? progress / fadeOut : 1
  }
}

/// What particles move through: whether a cell stops them, the fluid in it and how high.
protocol ParticleSpace {
  /// Whether the cell's collision shape is a full cube.
  func solid(_ x: Int, _ y: Int, _ z: Int) -> Bool
  /// 0 none, 1 water, 2 lava; the height of its surface in the cell; whether it is a source.
  func fluid(_ x: Int, _ y: Int, _ z: Int) -> (kind: UInt8, height: Float, source: Bool)
  /// Whether the cell is air.
  func air(_ x: Int, _ y: Int, _ z: Int) -> Bool
}

/// The game's particle providers and particle classes, as far as the particles drawn need:
/// how each is made and how it moves each tick. Positions are world blocks.
enum ParticleMotion {
  /// The particle a provider makes of `type` at a place with a speed (`xa`, `ya`, `za`, the
  /// provider's own arguments) and options; nil when the type makes none there.
  static func make(
    _ type: ParticleType, _ x: Double, _ y: Double, _ z: Double, _ xa: Double, _ ya: Double,
    _ za: Double, options: ParticleOptions, sprites: Int, random r: inout ParticleRandom
  ) -> Particle {
    var p = Particle(type, x, y, z)
    p.spriteCount = max(1, sprites)
    // Particle(level, x, y, z): a lifetime of its own, replaced by most classes.
    p.lifetime = Int(4 / (r.nextFloat() * 0.9 + 0.1))
    // SingleQuadParticle: a size between 0.1 and 0.2.
    func quad() { p.quadSize = 0.1 * (r.nextFloat() * 0.5 + 0.5) * 2 }
    // Particle(level, x, y, z, xa, ya, za): the given speed with a random push.
    func pushed(_ xa: Double, _ ya: Double, _ za: Double) {
      p.xd = xa + Double((r.nextFloat() * 2 - 1) * 0.4)
      p.yd = ya + Double((r.nextFloat() * 2 - 1) * 0.4)
      p.zd = za + Double((r.nextFloat() * 2 - 1) * 0.4)
      let speed = Double((r.nextFloat() + r.nextFloat() + 1) * 0.15)
      let length = max(1e-9, sqrt(p.xd * p.xd + p.yd * p.yd + p.zd * p.zd))
      p.xd = p.xd / length * speed * 0.4
      p.yd = p.yd / length * speed * 0.4 + 0.1
      p.zd = p.zd / length * speed * 0.4
    }
    func randomSprite() { p.sprite = r.nextInt(p.spriteCount) }
    func size(_ w: Float, _ h: Float) {
      p.width = w
      p.height = h
    }
    func scale(_ s: Float) {
      p.quadSize *= s
      size(0.2 * s, 0.2 * s)
    }
    switch type {
    case .flame, .soulFireFlame, .copperFireFlame, .smallFlame:
      pushed(xa, ya, za)
      quad()
      p.friction = 0.96
      p.xd = p.xd * 0.01 + xa
      p.yd = p.yd * 0.01 + ya
      p.zd = p.zd * 0.01 + za
      p.x += Double((r.nextFloat() - r.nextFloat()) * 0.05)
      p.y += Double((r.nextFloat() - r.nextFloat()) * 0.05)
      p.z += Double((r.nextFloat() - r.nextFloat()) * 0.05)
      p.xo = p.x
      p.yo = p.y
      p.zo = p.z
      p.lifetime = Int(8 / (Double(r.nextFloat()) * 0.8 + 0.2)) + 4
      p.hasPhysics = false
      randomSprite()
      if type == .smallFlame { scale(0.5) }
    case .smoke, .largeSmoke, .whiteSmoke:
      let s: Float = type == .largeSmoke ? 2.5 : 1
      pushed(0, 0, 0)
      quad()
      p.friction = 0.96
      p.gravity = -0.1
      p.speedUpWhenYMotionIsBlocked = true
      p.xd = p.xd * 0.1 + xa
      p.yd = p.yd * 0.1 + ya
      p.zd = p.zd * 0.1 + za
      let gray = r.nextFloat() * 0.3
      p.color = SIMD3(repeating: gray)
      p.quadSize *= 0.75 * s
      p.lifetime = max(1, Int(8 / (Double(r.nextFloat()) * 0.8 + 0.2) * Double(s)))
      p.spriteFromAge = true
      if type == .whiteSmoke { p.color = SIMD3(0.729_411_8, 0.694_117_67, 0.760_784_3) }
    case .dust, .dustColorTransition:
      pushed(xa, ya, za)
      quad()
      p.friction = 0.96
      p.speedUpWhenYMotionIsBlocked = true
      p.xd *= 0.1
      p.yd *= 0.1
      p.zd *= 0.1
      p.quadSize *= 0.75 * options.scale
      let base = Int(8 / (r.nextDouble() * 0.8 + 0.2))
      p.lifetime = max(1, Int(Float(base) * options.scale))
      p.spriteFromAge = true
      let factor = r.nextFloat() * 0.4 + 0.6
      func vary(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(
          (r.nextFloat() * 0.2 + 0.8) * c.x * factor, (r.nextFloat() * 0.2 + 0.8) * c.y * factor,
          (r.nextFloat() * 0.2 + 0.8) * c.z * factor)
      }
      p.color = vary(options.color)
      if type == .dustColorTransition { p.toColor = vary(options.toColor) }
    case .campfireCosySmoke, .campfireSignalSmoke:
      quad()
      scale(3)
      size(0.25, 0.25)
      p.lifetime = r.nextInt(50) + (type == .campfireSignalSmoke ? 280 : 80)
      p.gravity = 3.0e-6
      p.xd = xa
      p.yd = ya + Double(r.nextFloat() / 500)
      p.zd = za
      randomSprite()
      p.alpha = type == .campfireSignalSmoke ? 0.95 : 0.9
    case .lava:
      pushed(0, 0, 0)
      quad()
      p.gravity = 0.75
      p.friction = 0.999
      p.xd *= 0.8
      p.zd *= 0.8
      p.yd = Double(r.nextFloat() * 0.4 + 0.05)
      p.quadSize *= r.nextFloat() * 2 + 0.2
      p.lifetime = Int(16 / (Double(r.nextFloat()) * 0.8 + 0.2))
    case .drippingWater, .drippingLava, .drippingDripstoneWater, .drippingDripstoneLava,
      .drippingHoney, .drippingObsidianTear:
      quad()
      size(0.01, 0.01)
      p.gravity = 0.06 * 0.02
      p.lifetime = 40
      switch type {
      case .drippingWater, .drippingDripstoneWater: p.color = SIMD3(0.2, 0.3, 1)
      case .drippingHoney:
        p.gravity = 0.06 * 0.01
        p.lifetime = 100
        p.color = SIMD3(0.622, 0.508, 0.082)
      case .drippingObsidianTear:
        p.gravity = 0.06 * 0.01
        p.lifetime = 100
        p.color = SIMD3(0.511_718_75, 0.031_25, 0.890_625)
      default: p.color = SIMD3(1, 16.0 / 16, 4.0 / 8)
      }
    case .fallingWater, .fallingLava, .fallingDripstoneWater, .fallingDripstoneLava,
      .fallingHoney, .fallingObsidianTear:
      quad()
      size(0.01, 0.01)
      p.gravity = 0.06
      p.xd = xa
      p.yd = ya
      p.zd = za
      p.lifetime = Int(64 / (Double(r.nextFloat()) * 0.8 + 0.2))
      switch type {
      case .fallingWater, .fallingDripstoneWater: p.color = SIMD3(0.2, 0.3, 1)
      case .fallingLava, .fallingDripstoneLava: p.color = SIMD3(1, 0.285_714_3, 0.083_333_336)
      case .fallingHoney:
        p.gravity = 0.01
        p.color = SIMD3(0.582, 0.448, 0.082)
      default:
        p.gravity = 0.01
        p.color = SIMD3(0.511_718_75, 0.031_25, 0.890_625)
      }
    case .fallingSporeBlossom:
      quad()
      size(0.01, 0.01)
      p.lifetime = Int(64 / r.between(0.1, 0.9))
      p.gravity = 0.005
      p.color = SIMD3(0.32, 0.5, 0.22)
    case .landingLava, .landingHoney, .landingObsidianTear:
      quad()
      size(0.01, 0.01)
      p.gravity = 0.06
      p.lifetime = Int(16 / (Double(r.nextFloat()) * 0.8 + 0.2))
      switch type {
      case .landingLava: p.color = SIMD3(1, 0.285_714_3, 0.083_333_336)
      case .landingHoney:
        p.lifetime = Int(128 / (Double(r.nextFloat()) * 0.8 + 0.2))
        p.color = SIMD3(0.522, 0.408, 0.082)
      default:
        p.lifetime = Int(28 / (Double(r.nextFloat()) * 0.8 + 0.2))
        p.color = SIMD3(0.511_718_75, 0.031_25, 0.890_625)
      }
    case .splash:
      pushed(0, 0, 0)
      quad()
      p.xd *= 0.3
      p.yd = Double(r.nextFloat() * 0.2 + 0.1)
      p.zd *= 0.3
      size(0.01, 0.01)
      p.gravity = 0.04
      p.lifetime = Int(8 / (Double(r.nextFloat()) * 0.8 + 0.2))
      randomSprite()
    case .cherryLeaves, .paleOakLeaves, .tintedLeaves, .redPoplarLeaves, .orangePoplarLeaves,
      .yellowPoplarLeaves:
      quad()
      randomSprite()
      let cherry = type == .cherryLeaves
      let fall: Float = cherry ? 0.25 : 0.07
      p.windBig = cherry ? 2 : 10
      p.swirl = !cherry
      p.flowAway = cherry
      let s: Float = cherry ? 1 : 2
      p.rotSpeed = (r.nextBoolean() ? -30 : 30) * .pi / 180
      p.spinAcceleration = (r.nextBoolean() ? -5 : 5) * .pi / 180
      p.lifetime = 300
      p.gravity = fall * 1.2 * 0.0025
      let size0 = s * (r.nextBoolean() ? 0.05 : 0.075)
      p.quadSize = size0
      size(size0, size0)
      p.friction = 1
      p.yd = cherry ? 0 : -0.021
      let random = Double(r.nextFloat())
      p.flow = SIMD2(
        cos(random * 60 * .pi / 180) * Double(p.windBig),
        sin(random * 60 * .pi / 180) * Double(p.windBig))
      p.swirlPeriod = (1000 + random * 3000) * .pi / 180
      if type == .tintedLeaves { p.color = options.color }
    case .portal, .reversePortal:
      quad()
      p.xd = xa
      p.yd = ya
      p.zd = za
      p.start = SIMD3(x, y, z)
      p.quadSize = 0.1 * (r.nextFloat() * 0.2 + 0.5)
      let brightness = r.nextFloat() * 0.6 + 0.4
      p.color = SIMD3(brightness * 0.9, brightness * 0.3, brightness)
      p.lifetime = Int(r.nextFloat() * 10) + 40
      p.hasPhysics = false
      randomSprite()
      if type == .reversePortal {
        p.quadSize *= 1.5
        p.lifetime = Int(r.nextFloat() * 2) + 60
      }
    case .endRod:
      quad()
      p.friction = 0.91
      p.gravity = 0.0125
      p.xd = xa
      p.yd = ya
      p.zd = za
      p.quadSize *= 0.75
      p.lifetime = 60 + r.nextInt(12)
      p.fade = ParticleOptions.rgb(15_916_745)
      p.spriteFromAge = true
      p.hasPhysics = false
    case .enchant:
      quad()
      p.xd = xa
      p.yd = ya
      p.zd = za
      p.start = SIMD3(x, y, z)
      p.xo = x + xa
      p.yo = y + ya
      p.zo = z + za
      p.x = p.xo
      p.y = p.yo
      p.z = p.zo
      p.quadSize = 0.1 * (r.nextFloat() * 0.5 + 0.2)
      let brightness = r.nextFloat() * 0.6 + 0.4
      p.color = SIMD3(0.9 * brightness, 0.9 * brightness, brightness)
      p.hasPhysics = false
      p.lifetime = Int(r.nextFloat() * 10) + 30
      randomSprite()
    case .mycelium, .happyVillager:
      pushed(xa, ya, za)
      quad()
      let brightness = r.nextFloat() * 0.1 + 0.2
      p.color = SIMD3(repeating: brightness)
      size(0.02, 0.02)
      p.quadSize *= r.nextFloat() * 0.6 + 0.5
      p.xd *= 0.02
      p.yd *= 0.02
      p.zd *= 0.02
      p.lifetime = Int(20 / (Double(r.nextFloat()) * 0.8 + 0.2))
      p.hasPhysics = false
      if type == .happyVillager { p.color = SIMD3(1, 1, 1) }
      randomSprite()
    case .sporeBlossomAir:
      p.y -= 0.125
      p.yo = p.y
      pushed(0, -0.8, 0)
      quad()
      size(0.01, 0.01)
      p.quadSize *= r.nextFloat() * 0.6 + 0.6
      p.hasPhysics = false
      p.friction = 1
      p.lifetime = r.between(500, 1000)
      p.gravity = 0.01
      p.color = SIMD3(0.32, 0.5, 0.22)
    case .fallingDust:
      quad()
      p.color = options.color
      p.quadSize *= 0.674_999_95
      let base = Int(32 / (Double(r.nextFloat()) * 0.8 + 0.2))
      p.lifetime = max(1, Int(Float(base) * 0.9))
      p.spriteFromAge = true
      p.rotSpeed = (r.nextFloat() - 0.5) * 0.1
      p.roll = r.nextFloat() * .pi * 2
      p.oRoll = p.roll
    case .bubbleColumnUp:
      quad()
      p.gravity = -0.125
      p.friction = 0.85
      size(0.02, 0.02)
      p.quadSize *= r.nextFloat() * 0.6 + 0.2
      p.xd = xa * 0.2 + Double((r.nextFloat() * 2 - 1) * 0.02)
      p.yd = ya * 0.2 + Double((r.nextFloat() * 2 - 1) * 0.02)
      p.zd = za * 0.2 + Double((r.nextFloat() * 2 - 1) * 0.02)
      p.lifetime = Int(40 / (Double(r.nextFloat()) * 0.8 + 0.2))
    case .bubblePop:
      quad()
      p.xd = xa
      p.yd = ya
      p.zd = za
      p.lifetime = 4
      p.gravity = 0.008
      p.spriteFromAge = true
    case .currentDown:
      quad()
      p.lifetime = Int(r.nextFloat() * 60) + 30
      p.hasPhysics = false
      p.yd = -0.05
      size(0.02, 0.02)
      p.quadSize *= r.nextFloat() * 0.6 + 0.2
      p.gravity = 0.002
    case .firefly:
      let ya = r.nextBoolean() ? ya : -ya
      pushed(0.5 - r.nextDouble(), ya, 0.5 - r.nextDouble())
      quad()
      p.speedUpWhenYMotionIsBlocked = true
      p.friction = 0.96
      p.quadSize *= 0.75
      p.xd *= 0.8
      p.yd *= 0.8
      p.zd *= 0.8
      p.lifetime = r.between(200, 300)
      scale(1.5)
      p.alpha = 0
    case .sulfurBubbles:
      quad()
      p.gravity = -0.04
      p.friction = 0.85
      size(0.02, 0.02)
      p.xd = Double((r.nextFloat() * 2 - 1) * 0.02)
      p.zd = Double((r.nextFloat() * 2 - 1) * 0.02)
      p.sizeStart = 0.02 + 0.02 * r.nextFloat()
      p.quadSize = p.sizeStart
      p.lifetime = Int.max
      p.start.y = p.yo
      p.yEnd = p.yo + 3
      p.yPrevious = y
    }
    if p.spriteFromAge { p.sprite = spriteAt(p) }
    return p
  }

  /// `SpriteSet.get(age, lifetime)`.
  static func spriteAt(_ p: Particle) -> Int {
    guard p.lifetime > 0 else { return 0 }
    return min(p.spriteCount - 1, max(0, p.age * (p.spriteCount - 1) / p.lifetime))
  }

  /// A child a particle spawns while it moves: a lava pop's smoke, a drip's fall and splash.
  struct Child {
    var type: ParticleType
    var position: SIMD3<Double>
    var speed: SIMD3<Double>
  }

  /// One tick of `p`, as its class ticks it. Children it spawns are appended to `children`.
  static func tick(
    _ p: inout Particle, space: some ParticleSpace, random r: inout ParticleRandom,
    children: inout [Child]
  ) {
    p.xo = p.x
    p.yo = p.y
    p.zo = p.z
    func base() {
      if p.age >= p.lifetime {
        p.age += 1
        p.removed = true
        return
      }
      p.age += 1
      p.yd -= 0.04 * Double(p.gravity)
      move(&p, p.xd, p.yd, p.zd, space)
      if p.speedUpWhenYMotionIsBlocked, p.y == p.yo {
        p.xd *= 1.1
        p.zd *= 1.1
      }
      p.xd *= Double(p.friction)
      p.yd *= Double(p.friction)
      p.zd *= Double(p.friction)
      if p.onGround {
        p.xd *= 0.7
        p.zd *= 0.7
      }
    }
    func inFluid(_ kind: UInt8) -> Bool {
      let cell = floor(SIMD3(p.x, p.y, p.z))
      let fluid = space.fluid(Int(cell.x), Int(cell.y), Int(cell.z))
      return fluid.kind == kind && p.y < cell.y + Double(fluid.height)
    }
    switch p.type {
    case .flame, .soulFireFlame, .copperFireFlame, .smallFlame, .smoke, .largeSmoke, .whiteSmoke,
      .dust, .dustColorTransition, .endRod:
      base()
      if p.spriteFromAge, !p.removed { p.sprite = spriteAt(p) }
      if p.type == .endRod, !p.removed, p.age > p.lifetime / 2 {
        p.alpha = 1 - (Float(p.age) - Float(p.lifetime / 2)) / Float(p.lifetime)
        if let fade = p.fade { p.color += (fade - p.color) * 0.2 }
      }
    case .campfireCosySmoke, .campfireSignalSmoke:
      if p.age < p.lifetime, p.alpha > 0 {
        p.age += 1
        p.xd += Double(r.nextFloat() / 5000 * (r.nextBoolean() ? 1 : -1))
        p.zd += Double(r.nextFloat() / 5000 * (r.nextBoolean() ? 1 : -1))
        p.yd -= Double(p.gravity)
        move(&p, p.xd, p.yd, p.zd, space)
        if p.age >= p.lifetime - 60, p.alpha > 0.01 { p.alpha -= 0.015 }
      } else {
        p.age += 1
        p.removed = true
      }
    case .lava:
      base()
      if !p.removed {
        let odds = Float(p.age) / Float(p.lifetime)
        if r.nextFloat() > odds {
          children.append(
            Child(type: .smoke, position: SIMD3(p.x, p.y, p.z), speed: SIMD3(p.xd, p.yd, p.zd)))
        }
      }
    case .drippingWater, .drippingLava, .drippingDripstoneWater, .drippingDripstoneLava,
      .drippingHoney, .drippingObsidianTear:
      p.age += 1
      if p.type == .drippingLava || p.type == .drippingDripstoneLava {
        p.color = SIMD3(1, 16 / Float(40 - p.lifetime + 16), 4 / Float(40 - p.lifetime + 8))
      }
      p.lifetime -= 1
      if p.lifetime < 0 {
        p.removed = true
        let fall: ParticleType
        switch p.type {
        case .drippingWater: fall = .fallingWater
        case .drippingLava: fall = .fallingLava
        case .drippingDripstoneWater: fall = .fallingDripstoneWater
        case .drippingDripstoneLava: fall = .fallingDripstoneLava
        case .drippingHoney: fall = .fallingHoney
        default: fall = .fallingObsidianTear
        }
        children.append(
          Child(type: fall, position: SIMD3(p.x, p.y, p.z), speed: SIMD3(p.xd, p.yd, p.zd)))
        return
      }
      p.yd -= Double(p.gravity)
      move(&p, p.xd, p.yd, p.zd, space)
      p.xd *= 0.02
      p.yd *= 0.02
      p.zd *= 0.02
      p.xd *= 0.98
      p.yd *= 0.98
      p.zd *= 0.98
      if let kind = dripFluid(p.type), inFluid(kind) { p.removed = true }
    case .fallingWater, .fallingLava, .fallingDripstoneWater, .fallingDripstoneLava,
      .fallingHoney, .fallingObsidianTear, .fallingSporeBlossom, .landingLava, .landingHoney,
      .landingObsidianTear:
      p.age += 1
      p.lifetime -= 1
      if p.lifetime < 0 {
        p.removed = true
        return
      }
      p.yd -= Double(p.gravity)
      move(&p, p.xd, p.yd, p.zd, space)
      if p.onGround {
        switch p.type {
        case .fallingWater, .fallingDripstoneWater:
          p.removed = true
          children.append(Child(type: .splash, position: SIMD3(p.x, p.y, p.z), speed: .zero))
        case .fallingLava, .fallingDripstoneLava:
          p.removed = true
          children.append(Child(type: .landingLava, position: SIMD3(p.x, p.y, p.z), speed: .zero))
        case .fallingHoney:
          p.removed = true
          children.append(
            Child(type: .landingHoney, position: SIMD3(p.x, p.y, p.z), speed: .zero))
        case .fallingObsidianTear:
          p.removed = true
          children.append(
            Child(type: .landingObsidianTear, position: SIMD3(p.x, p.y, p.z), speed: .zero))
        case .fallingSporeBlossom: p.removed = true
        default: break
        }
        if p.removed { return }
      }
      p.xd *= 0.98
      p.yd *= 0.98
      p.zd *= 0.98
      if let kind = dripFluid(p.type), inFluid(kind) { p.removed = true }
    case .splash:
      p.age += 1
      p.lifetime -= 1
      if p.lifetime < 0 {
        p.removed = true
        return
      }
      p.yd -= Double(p.gravity)
      move(&p, p.xd, p.yd, p.zd, space)
      p.xd *= 0.98
      p.yd *= 0.98
      p.zd *= 0.98
      if p.onGround {
        if r.nextFloat() < 0.5 { p.removed = true }
        p.xd *= 0.7
        p.zd *= 0.7
      }
      let cell = floor(SIMD3(p.x, p.y, p.z))
      let (cx, cy, cz) = (Int(cell.x), Int(cell.y), Int(cell.z))
      let top = max(space.solid(cx, cy, cz) ? 1 : 0, space.fluid(cx, cy, cz).height)
      if top > 0, p.y < cell.y + Double(top) { p.removed = true }
    case .cherryLeaves, .paleOakLeaves, .tintedLeaves, .redPoplarLeaves, .orangePoplarLeaves,
      .yellowPoplarLeaves:
      p.age += 1
      p.lifetime -= 1
      if p.lifetime < 0 {
        p.removed = true
        return
      }
      let relative = min(Double(300 - p.lifetime) / 300, 1)
      var xa = 0.0
      var za = 0.0
      if p.flowAway {
        xa += p.flow.x * pow(relative, 1.25)
        za += p.flow.y * pow(relative, 1.25)
      }
      if p.swirl {
        xa += relative * cos(relative * p.swirlPeriod) * Double(p.windBig)
        za += relative * sin(relative * p.swirlPeriod) * Double(p.windBig)
      }
      p.xd += xa * 0.0025
      p.zd += za * 0.0025
      p.yd -= Double(p.gravity)
      p.rotSpeed += p.spinAcceleration / 20
      p.oRoll = p.roll
      p.roll += p.rotSpeed / 20
      move(&p, p.xd, p.yd, p.zd, space)
      if p.onGround || (p.lifetime < 299 && (p.xd == 0 || p.zd == 0)) { p.removed = true }
    case .portal:
      p.age += 1
      if p.age > p.lifetime {
        p.removed = true
        return
      }
      let a = Float(p.age) / Float(p.lifetime)
      let along = Double(1 - (-a + a * a * 2))
      p.x = p.start.x + p.xd * along
      p.y = p.start.y + p.yd * along + Double(1 - a)
      p.z = p.start.z + p.zd * along
    case .reversePortal:
      p.age += 1
      if p.age > p.lifetime {
        p.removed = true
        return
      }
      let speed = Double(Float(p.age) / Float(p.lifetime))
      p.x += p.xd * speed
      p.y += p.yd * speed
      p.z += p.zd * speed
    case .enchant:
      p.age += 1
      if p.age > p.lifetime {
        p.removed = true
        return
      }
      let along = 1 - Float(p.age) / Float(p.lifetime)
      var pp = 1 - along
      pp *= pp
      pp *= pp
      p.x = p.start.x + p.xd * Double(along)
      p.y = p.start.y + p.yd * Double(along) - Double(pp * 1.2)
      p.z = p.start.z + p.zd * Double(along)
    case .mycelium, .happyVillager:
      p.age += 1
      p.lifetime -= 1
      if p.lifetime < 0 {
        p.removed = true
        return
      }
      move(&p, p.xd, p.yd, p.zd, space)
      p.xd *= 0.99
      p.yd *= 0.99
      p.zd *= 0.99
    case .sporeBlossomAir:
      base()
    case .fallingDust:
      p.age += 1
      if p.age > p.lifetime {
        p.removed = true
        return
      }
      p.sprite = spriteAt(p)
      p.oRoll = p.roll
      p.roll += .pi * p.rotSpeed * 2
      if p.onGround {
        p.roll = 0
        p.oRoll = 0
      }
      move(&p, p.xd, p.yd, p.zd, space)
      p.yd -= 0.003
      p.yd = max(p.yd, -0.14)
    case .bubbleColumnUp:
      base()
      if !p.removed, !inFluid(1) {
        p.removed = true
        // BubbleColumnUpParticleOptions.HALF_POP: half the bubbles that leave the water pop.
        if r.nextFloat() < 0.5 {
          children.append(Child(type: .bubblePop, position: SIMD3(p.x, p.y, p.z), speed: .zero))
        }
      }
    case .bubblePop:
      p.age += 1
      if p.age > p.lifetime {
        p.removed = true
        return
      }
      p.yd -= Double(p.gravity)
      move(&p, p.xd, p.yd, p.zd, space)
      p.sprite = spriteAt(p)
    case .currentDown:
      p.age += 1
      if p.age > p.lifetime {
        p.removed = true
        return
      }
      let angle = Float(p.age - 1) * 0.08
      p.xd += Double(0.5 * cos(angle))
      p.zd += Double(0.5 * sin(angle))
      p.xd *= 0.07
      p.zd *= 0.07
      move(&p, p.xd, p.yd, p.zd, space)
      if !inFluid(1) || p.onGround { p.removed = true }
    case .firefly:
      base()
      if p.removed { return }
      let cell = floor(SIMD3(p.x, p.y, p.z))
      if !space.air(Int(cell.x), Int(cell.y), Int(cell.z)) {
        p.removed = true
      } else {
        p.alpha = Particle.fade(min(1, max(0, Float(p.age) / Float(p.lifetime))), 0.3, 0.5)
        if r.nextFloat() > 0.95 || p.age == 1 {
          p.xd = Double(-0.05 + 0.1 * r.nextFloat())
          p.yd = Double(-0.05 + 0.1 * r.nextFloat())
          p.zd = Double(-0.05 + 0.1 * r.nextFloat())
        }
      }
    case .sulfurBubbles:
      base()
      let cell = floor(SIMD3(p.x, p.y, p.z))
      let fluid = space.fluid(Int(cell.x), Int(cell.y), Int(cell.z))
      if !p.removed, !(fluid.kind == 1 && fluid.source) { p.removed = true }
      if !p.removed, p.y >= p.yEnd { p.removed = true }
      if !p.removed, p.y <= p.yPrevious { p.removed = true }
      p.xd += Double(r.nextFloat() * 0.003 * (r.nextBoolean() ? 1 : -1) * 0.5)
      p.zd += Double(r.nextFloat() * 0.003 * (r.nextBoolean() ? 1 : -1) * 0.5)
      move(&p, p.xd, 0, p.zd, space)
      let travel = Float((p.y - p.start.y) / (p.yEnd - p.start.y))
      p.quadSize = p.sizeStart + travel * (0.15 - p.sizeStart)
      p.yPrevious = p.y
    }
  }

  /// The fluid a drip vanishes in when it falls into it.
  static func dripFluid(_ type: ParticleType) -> UInt8? {
    switch type {
    case .drippingWater, .fallingWater, .drippingDripstoneWater, .fallingDripstoneWater: return 1
    case .drippingLava, .fallingLava, .drippingDripstoneLava, .fallingDripstoneLava, .landingLava:
      return 2
    default: return nil
    }
  }

  /// `Particle.move`: the box moved by the speed, stopped by full cubes when the particle has
  /// physics (other collision shapes are not known to the renderer and stop nothing).
  static func move(
    _ p: inout Particle, _ dx: Double, _ dy: Double, _ dz: Double, _ space: some ParticleSpace
  ) {
    guard !p.stoppedByCollision else { return }
    var (mx, my, mz) = (dx, dy, dz)
    if p.hasPhysics, dx != 0 || dy != 0 || dz != 0, dx * dx + dy * dy + dz * dz < 10_000 {
      let half = Double(p.width) / 2
      var low = SIMD3(p.x - half, p.y, p.z - half)
      var high = SIMD3(p.x + half, p.y + Double(p.height), p.z + half)
      my = collide(1, my, low, high, space)
      low.y += my
      high.y += my
      let xFirst = abs(mx) >= abs(mz)
      if xFirst {
        mx = collide(0, mx, low, high, space)
        low.x += mx
        high.x += mx
        mz = collide(2, mz, low, high, space)
      } else {
        mz = collide(2, mz, low, high, space)
        low.z += mz
        high.z += mz
        mx = collide(0, mx, low, high, space)
      }
    }
    p.x += mx
    p.y += my
    p.z += mz
    if abs(dy) >= 1.0e-5, abs(my) < 1.0e-5 { p.stoppedByCollision = true }
    p.onGround = dy != my && dy < 0
    if dx != mx { p.xd = 0 }
    if dz != mz { p.zd = 0 }
  }

  // How far a box from `low` to `high` can move by `delta` along `axis` before a full cube
  // stops it.
  private static func collide(
    _ axis: Int, _ delta: Double, _ low: SIMD3<Double>, _ high: SIMD3<Double>,
    _ space: some ParticleSpace
  ) -> Double {
    guard delta != 0 else { return 0 }
    let epsilon = 1.0e-7
    var result = delta
    var from = low
    var to = high
    if delta < 0 { from[axis] += delta } else { to[axis] += delta }
    let x0 = Int(floor(from.x + epsilon))
    let x1 = Int(floor(to.x - epsilon))
    let y0 = Int(floor(from.y + epsilon))
    let y1 = Int(floor(to.y - epsilon))
    let z0 = Int(floor(from.z + epsilon))
    let z1 = Int(floor(to.z - epsilon))
    guard x1 - x0 < 8, y1 - y0 < 8, z1 - z0 < 8 else { return delta }
    for cx in x0...max(x0, x1) {
      for cy in y0...max(y0, y1) {
        for cz in z0...max(z0, z1) where space.solid(cx, cy, cz) {
          let cell = SIMD3(Double(cx), Double(cy), Double(cz))
          if delta < 0 {
            let face = cell[axis] + 1
            if face <= low[axis] + epsilon { result = max(result, face - low[axis]) }
          } else {
            let face = cell[axis]
            if face >= high[axis] - epsilon { result = min(result, face - high[axis]) }
          }
        }
      }
    }
    return result
  }
}
