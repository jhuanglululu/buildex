import CoreGraphics
import CoreText
import Foundation
import simd

final class SignTextModel {
  struct Glyph {
    var texture: String
    var uv: [SIMD2<Float>]
    var width: Float
    var height: Float
    var advance: Float
    var top: Float = 0
  }
  struct Layout {
    var quads: [BakedBlockQuad]
    var width: Float
    var height: Float
    var lines: Int
  }
  private struct Letter {
    var glyph: Glyph
    var style: RichTextComponent.Style
    var space: Bool
    var advance: Float { glyph.advance + (style.bold ? 1 : 0) }
  }
  private let assets: VanillaAssets
  private let translations: [String: String]

  /// Cheap to make: the font and the translations are read once per asset folder for the
  /// process, and the glyphs made are kept by `assets`.
  init(assets: VanillaAssets) {
    self.assets = assets
    translations = Self.translations(root: assets.root)
  }

  /// The bitmap font of an asset folder: each cell's metrics and its picture, cut out of its
  /// sheet once.
  private struct Font {
    var glyphs: [Unicode.Scalar: Glyph] = [:]
    var cells: [Unicode.Scalar: CGImage] = [:]
  }
  private static let sharedLock = NSLock()
  nonisolated(unsafe) private static var fonts: [URL: Font] = [:]
  nonisolated(unsafe) private static var translationTables: [URL: [String: String]] = [:]

  private static func translations(root: URL) -> [String: String] {
    sharedLock.withLock {
      if let found = translationTables[root] { return found }
      let url = root.appendingPathComponent("assets/minecraft/lang/en_us.json")
      let table =
        (try? Data(contentsOf: url)).flatMap {
          try? JSONDecoder().decode([String: String].self, from: $0)
        } ?? [:]
      translationTables[root] = table
      return table
    }
  }

  private static func font(root: URL) throws -> Font {
    try sharedLock.withLock {
      if let found = fonts[root] { return found }
      let font = try readFont(VanillaAssets(root: root))
      fonts[root] = font
      return font
    }
  }

  func displayText(_ data: SNBTValue) throws -> [BakedBlockQuad] {
    let width = min(1024, max(1, data["line_width"]?.number ?? 200))
    let opacity =
      data["text_opacity"]?.number.map { Float(Int(min(255, max(-128, $0))) & 255) / 255 } ?? 1
    let layout = try text(
      data["text"] ?? .scalar(""), maxWidth: width, lineHeight: 10,
      alignment: data["alignment"]?.text ?? "center", opacity: opacity,
      shadow: data["shadow"]?.flag == true)
    var result = layout.quads
    let background =
      data["default_background"]?.flag == true
      ? Int64(0x4000_0000)
      : Int64(data["background"]?.text ?? "") ?? 0x4000_0000
    let backgroundAlpha = Float((background >> 24) & 255) / 255
    if backgroundAlpha > 0 {
      var quad = BakedBlockQuad(
        vertices: [
          [-1, -1, -0.01], [-1, layout.height, -0.01],
          [layout.width, layout.height, -0.01], [layout.width, -1, -0.01],
        ], uv: [[0, 0], [0, 1], [1, 1], [1, 0]],
        texture: solidTexture(), cull: nil, shade: 1, tinted: false, translucent: true)
      quad.color = BiomeColors.rgb(Int(background & 0xffffff))
      quad.opacity = backgroundAlpha
      result.insert(quad, at: 0)
    }
    return result.transformed { point in
      [
        (point.x + 1 - layout.width / 2) / 40,
        (layout.height - point.y) / 40, point.z / 40,
      ]
    }
  }

