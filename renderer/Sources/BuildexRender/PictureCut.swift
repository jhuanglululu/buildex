import Foundation

/// What a picture leaves out of a capture, as `--cut` takes it: a comma-separated list of
/// `SIDE=N`, each leaving out every block past the coordinate `N` toward that side.
///
/// ```text
/// up=68               nothing above y 68: the rooms of a floor from above
/// north=-120          nothing north of z -120: a section seen from the north
/// up=68,west=10       both
/// ```
public struct PictureCut: Equatable, Sendable {
  public static let sides = ["north", "south", "east", "west", "up", "down"]

  /// The last coordinate drawn toward each side that is cut.
  public let limits: [String: Int]

  public static let none = PictureCut(limits: [:])

  init(limits: [String: Int]) { self.limits = limits }

  /// Why a `--cut` list could not be read.
  public struct Problem: Error, Equatable, CustomStringConvertible {
    public var description: String
  }

  /// The cut `text` names.
  public init(_ text: String) throws {
    var limits: [String: Int] = [:]
    for entry in text.split(separator: ",", omittingEmptySubsequences: false) {
      let parts = entry.split(separator: "=", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
      guard parts.count == 2, Self.sides.contains(parts[0]), let limit = Int(parts[1]),
        abs(limit) <= 30_000_000
      else {
        throw Problem(
          description:
            "--cut takes SIDE=N with a whole number, separated by commas; \"\(entry)\" is not one. Sides: \(Self.sides.joined(separator: " "))."
        )
      }
      guard limits.updateValue(limit, forKey: parts[0]) == nil else {
        throw Problem(description: "--cut names \(parts[0]) twice.")
      }
    }
    self.limits = limits
  }

  /// What a picture's file name ends with, so that it does not replace the uncut one: `-up68`.
  public var suffix: String {
    Self.sides.compactMap { side in limits[side].map { "-\(side)\($0)" } }.joined()
  }

  /// `box` without what is cut off, or nil when nothing is left.
  func applied(to box: SnapshotBounds) -> SnapshotBounds? {
    let cut = SnapshotBounds(
      minX: max(box.minX, limits["west"] ?? box.minX),
      minY: max(box.minY, limits["down"] ?? box.minY),
      minZ: max(box.minZ, limits["north"] ?? box.minZ),
      maxX: min(box.maxX, limits["east"] ?? box.maxX),
      maxY: min(box.maxY, limits["up"] ?? box.maxY),
      maxZ: min(box.maxZ, limits["south"] ?? box.maxZ))
    return cut.minX <= cut.maxX && cut.minY <= cut.maxY && cut.minZ <= cut.maxZ ? cut : nil
  }
}
