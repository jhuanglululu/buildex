import CoreGraphics
import Foundation
import simd

extension RenderCamera {
  /// A camera turned as a SceneKit node with these Euler angles: `pitch` about x, then `yaw`
  /// about y (SceneKit applies roll, yaw, then pitch; no roll here).
  init(position: SIMD3<Double>, pitch: Float, yaw: Float, projection: Projection) {
    self.init(
      position: position,
      orientation: simd_quatf(angle: yaw, axis: [0, 1, 0])
        * simd_quatf(angle: pitch, axis: [1, 0, 0]),
      projection: projection)
  }

  /// A camera at `position` looking at `target`, +Y up, as SceneKit's `look(at:)` turns a node.
  init(position: SIMD3<Double>, lookingAt target: SIMD3<Double>, projection: Projection) {
    let forward = simd_normalize(SIMD3<Float>(target - position))
    let right = simd_normalize(simd_cross(forward, [0, 1, 0]))
    let up = simd_cross(right, forward)
    self.init(
      position: position, orientation: simd_quatf(simd_float3x3(right, up, -forward)),
      projection: projection)
  }

}
