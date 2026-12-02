import Foundation
import simd

/// The labels over players and mannequins whose entity record carries a `name`, as the game's
/// name tag: white text on a dark plate, facing the camera, centred over the head and hidden by
/// blocks in front of it. A label is the game's size up close and never smaller than
/// `minimumPixelsPerEm` in the picture, so names stay readable from the distance the named
/// views take.
enum NameLabels {
  /// The plate's lower edge above the top of the entity, and its colour (the game's 25 percent
  /// black).
  static let lift = 0.3
  static let plate = SIMD4<UInt8>(0, 0, 0, 64)
  /// The game's text: 0.025 blocks per font pixel, 9 font pixels a line.
  static let gamePerEm = 0.025 * 9 / (PictureOverlay.plateBelow + PictureOverlay.plateAbove)

  /// Pixels per em a label is drawn at no less than, in a picture `height` pixels high.
  static func minimumPixelsPerEm(height: Int) -> Double { max(14, Double(height) / 48) }

  /// The labels of `record` in a picture from `camera`, `height` pixels high; nil when none has
  /// a name. With `show`, only when it holds `labels`, and only over the entities it shows.
  static func overlay(
    _ record: SnapshotRecord, camera: RenderCamera, height: Int, show: PictureShow? = nil
  ) -> PictureOverlay? {
    if let show, !show.labels { return nil }
    var overlay = PictureOverlay()
    for entity in record.entities ?? []
    where (entity.type == "minecraft:player" || entity.type == "minecraft:mannequin")
      && show?.shows(entityType: entity.type) != false
    {
      guard let name = entity.name?.trimmingCharacters(in: .whitespacesAndNewlines),
        !name.isEmpty
      else { continue }
      let anchor = SIMD3(entity.x, entity.y + Self.height(entity.pose) + lift, entity.z)
      let perBlock = pixelsPerBlock(anchor, camera: camera, height: height)
      let scale = max(gamePerEm, minimumPixelsPerEm(height: height) / perBlock)
      overlay.labels.append(
        PictureOverlay.Label(
          text: String(name.prefix(64)), anchor: anchor, scale: scale, centered: true,
          color: SIMD3(255, 255, 255), plate: plate))
    }
    return overlay.isEmpty ? nil : overlay
  }

  /// The height of a player's bounding box in a pose.
  static func height(_ pose: String) -> Double {
    switch pose {
    case "CROUCHING": return 1.5
    case "SWIMMING", "FALL_FLYING", "SPIN_ATTACK": return 0.6
    case "SLEEPING", "DYING": return 0.2
    default: return 1.8
    }
  }

  static func pixelsPerBlock(_ point: SIMD3<Double>, camera: RenderCamera, height: Int) -> Double {
    switch camera.projection {
    case .perspective(let fieldOfView, _, _):
      let distance = max(0.05, simd_length(point - camera.position))
      return Double(height) / (2 * distance * tan(Double(fieldOfView) * .pi / 360))
    case .orthographic(let scale, _, _):
      return Double(height) / (2 * Double(scale))
    }
  }
}