  /// Vanilla font-pixel coordinates: X right, Y down, origin at the first line.
  func text(
    _ value: SNBTValue, maxWidth: Float = 1024, lineHeight: Float = 9,
    maxLines: Int = 4096, alignment: String = "left",
    defaultColor: SIMD3<Float> = SIMD3(repeating: 1),
    opacity: Float = 1, shadow: Bool = false, limit: Int = 4096
  ) throws -> Layout {
    try loadFont()
    try assets.budget?.check(.textQuads)
    var rows: [[Letter]] = [[]]
    var lineWidth: Float = 0
    var finished = false
    var pendingWrap = false
    for run in try RichTextComponent.runs(
      value, translations: translations, limit: limit, budget: assets.budget)
    {
      for scalar in run.text.unicodeScalars {
        if scalar == "\n" {
          if rows.count >= maxLines {
            finished = true
            break
          }
          rows.append([])
          lineWidth = 0
          pendingWrap = false
          continue
        }
        let letter = Letter(glyph: try glyph(scalar), style: run.style, space: scalar == " ")
        if pendingWrap {
          if letter.space { continue }
          if rows.count >= maxLines {
            finished = true
            break
          }
          rows.append([])
          lineWidth = 0
          pendingWrap = false
        }
        if lineWidth + letter.advance > maxWidth, !rows[rows.count - 1].isEmpty {
          // An overflowing space is itself the break, without moving the preceding word.
          if letter.space {
            pendingWrap = true
            continue
          }
          let previous = rows.count - 1
          var tail: [Letter] = []
          if let space = rows[previous].lastIndex(where: \.space) {
            tail = Array(rows[previous].dropFirst(space + 1))
            rows[previous] = Array(rows[previous].prefix(space))
          }
          if rows.count >= maxLines {
            finished = true
            break
          }
          rows.append(tail)
          lineWidth = rows.last!.reduce(0) { $0 + $1.advance }
        }
        rows[rows.count - 1].append(letter)
        lineWidth += letter.advance
      }
      if finished { break }
    }
    let widths = rows.map { $0.reduce(Float(0)) { $0 + $1.advance } }
    let width = widths.max() ?? 0
    var result: [BakedBlockQuad] = []
    for (line, row) in rows.enumerated() {
      var x: Float =
        alignment == "right"
        ? width - widths[line]
        : alignment == "center" ? (width - widths[line]) / 2 : 0
      let y = Float(line) * lineHeight
      for (index, letter) in row.enumerated() {
        let glyph = letter.glyph
        let style = letter.style
        let color = style.color.map(BiomeColors.rgb) ?? defaultColor
        let top = glyph.top
        let bottom = top + glyph.height
        let shearTop: Float = style.italic ? 1 - 0.25 * top : 0
        let shearBottom: Float = style.italic ? 1 - 0.25 * bottom : 0
        let thickness: Float = style.bold ? 0.1 : 0
        var quad = BakedBlockQuad(
          vertices: [
            [x + shearTop - thickness, y + top - thickness, 0],
            [x + shearBottom - thickness, y + bottom + thickness, 0],
            [x + glyph.width + shearBottom + thickness, y + bottom + thickness, 0],
            [x + glyph.width + shearTop + thickness, y + top - thickness, 0],
          ], uv: glyph.uv, texture: glyph.texture, cull: nil, shade: 1,
          tinted: false, translucent: true, color: color)
        quad.opacity = opacity
        var letterQuads = [quad]
        if style.bold { letterQuads += [quad].transformed { $0 + SIMD3(1, 0, 0.001) } }
        for effectY in [style.strikethrough ? Float(3.5) : nil, style.underlined ? 8 : nil]
          .compactMap({ $0 })
        {
          let left = index == 0 ? x - 1 : x
          var effect = BakedBlockQuad(
            vertices: [
              [left, y + effectY, 0.01], [left, y + effectY + 1, 0.01],
              [x + letter.advance, y + effectY + 1, 0.01], [x + letter.advance, y + effectY, 0.01],
            ],
            uv: [[0, 0], [0, 1], [1, 1], [1, 0]], texture: solidTexture(), cull: nil,
            shade: 1, tinted: false, translucent: true, color: color)
          effect.opacity = opacity
          letterQuads.append(effect)
        }
        if shadow {
          result += letterQuads.map { quad in
            var shadow = quad
            shadow.vertices = quad.vertices.map { $0 + SIMD3(1, 1, -0.03) }
            shadow.color = color * 0.25
            return shadow
          }
        }
        result += letterQuads
        x += letter.advance
      }
    }
    try assets.budget?.spend(.textQuads, result.count)
    return Layout(
      quads: result, width: width, height: Float(rows.count) * lineHeight - 1, lines: rows.count)
  }

