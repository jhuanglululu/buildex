import Foundation

// The value types a capture is read into: its box, its block entities and the render
// properties of its block states.

struct SnapshotBounds: Codable, Equatable {
  var minX: Int, minY: Int, minZ: Int, maxX: Int, maxY: Int, maxZ: Int
  var width: Int { maxX - minX + 1 }
  var height: Int { maxY - minY + 1 }
  var depth: Int { maxZ - minZ + 1 }
  // For boxes already checked against a size limit; a box from a region, a tool or the wire
  // uses `checkedVolume`.
  var volume: Int { width * height * depth }
  /// The number of positions, or nil when it does not fit an `Int`.
  var checkedVolume: Int? {
    var result = 1
    for (low, high) in [(minX, maxX), (minY, maxY), (minZ, maxZ)] {
      let span = high.subtractingReportingOverflow(low)
      guard !span.overflow, span.partialValue >= 0 else { return span.overflow ? nil : 0 }
      let extent = span.partialValue.addingReportingOverflow(1)
      let product = result.multipliedReportingOverflow(by: extent.partialValue)
      guard !extent.overflow, !product.overflow else { return nil }
      result = product.partialValue
    }
    return result
  }
  func valid(maxWidth: Int = 52, maxHeight: Int = 68, maxDepth: Int = 52) -> Bool {
    let coordinates = [minX, minY, minZ, maxX, maxY, maxZ]
    guard coordinates.allSatisfy({ (-30_000_000...30_000_000).contains($0) }) else { return false }
    return (1...maxWidth).contains(width) && (1...maxHeight).contains(height)
      && (1...maxDepth).contains(depth)
  }

  func contains(x: Int, y: Int, z: Int) -> Bool {
    x >= minX && x <= maxX && y >= minY && y <= maxY && z >= minZ && z <= maxZ
  }
  // True when every block of `other` is inside.
  func contains(_ other: SnapshotBounds) -> Bool {
    contains(x: other.minX, y: other.minY, z: other.minZ)
      && contains(x: other.maxX, y: other.maxY, z: other.maxZ)
  }

  func index(x: Int, y: Int, z: Int) -> Int {
    ((y - minY) * depth + z - minZ) * width + x - minX
  }
}

struct SnapshotTile: Codable {
  var x: Int, y: Int, z: Int
  var state: String, clientSnbt: String
  var powered: Bool? = nil
  var animation: Animation? = nil
  var shelfItems: [String: RenderEntity.ItemAppearance]? = nil

  struct Animation: Codable {
    var kind: String
    var openProgress: Float? = nil
    var openTarget: Bool? = nil
    var openingState: String? = nil
    var shaking: Bool? = nil
    var ticks: Int? = nil
    var direction: String? = nil
  }
}

struct SnapshotLightProperties: Codable, Equatable, Sendable {
  var shadeBrightness: Float? = nil
  var collisionFull: Bool? = nil
  var solidRender: Bool
  var lightDampening: Int
  var dynamicShape: Bool
  var lightEmission: Int
  var emissiveRendering: Bool
}

/// Why a capture could not be read.
enum SnapshotFailure: LocalizedError {
  case invalidData, tooLarge
  var errorDescription: String? {
    switch self {
    case .invalidData: return "The capture is invalid or incomplete."
    case .tooLarge: return "The capture is too large to render."
    }
  }
}
