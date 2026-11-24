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
  /// How much room the box's bounding sphere is given round it.
  static let margin = 1.1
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

  /// Where the camera stands for `box`: the box's bounding sphere (centred on the middle of its
  /// blocks, radius half its diagonal) fits the vertical field of view with a 10 percent margin,
  /// so the camera stands `1.1 r / sin(fov / 2)` from the centre, looking at it along the view's
  /// direction.
  func pose(box: SnapshotBounds, fov: Double = PictureView.fieldOfView) -> CameraPose {
    let center = SIMD3(
      Double(box.minX + box.maxX + 1) / 2, Double(box.minY + box.maxY + 1) / 2,
      Double(box.minZ + box.maxZ + 1) / 2)
    let size = SIMD3(Double(box.width), Double(box.height), Double(box.depth))
    let radius = 0.5 * simd_length(size)
    let distance = Self.margin * radius / sin(fov / 2 * .pi / 180)
    let (yaw, pitch) = angles
    let look = CameraPose.direction(yaw: yaw, pitch: pitch)
    return CameraPose(position: center - distance * look, yaw: yaw, pitch: pitch)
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
