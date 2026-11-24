import Foundation

indirect enum SNBTValue {
  case scalar(String)
  case compound([String: SNBTValue])
  case list([SNBTValue])
  var text: String? {
    if case .scalar(let value) = self { return value }
    return nil
  }
  var items: [SNBTValue]? {
    if case .list(let value) = self { return value }
    return nil
  }
  subscript(_ key: String) -> SNBTValue? {
    if case .compound(let value) = self { return value[key] }
    return nil
  }
  static func parse(_ text: String) throws -> SNBTValue {
    guard text.utf8.count <= 262_144 else { throw ModelError.invalidAsset("banner data") }
    var reader = SNBTReader(characters: Array(text))
    let value = try reader.value(depth: 0)
    reader.space()
    guard reader.index == reader.characters.count else {
      throw ModelError.invalidAsset("banner data")
    }
    return value
  }
}

private struct SNBTReader {
  var characters: [Character]
  var index = 0
  var nodes = 0
  var current: Character? { index < characters.count ? characters[index] : nil }
  mutating func space() { while current?.isWhitespace == true { index += 1 } }
  mutating func take(_ character: Character) -> Bool {
    space()
    if current == character {
      index += 1
      return true
    }
    return false
  }
  mutating func token(key: Bool = false) throws -> String {
    space()
    if let quote = current, quote == "\"" || quote == "'" {
      index += 1
      var result = ""
      while let c = current {
        index += 1
        if c == quote { return result }
        if c == "\\" {
          guard let escaped = current else { break }
          index += 1
          switch escaped {
          case "n": result.append("\n")
          case "r": result.append("\r")
          case "t": result.append("\t")
          default: result.append(escaped)
          }
        } else {
          result.append(c)
        }
      }
      throw ModelError.invalidAsset("unterminated banner string")
    }
    let start = index
    while let c = current, !c.isWhitespace, !",]}".contains(c), !(key && c == ":") { index += 1 }
    guard index > start else { throw ModelError.invalidAsset("banner data") }
    return String(characters[start..<index])
  }
  mutating func value(depth: Int) throws -> SNBTValue {
    nodes += 1
    guard depth < 64, nodes <= 32_768 else { throw ModelError.invalidAsset("nested banner data") }
    if take("{") {
      var values: [String: SNBTValue] = [:]
      if take("}") { return .compound(values) }
      repeat {
        let key = try token(key: true)
        guard take(":") else { throw ModelError.invalidAsset("banner data") }
        values[key] = try value(depth: depth + 1)
        if take("}") { return .compound(values) }
      } while take(",")
      throw ModelError.invalidAsset("banner compound")
    }
    if take("[") {
      space()
      if index + 1 < characters.count, "BIL".contains(characters[index]),
        characters[index + 1] == ";"
      {
        index += 2
      }
      var values: [SNBTValue] = []
      if take("]") { return .list(values) }
      repeat {
        values.append(try value(depth: depth + 1))
        if take("]") { return .list(values) }
      } while take(",")
      throw ModelError.invalidAsset("banner list")
    }
    return .scalar(try token())
  }
}
