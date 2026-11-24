import Foundation
import simd

/// The named views of a capture, fitted to its box.
public enum PictureView: String, CaseIterable, Sendable {
  case top, north, south, east, west
  case isoNE = "iso-ne"
  case isoNW = "iso-nw"
  case isoSE = "iso-se"
  case isoSW = "iso-sw"

  /// The field of view of the named views, in degrees across the height.
  public static let fieldOfView = 70.0
  /// The share of the picture's half-width and half-height the box may fill.
  static let fill = 0.92
  /// How far the iso views look down, in degrees.
  static let isoPitch = 35.0

  /// The camera's turn in Minecraft angles: yaw 0 faces south (+z), 90 west; pitch positive
  /// looks down. A side view is named for the side the camera stands on.
  var angles: (yaw: Double, pitch: Double) {
    switch self {
    case .top: return (180, 90)
    case .north: return (0, 0)
    case .south: return (180, 0)
    case .east: return (90, 0)
    case .west: return (-90, 0)
    case .isoNE: return (45, Self.isoPitch)
    case .isoNW: return (-45, Self.isoPitch)
    case .isoSE: return (135, Self.isoPitch)
    case .isoSW: return (-135, Self.isoPitch)
    }
  }

  /// Where the camera stands for `box` in a picture of `aspect` (width ÷ height): turned to the
  /// view's angles, as near as it can be with the eight corners of the box inside the picture
  /// with a small margin, and moved sideways so their extremes sit at equal margins.
  func pose(box: SnapshotBounds, aspect: Double, fov: Double = PictureView.fieldOfView)
    -> CameraPose
  {
    let (yaw, pitch) = angles
    let turn = CameraPose(position: .zero, yaw: yaw, pitch: pitch).camera(fov: fov).orientation
    let right = SIMD3<Double>(turn.act([1, 0, 0]))
    let up = SIMD3<Double>(turn.act([0, 1, 0]))
    let forward = SIMD3<Double>(turn.act([0, 0, -1]))
    let center = SIMD3(
      Double(box.minX + box.maxX + 1) / 2, Double(box.minY + box.maxY + 1) / 2,
      Double(box.minZ + box.maxZ + 1) / 2)
    let low = SIMD3(Double(box.minX), Double(box.minY), Double(box.minZ))
    let high = SIMD3(Double(box.maxX + 1), Double(box.maxY + 1), Double(box.maxZ + 1))
    let corners = (0..<8).map { i in
      SIMD3(i & 1 == 0 ? low.x : high.x, i & 2 == 0 ? low.y : high.y, i & 4 == 0 ? low.z : high.z)
        - center
    }
    // A corner at (r, u) across and f along the view, seen from `distance` behind the centre,
    // is in the picture when |r − shift| ≤ k (distance + f) for the half-width's k, and the same
    // up the picture. Two corners fit together when the distance covers half their spread.
    let vertical = tan(fov / 2 * .pi / 180) * Self.fill
    let horizontal = vertical * aspect
    let r = corners.map { simd_dot($0, right) }
    let u = corners.map { simd_dot($0, up) }
    let f = corners.map { simd_dot($0, forward) }
    var distance = f.map { 1 - $0 }.max()!
    for i in 0..<8 {
      for j in 0..<8 {
        distance = max(distance, ((r[i] - r[j]) / horizontal - f[i] - f[j]) / 2)
        distance = max(distance, ((u[i] - u[j]) / vertical - f[i] - f[j]) / 2)
      }
    }
    func shift(_ across: [Double], _ k: Double) -> Double {
      let lowest = (0..<8).map { across[$0] - k * (distance + f[$0]) }.max()!
      let highest = (0..<8).map { across[$0] + k * (distance + f[$0]) }.min()!
      return (lowest + highest) / 2
    }
    let position =
      center - distance * forward + shift(r, horizontal) * right + shift(u, vertical) * up
    return CameraPose(position: position, yaw: yaw, pitch: pitch)
  }
}

/// A camera position (the eye) and its turn in Minecraft angles.
struct CameraPose {
  var position: SIMD3<Double>
  var yaw: Double
  var pitch: Double

  /// The direction a camera with these angles looks.
  static func direction(yaw: Double, pitch: Double) -> SIMD3<Double> {
    let a = yaw * .pi / 180
    let b = pitch * .pi / 180
    return SIMD3(-sin(a) * cos(b), -sin(b), cos(a) * cos(b))
  }

  /// The pose at `eye` looking at `target`.
  init(eye: SIMD3<Double>, lookingAt target: SIMD3<Double>) {
    let look = simd_normalize(target - eye)
    position = eye
    pitch = asin(max(-1, min(1, -look.y))) * 180 / .pi
    // Straight up or down the yaw is free: the picture's top is then north, as the top view's.
    yaw = abs(look.y) > 0.999_999 ? 180 : atan2(-look.x, look.z) * 180 / .pi
  }

  init(position: SIMD3<Double>, yaw: Double, pitch: Double) {
    self.position = position
    self.yaw = yaw
    self.pitch = pitch
  }

  /// The renderer's camera for the pose: perspective, `fov` degrees across the height, near
  /// 0.05 and far 4096 blocks.
  func camera(fov: Double) -> RenderCamera {
    RenderCamera(
      position: position, pitch: Float(-pitch * .pi / 180), yaw: Float(.pi - yaw * .pi / 180),
      projection: .perspective(fieldOfView: Float(fov), near: 0.05, far: 4096))
  }
}
