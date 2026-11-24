import Foundation
import simd

/// Where a moving part of a detail mesh is at a moment: the transform of its vertices in the
/// mesh's coordinates and the offset of its UVs, as the old renderer's node actions and
/// billboard constraints placed it. Evaluated per picture for every part of the meshes in view;
/// no vertex is rewritten.
enum PartPoses {
  /// One part's pose as the vertex shader reads it.
  struct State {
    var transform: simd_float4x4
    var uvOffset: SIMD4<Float>
  }

  static let still = State(transform: matrix_identity_float4x4, uvOffset: .zero)
  /// The old renderer's UV scroll ran as an action 100 seconds long, repeated.
  static let scrollPeriod: Double = 100

  /// `part`'s pose `seconds` after the snapshot was first shown, seen from a camera with
  /// `cameraOrientation` (for billboards).
  static func state(_ part: MeshPart, seconds: Double, cameraOrientation: simd_quatf) -> State {
    var state = still
    if let motion = part.motion {
      state.transform = transform(motion, seconds: seconds, cameraOrientation: cameraOrientation)
    }
    if let scroll = part.uvScroll, scroll.x.isFinite, scroll.y.isFinite {
      let time = Float(local(seconds, period: scrollPeriod, repeats: true))
      state.uvOffset = SIMD4(scroll.x * time, scroll.y * time, 0, 0)
    }
    return state
  }

  /// The time within an action of `period` seconds that started at 0: wrapped when it repeats,
  /// held at its end when it does not.
  static func local(_ seconds: Double, period: Double, repeats: Bool) -> Double {
    guard seconds.isFinite, period.isFinite, period > 0 else { return 0 }
    let time = max(0, seconds)
    return repeats ? time.truncatingRemainder(dividingBy: period) : min(time, period)
  }

  static func transform(
    _ motion: ModelMotion, seconds: Double, cameraOrientation: simd_quatf
  ) -> simd_float4x4 {
    let parent = pose(motion, seconds: seconds, cameraOrientation: cameraOrientation)
    guard let hinge = motion.hinge else { return parent }
    let child = pose(
      ModelMotion(
        pivot: hinge.pivot, axis: hinge.axis, amplitude: hinge.amplitude, period: hinge.period,
        phase: hinge.phase), seconds: seconds, cameraOrientation: cameraOrientation)
    return parent * child
  }

  // One node's transform: moved to its position, turned, its pivot taken back to the origin.
  private static func pose(
    _ motion: ModelMotion, seconds: Double, cameraOrientation: simd_quatf
  ) -> simd_float4x4 {
    let values = [
      motion.pivot.x, motion.pivot.y, motion.pivot.z, motion.axis.x, motion.axis.y,
      motion.axis.z, motion.amplitude, motion.period, motion.phase, motion.bob,
    ]
    guard values.allSatisfy(\.isFinite) else { return matrix_identity_float4x4 }
    let period = Double(motion.period)
    let time = Float(local(seconds, period: period, repeats: motion.repeats))
    var orientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var position = motion.pivot
    if period > 0 {
      if let (rotation, translation) = motion.sample(at: time) {
        orientation = rotation
        position = motion.pivot + translation
      } else {
        let start = cos(motion.phase) * motion.amplitude
        let t = time / motion.period * 2 * .pi
        let angle = motion.spin ? t : cos(t + motion.phase) * motion.amplitude - start
        let axis = simd_length(motion.axis) > 0 ? simd_normalize(motion.axis) : SIMD3(0, 1, 0)
        orientation = simd_quatf(angle: angle, axis: axis)
        let bobPeriod =
          motion.bobPeriod.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? motion.period
        let bobTime = time / bobPeriod * 2 * .pi
        position = motion.pivot + SIMD3(0, sin(bobTime + motion.phase) * motion.bob, 0)
      }
    }
    if motion.billboard {
      orientation = billboard(cameraOrientation, axes: motion.billboardAxes)
    }
    guard orientation.vector.x.isFinite, position.x.isFinite, position.y.isFinite,
      position.z.isFinite
    else { return matrix_identity_float4x4 }
    var move = matrix_identity_float4x4
    move.columns.3 = SIMD4(position, 1)
    var back = matrix_identity_float4x4
    back.columns.3 = SIMD4(-motion.pivot, 1)
    return move * simd_float4x4(simd_normalize(orientation)) * back
  }

  // A billboard faces the camera: turned as the camera is, about every axis or only about the
  // vertical ("vertical") or the east-west axis ("horizontal").
  static func billboard(_ camera: simd_quatf, axes: String) -> simd_quatf {
    switch axes {
    case "vertical":
      let back = camera.act(SIMD3<Float>(0, 0, 1))
      return simd_quatf(angle: atan2(back.x, back.z), axis: SIMD3(0, 1, 0))
    case "horizontal":
      let back = camera.act(SIMD3<Float>(0, 0, 1))
      return simd_quatf(angle: atan2(-back.y, back.z), axis: SIMD3(1, 0, 0))
    default:
      return camera
    }
  }
}
