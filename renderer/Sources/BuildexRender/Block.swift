import Foundation

/// A block at a position: its state string, split into the block type and its properties.
struct Block: Hashable {
  var x: Int
  var y: Int
  var z: Int
  var material: String
  var rawState: String? = nil
  var id: String { "\(x),\(y),\(z)" }
  var blockType: String {
    if let rawState { return String(rawState.split(separator: "[").first ?? "") }
    return "minecraft:" + material
  }
  var blockState: [String: String] {
    guard let rawState, let start = rawState.firstIndex(of: "["), rawState.last == "]" else {
      return [:]
    }
    return Dictionary(
      rawState[rawState.index(after: start)..<rawState.index(before: rawState.endIndex)]
        .split(separator: ",").compactMap { field in
          let pair = field.split(separator: "=", maxSplits: 1)
          return pair.count == 2 ? (String(pair[0]), String(pair[1])) : nil
        }, uniquingKeysWith: { _, last in last })
  }
}
