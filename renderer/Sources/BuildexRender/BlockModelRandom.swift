import Foundation

// Java's 48-bit generator and Minecraft's block-position seed keep choices stable across captures.
struct BlockModelRandom {
  private var state: UInt64
  init(seed: Int64) { state = (UInt64(bitPattern: seed) ^ 0x5_DEEC_E66D) & ((1 << 48) - 1) }
  init(x: Int, y: Int, z: Int) {
    var seed =
      Int64(Int32(truncatingIfNeeded: x) &* 3_129_871) ^ (Int64(z) &* 116_129_781) ^ Int64(y)
    seed = seed &* seed &* 42_317_861 &+ seed &* 11
    self.init(seed: seed >> 16)
  }
  private mutating func next(_ bits: Int) -> Int {
    state = (state &* 0x5_DEEC_E66D &+ 11) & ((1 << 48) - 1)
    return Int(state >> (48 - bits))
  }
  mutating func nextInt(_ bound: Int) -> Int {
    if bound & (bound - 1) == 0 { return (bound * next(31)) >> 31 }
    while true {
      let bits = next(31)
      let value = bits % bound
      if bits - value + bound - 1 <= Int32.max { return value }
    }
  }
}
