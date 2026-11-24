import Foundation

enum RichTextComponent {
  struct Style: Equatable {
    var color: Int?
    var bold = false
    var italic = false
    var underlined = false
    var strikethrough = false
  }

  struct Run: Equatable {
    var text: String
    var style: Style
  }

  /// The runs of a text component, at most `limit` characters. Lenient: what cannot be read is
  /// left out.
  static func runs(
    _ value: SNBTValue, translations: [String: String] = [:], limit: Int = 4096
  ) -> [Run] {
    (try? runs(value, translations: translations, limit: limit, budget: nil)) ?? []
  }

  /// Most characters of text one component may scan, codes included.
  static let scanLimit = 1_048_576
  /// Most components one component may expand into.
  static let componentLimit = 8192

  /// The runs of a text component, at most `limit` characters, its work charged to `budget`:
  /// the bytes of each string parsed as a component (once per string, however often a
  /// translation repeats it) and of the text scanned, and the components expanded. Throws
  /// `ModelError.overBudget` when the snapshot's budget is spent or the component scans more
  /// than `scanLimit` characters.
  static func runs(
    _ value: SNBTValue, translations: [String: String] = [:], limit: Int = 4096,
    budget: DetailAccount?
  ) throws -> [Run] {
    try budget?.check(.textBytes)
    try budget?.check(.textComponents)
    var output: [Run] = []
    var remaining = max(0, min(4096, limit))
    var nodes = 0
    var scanned = 0
    var failure: Error?
    func append(_ text: String, _ style: Style) {
      guard remaining > 0 else { return }
      let text = String(String.UnicodeScalarView(text.unicodeScalars.prefix(remaining)))
      remaining -= text.unicodeScalars.count
      if output.last?.style == style {
        output[output.count - 1].text += text
      } else if !text.isEmpty {
        output.append(Run(text: text, style: style))
      }
    }
    func literal(_ text: String, _ inherited: Style) {
      var style = inherited
      var buffer = ""
      var buffered = 0
      var iterator = text.unicodeScalars.makeIterator()
      // Characters past the limit are not read: they cannot show.
      while remaining > buffered, failure == nil, let scalar = iterator.next() {
        scanned += 1
        if scanned > scanLimit {
          failure = ModelError.overBudget(DetailBudget.Kind.textBytes.reason)
          return
        }
        if scalar == "§", let code = iterator.next() {
          scanned += 1
          append(buffer, style)
          buffer = ""
          buffered = 0
          let key = String(code).lowercased()
          if let index = "0123456789abcdef".firstIndex(of: Character(key)) {
            let offset = "0123456789abcdef".distance(from: "0123456789abcdef".startIndex, to: index)
            style = Style(color: legacyColors[offset])
          } else {
            switch key {
            case "l": style.bold = true
            case "o": style.italic = true
            case "n": style.underlined = true
            case "m": style.strikethrough = true
            case "r": style = inherited
            default: break
            }
          }
        } else {
          buffer.unicodeScalars.append(scalar)
          buffered += 1
        }
      }
      append(buffer, style)
    }
    // A string in a component's place, read as a component when it is one; each is parsed
    // once, its bytes charged first.
    func component(_ value: SNBTValue) -> SNBTValue? {
      guard let text = value.text else { return value }
      guard let first = text.unicodeScalars.first, first == "{" || first == "[" || first == "\""
      else { return nil }
      do {
        try budget?.spend(.textBytes, text.utf8.count)
      } catch {
        failure = error
        return nil
      }
      return embedded(text)
    }
    func visit(_ value: SNBTValue, _ inherited: Style, _ depth: Int) {
      nodes += 1
      guard failure == nil, remaining > 0, nodes <= componentLimit, depth < 64 else { return }
      if let text = value.text {
        if let parsed = component(value) {
          visit(parsed, inherited, depth + 1)
        } else if failure == nil {
          literal(text, inherited)
        }
        return
      }
      if let list = value.items {
        // A component array appends siblings to its first component; its style is inherited.
        let parent = list.first.map { applying($0, to: inherited) } ?? inherited
        for child in list { visit(child, parent, depth + 1) }
        return
      }
      let style = applying(value, to: inherited)
      if let text = value["text"]?.text {
        literal(text, style)
      } else if let key = value["translate"]?.text {
        let template = translations[key] ?? value["fallback"]?.text ?? key
        let arguments = value["with"]?.items ?? []
        if let parts = translationParts(template, arguments: arguments.count) {
          // Each argument read once, however often the template names it.
          var read = [SNBTValue??](repeating: nil, count: arguments.count)
          for part in parts {
            guard failure == nil, remaining > 0 else { break }
            switch part {
            case .text(let text): literal(text, style)
            case .argument(let index):
              let argument = arguments[index]
              guard let text = argument.text else {
                visit(argument, style, depth + 1)
                continue
              }
              // As visiting the string would, without parsing it again.
              nodes += 1
              guard nodes <= componentLimit, depth + 1 < 64 else { continue }
              if read[index] == nil { read[index] = .some(component(argument)) }
              if let parsed = read[index]! {
                visit(parsed, style, depth + 2)
              } else if failure == nil {
                literal(text, style)
              }
            }
          }
        } else {
          literal(template, style)
        }
      } else if let key = value["keybind"]?.text {
        literal(translations[key] ?? key, style)
      } else if let text = value["score"]?["value"]?.text {
        literal(text, style)
      }
      for child in value["extra"]?.items ?? [] { visit(child, style, depth + 1) }
    }
    visit(value, Style(), 0)
    // The work done, charged whether or not the component was finished.
    do {
      try budget?.spend(.textBytes, scanned)
      try budget?.spend(.textComponents, nodes)
    } catch {
      if failure == nil { failure = error }
    }
    if let failure { throw failure }
    return output
  }

