import Foundation
import Synchronization

/// How much work the renderer has done; what a test reads to see whether a time change, an
/// animation tick or a small edit did work proportional to what changed. Counted from any
/// thread; a counted place counts itself with one call.
///
/// - Section mesh jobs: 16³ sections whose geometry was built. A mesh build over a whole capture
///   counts every section that holds a block it meshed.
/// - Mesh buffers allocated: vertex buffers made for geometry, including a buffer made again
///   with new colours.
/// - Vertices written: vertex records filled or rewritten on the CPU.
/// - Picture buffers: GPU buffers an offscreen picture had to make for its per-picture data
///   (animation states, part poses, translucent orders) because none it kept was large enough.
/// - Quads sorted: translucent terrain quads put in back-to-front order again, because a
///   section was drawn for the first time or the camera crossed a re-sort threshold.
/// - Sections sorted: sections whose translucent order was made again.
/// - Translucent indices written: indices rewritten in sections' translucent index ranges (six
///   per quad sorted); a sort never writes a vertex.
enum RendererCounters {
  enum Name: Int, CaseIterable {
    case sectionMeshJobs, meshBuffersAllocated, verticesWritten
    case pictureBuffers, quadsSorted, sectionsSorted, translucentIndicesWritten
  }

  private static let counts = Mutex([Int](repeating: 0, count: Name.allCases.count))

  static func counted(_ name: Name, _ times: Int = 1) {
    guard times != 0 else { return }
    counts.withLock { $0[name.rawValue] += times }
  }

  /// Every count now, to compare with `since`.
  static func snapshot() -> [Int] { counts.withLock { $0 } }

  /// The work done since `snapshot`, by name; names with none are left out.
  static func since(_ before: [Int]) -> [Name: Int] {
    let now = snapshot()
    var result: [Name: Int] = [:]
    for name in Name.allCases where now[name.rawValue] != before[name.rawValue] {
      result[name] = now[name.rawValue] - before[name.rawValue]
    }
    return result
  }
}
