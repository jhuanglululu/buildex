import Foundation
import simd

enum ConduitMotion {
  static func height(at seconds: Float) -> Float {
    let wave = sin(seconds * 2) / 2 + 0.5
    return 0.3 + (wave * wave + wave) * 0.2
  }

  static func cage(center: SIMD3<Float>) -> ModelMotion {
    // Rotation (-0.0375 rad/tick) and bob (sin(ticks * 0.1)) meet after 8π seconds.
    let period: Float = 8 * .pi
    let axis = simd_normalize(SIMD3<Float>(0.5, 1, 0.5))
    let frames = (0...512).map { index -> ModelMotion.Keyframe in
      let time = Float(index) * period / 512
      return .init(
        time: time, rotation: simd_quatf(angle: -0.75 * time, axis: axis).vector,
        translation: [0, height(at: time) - 0.5, 0])
    }
    return ModelMotion(pivot: center, axis: axis, amplitude: 0, period: period, keyframes: frames)
  }

  static func eye(center: SIMD3<Float>) -> ModelMotion {
    let frames = (0...64).map { index -> ModelMotion.Keyframe in
      let time = Float(index) * .pi / 64
      return .init(
        time: time, rotation: [0, 0, 0, 1], translation: [0, height(at: time) - 0.5, 0])
    }
    return ModelMotion(
      pivot: center, axis: [0, 1, 0], amplitude: 0, period: .pi,
      billboard: true, keyframes: frames)
  }

  static func wind(center: SIMD3<Float>) -> ModelMotion {
    let rotations = [
      simd_quatf(angle: 0, axis: [0, 1, 0]),
      simd_quatf(angle: .pi / 2, axis: [1, 0, 0]),
      simd_quatf(angle: .pi / 2, axis: [0, 0, 1]),
    ]
    var frames: [ModelMotion.Keyframe] = []
    for phase in 0..<3 {
      frames.append(.init(time: Float(phase) * 3.3, rotation: rotations[phase].vector))
      frames.append(
        .init(time: Float(phase + 1) * 3.3 - 0.00001, rotation: rotations[phase].vector))
    }
    frames.append(.init(time: 9.9, rotation: rotations[0].vector))
    return ModelMotion(
      pivot: center, axis: [0, 1, 0], amplitude: 0, period: 9.9, keyframes: frames)
  }

  static func windTexture(assets: VanillaAssets) throws -> String {
    let name = "buildex:conduit/wind"
    if (try? assets.texture(name)) != nil { return name }
    let horizontal = try assets.texture("minecraft:entity/conduit/wind")
    let vertical = try assets.texture("minecraft:entity/conduit/wind_vertical")
    let a = horizontal.animation?.frames ?? [horizontal.image]
    let b = vertical.animation?.frames ?? [vertical.image]
    func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
    let period = 198 / gcd(198, a.count) * a.count
    let ticks = period / gcd(period, b.count) * b.count
    guard ticks <= 24000 else { throw ModelError.invalidAsset("conduit animation") }
    let frames = (0..<ticks).map { tick in
      tick / 66 % 3 == 1 ? b[tick % b.count] : a[tick % a.count]
    }
    assets.registerTexture(name, image: frames[0], animation: TextureAnimation(frames: frames))
    return name
  }
}