  private static func applying(_ value: SNBTValue, to inherited: Style) -> Style {
    var style = inherited
    if let color = value["color"]?.text {
      if color == "reset" {
        style.color = nil
      } else if let named = colors[color] {
        style.color = named
      } else if color.hasPrefix("#"), color.count == 7, let rgb = Int(color.dropFirst(), radix: 16)
      {
        style.color = rgb
      }
    }
    if let value = value["bold"]?.flag { style.bold = value }
    if let value = value["italic"]?.flag { style.italic = value }
    if let value = value["underlined"]?.flag { style.underlined = value }
    if let value = value["strikethrough"]?.flag { style.strikethrough = value }
    return style
  }

  private enum TranslationPart {
    case text(String)
    case argument(Int)
  }

  private static func translationParts(_ template: String, arguments: Int) -> [TranslationPart]? {
    let characters = Array(template.prefix(16384))
    var index = 0
    var nextArgument = 0
    var text = ""
    var result: [TranslationPart] = []
    while index < characters.count {
      guard characters[index] == "%" else {
        text.append(characters[index])
        index += 1
        continue
      }
      index += 1
      guard index < characters.count else { return nil }
      if characters[index] == "%" {
        text.append("%")
        index += 1
        continue
      }
      var digits = ""
      while index < characters.count, characters[index].isASCII, characters[index].isNumber {
        digits.append(characters[index])
        index += 1
      }
      var argument = nextArgument
      if !digits.isEmpty {
        guard index < characters.count, characters[index] == "$", let position = Int(digits)
        else { return nil }
        argument = position - 1
        index += 1
      } else {
        nextArgument += 1
      }
      guard index < characters.count, characters[index] == "s", argument >= 0, argument < arguments
      else { return nil }
      if !text.isEmpty {
        result.append(.text(text))
        text = ""
      }
      result.append(.argument(argument))
      index += 1
    }
    if !text.isEmpty { result.append(.text(text)) }
    return result
  }

  private static func embedded(_ text: String) -> SNBTValue? {
    if let data = text.data(using: .utf8),
      let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    {
      func convert(_ value: Any) -> SNBTValue {
        if let dictionary = value as? [String: Any] {
          return .compound(dictionary.mapValues(convert))
        }
        if let list = value as? [Any] { return .list(list.map(convert)) }
        if let string = value as? String { return .scalar(string) }
        return .scalar(String(describing: value))
      }
      return convert(json)
    }
    return try? SNBTValue.parse(text)
  }

  private static let legacyColors = [
    0x000000, 0x0000AA, 0x00AA00, 0x00AAAA, 0xAA0000, 0xAA00AA, 0xFFAA00, 0xAAAAAA,
    0x555555, 0x5555FF, 0x55FF55, 0x55FFFF, 0xFF5555, 0xFF55FF, 0xFFFF55, 0xFFFFFF,
  ]
  private static let colors = Dictionary(
    uniqueKeysWithValues: zip(
      [
        "black", "dark_blue", "dark_green", "dark_aqua", "dark_red", "dark_purple", "gold", "gray",
        "dark_gray", "blue", "green", "aqua", "red", "light_purple", "yellow", "white",
      ], legacyColors))
}