  private func solidTexture() -> String {
    let name = "buildex:text-solid"
    if (try? assets.texture(name)) == nil {
      let context = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8,
        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      context.setFillColor(CGColor(gray: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
      assets.registerTexture(name, image: context.makeImage()!)
    }
    return name
  }

  private func loadFont() throws {
    _ = try Self.font(root: assets.root)
  }

  private static func readFont(_ assets: VanillaAssets) throws -> Font {
    var font = Font()
    let url = assets.root.appendingPathComponent("assets/minecraft/font/include/default.json")
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    for provider in json?["providers"] as? [[String: Any]] ?? [] {
      guard provider["type"] as? String == "bitmap", let file = provider["file"] as? String,
        let rows = provider["chars"] as? [String], !rows.isEmpty
      else { continue }
      let texture = String(file.dropLast(4))
      let image = try assets.texture(texture).image
      let columns = rows[0].unicodeScalars.count
      let w = image.width / columns
      let h = image.height / rows.count
      var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
      rgba.withUnsafeMutableBytes { bytes in
        let context = CGContext(
          data: bytes.baseAddress, width: image.width, height: image.height,
          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      }
      let height = Float(provider["height"] as? Int ?? 8)
      for (row, text) in rows.enumerated() {
        for (column, scalar) in text.unicodeScalars.enumerated() where scalar.value != 0 {
          var width = 0
          for x in 0..<w {
            if (0..<h).contains(where: { y in
              rgba[((row * h + y) * image.width + column * w + x) * 4 + 3] != 0
            }) {
              width = x + 1
            }
          }
          // Each cell is its own texture, so multisample edge interpolation cannot sample
          // neighbouring letters.
          guard
            let cell = image.cropping(
              to: CGRect(x: column * w, y: row * h, width: w, height: h))
          else { throw ModelError.invalidAsset("bitmap glyph") }
          font.cells[scalar] = cell
          font.glyphs[scalar] = Glyph(
            texture: "buildex:glyph/bitmap/\(scalar.value)",
            uv: [[0, 0], [0, 1], [1, 1], [1, 0]],
            width: Float(w) * height / Float(h), height: height,
            advance: scalar == " " ? 4 : floor(Float(width) * height / Float(h) + 0.5) + 1,
            top: 7 - Float(provider["ascent"] as? Int ?? 7))
        }
      }
    }
    return font
  }

  private func glyph(_ scalar: Unicode.Scalar) throws -> Glyph {
    if let glyph = assets.glyphs[scalar] { return glyph }
    let bitmap = try Self.font(root: assets.root)
    if let glyph = bitmap.glyphs[scalar], let cell = bitmap.cells[scalar] {
      try assets.budget?.make(glyph.texture)
      assets.registerTexture(glyph.texture, image: cell)
      assets.glyphs[scalar] = glyph
      return glyph
    }
    // Use a system fallback only for glyphs absent from vanilla's bundled bitmap font.
    let name = "buildex:glyph/\(scalar.value)"
    try assets.budget?.make(name)
    let size = 32
    let context = CGContext(
      data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let font = Self.fallbackFont
    let text = NSAttributedString(
      string: String(scalar),
      attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
          gray: 1, alpha: 1),
      ])
    context.textPosition = CGPoint(x: 0, y: 5)
    CTLineDraw(CTLineCreateWithAttributedString(text), context)
    guard let image = context.makeImage() else { throw ModelError.invalidAsset("sign glyph") }
    assets.registerTexture(name, image: image)
    let value = Glyph(
      texture: name, uv: [[0, 0], [0, 1], [1, 1], [1, 0]], width: 8, height: 8, advance: 8)
    assets.glyphs[scalar] = value
    return value
  }

  nonisolated(unsafe) private static let fallbackFont = CTFontCreateWithName(
    "Helvetica" as CFString, 28, nil)

  static func plainText(_ value: SNBTValue) -> String {
    RichTextComponent.runs(value).map(\.text).joined()
  }

  func quads(block: Block, snbt: String?) throws -> [BakedBlockQuad] {
    guard let snbt else { return [] }
    let data = try SNBTValue.parse(snbt)
    try loadFont()
    let hanging = block.blockType.contains("hanging_sign")
    let wall = block.blockType.contains("wall_sign") && !hanging
    let scale: Float = hanging ? 0.0140625 : 1.0 / 96
    let lineHeight: Float = hanging ? 9 : 10
    let maxWidth: Float = hanging ? 60 : 90
    let rotation = SpecialBlockModels.yaw(block)
    var result: [BakedBlockQuad] = []
    for (side, key) in ["front_text", "back_text"].enumerated() {
      guard let text = data[key] else { continue }
      let glowing = ["1b", "true", "1"].contains(text["has_glowing_text"]?.text ?? "")
      let color = BiomeColors.rgb(Self.textColors[text["color"]?.text ?? "black"] ?? 0)
      let tint = glowing ? color : color * 0.4
      for (line, value) in (text["messages"]?.items ?? []).prefix(4).enumerated() {
        let layout = try self.text(
          value, maxWidth: maxWidth, maxLines: 1, defaultColor: tint, limit: 384)
        for glyphQuad in layout.quads {
          let local = glyphQuad.vertices.map { p -> SIMD3<Float> in
            var p = p + SIMD3(-layout.width / 2, Float(line) * lineHeight - 2 * lineHeight, 0)
            p *= SIMD3(scale, -scale, scale)
            p += SIMD3(0, hanging ? -0.32 : 1.0 / 3, hanging ? 0.073 : 0.046666667)
            if side == 1 { p *= SIMD3(-1, 1, -1) }
            p += hanging ? SIMD3(0, 0.625, 0) : SIMD3(0, 0.5, 0)
            if wall { p += SIMD3(0, -0.3125, -0.4375) }
            return rotation.act(p) + SIMD3(0.5, 0, 0.5)
          }
          if glowing, glyphQuad.texture != "buildex:text-solid" {
            try assets.budget?.spend(.textQuads, 8)
            let outline = color == .zero ? BiomeColors.rgb(-988212) : color * 0.4
            for dx in -1...1 {
              for dy in -1...1 where dx != 0 || dy != 0 {
                let shift = rotation.act(
                  SIMD3(
                    Float(dx) * scale * (side == 0 ? 1 : -1),
                    Float(dy) * scale, side == 0 ? -0.0001 : 0.0001))
                result.append(
                  BakedBlockQuad(
                    vertices: local.map { $0 + shift }, uv: glyphQuad.uv,
                    texture: glyphQuad.texture, cull: nil, shade: 1, tinted: false,
                    translucent: false,
                    color: outline, emissive: true))
              }
            }
          }
          result.append(
            BakedBlockQuad(
              vertices: local, uv: glyphQuad.uv, texture: glyphQuad.texture,
              cull: nil, shade: 1, tinted: false, translucent: false, color: glyphQuad.color,
              emissive: glowing
            ))
        }
      }
    }
    return result
  }

  private static let textColors: [String: Int] = [
    "white": 0xFFFFFF, "orange": 0xFF681F, "magenta": 0xFF00FF, "light_blue": 0x9AC0CD,
    "yellow": 0xFFFF00, "lime": 0xBFFF00, "pink": 0xFF69B4, "gray": 0x808080,
    "light_gray": 0xD3D3D3, "cyan": 0x00FFFF, "purple": 0xA020F0, "blue": 0x0000FF,
    "brown": 0x8B4513, "green": 0x00FF00, "red": 0xFF0000, "black": 0x000000,
  ]
}
