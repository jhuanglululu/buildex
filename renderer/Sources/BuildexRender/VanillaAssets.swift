import Foundation
import ImageIO

enum ModelError: LocalizedError {
  case missingAssets
  case invalidAsset(String)
  case tooComplex
  /// Past a limit of the snapshot's `DetailBudget`, with the reason an agent reads.
  case overBudget(String)
  var errorDescription: String? {
    switch self {
    case .missingAssets: return "Minecraft 26.4.1 assets are unavailable"
    case .invalidAsset(let name): return "Unsupported Minecraft asset: \(name)"
    case .tooComplex: return "Capture a smaller area for this renderer"
    case .overBudget(let reason): return reason
    }
  }
}

struct BlockResource: Hashable {
  let namespace: String
  let path: String
  init(_ name: String) throws {
    let parts = name.split(separator: ":", maxSplits: 1).map(String.init)
    namespace = parts.count == 2 ? parts[0] : "minecraft"
    path = parts.last ?? ""
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_-/.")
    guard !path.isEmpty, !namespace.isEmpty, !path.hasPrefix("/"),
      !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
        $0 == ".." || $0.isEmpty
      }),
      !namespace.contains("/"), namespace != "..",
      (namespace + path).unicodeScalars.allSatisfy({ allowed.contains($0) })
    else { throw ModelError.invalidAsset(name) }
  }
  var name: String { namespace + ":" + path }
}

struct BlockVariant: Decodable, Hashable {
  var model: String
  var x: Int?, y: Int?, z: Int?, uvlock: Bool?, weight: Int?
}

struct VariantOptions: Decodable {
  var values: [BlockVariant]
  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if let list = try? value.decode([BlockVariant].self) {
      values = list
    } else {
      values = [try value.decode(BlockVariant.self)]
    }
  }
}

indirect enum StateCondition: Decodable {
  case all([StateCondition])
  case any([StateCondition])
  case property(String, String)
  private struct Key: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
  }
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: Key.self)
    self = .all(
      try container.allKeys.map { key in
        switch key.stringValue {
        case "OR": return .any(try container.decode([StateCondition].self, forKey: key))
        case "AND": return .all(try container.decode([StateCondition].self, forKey: key))
        default: return .property(key.stringValue, try container.decode(String.self, forKey: key))
        }
      })
  }
  func matches(_ properties: [String: String]) -> Bool {
    switch self {
    case .all(let values): return values.allSatisfy { $0.matches(properties) }
    case .any(let values): return values.contains { $0.matches(properties) }
    case .property(let key, let value):
      guard let actual = properties[key] else { return false }
      let negated = value.hasPrefix("!")
      let values = (negated ? String(value.dropFirst()) : value).split(separator: "|")
      return values.contains(Substring(actual)) != negated
    }
  }
}

struct BlockStateDefinition: Decodable {
  struct Part: Decodable {
    var when: StateCondition?
    var apply: VariantOptions
  }
  var variants: [String: VariantOptions]?
  var multipart: [Part]?
  func matching(_ properties: [String: String]) -> [VariantOptions] {
    if let multipart {
      return multipart.filter { $0.when?.matches(properties) ?? true }.map(\.apply)
    }
    return (variants ?? [:]).sorted { $0.key < $1.key }.compactMap { key, value in
      let matches = key.split(separator: ",").allSatisfy { clause in
        let pair = clause.split(separator: "=", maxSplits: 1).map(String.init)
        return pair.count == 2 && StateCondition.property(pair[0], pair[1]).matches(properties)
      }
      return matches ? value : nil
    }
  }
}

struct ModelFace: Decodable {
  var texture: String
  var uv: [Float]?
  var rotation: Int?
  var cullface: String?
  var tintindex: Int?
}

struct ModelElement: Decodable {
  struct Rotation: Decodable {
    var origin: [Float], axis: String, angle: Float
    var rescale: Bool?
  }
  var from: [Float], to: [Float], faces: [String: ModelFace]
  var rotation: Rotation?
  /// The face whose directional shade every face of this element takes, unrotated by the
  /// variant (26.3 CuboidModelElement; 26.2's `shade: false` became `"up"`).
  var shadeDirectionOverride: String?
  private enum CodingKeys: String, CodingKey {
    case from, to, faces, rotation
    case shadeDirectionOverride = "shade_direction_override"
  }
}

struct ModelDefinition: Decodable {
  struct DisplayTransform: Decodable {
    var rotation: [Float]?
    var translation: [Float]?
    var scale: [Float]?
  }
  var parent: String?
  var textures: [String: String]?
  var elements: [ModelElement]?
  var translucent: Set<String> = []
  var ambientOcclusion: Bool?
  var display: [String: DisplayTransform]?
  private enum CodingKeys: String, CodingKey {
    case parent, textures, elements, display
    case ambientOcclusion = "ambientocclusion"
  }
  private struct Texture: Decodable {
    var sprite: String
    var forceTranslucent: Bool
    private enum CodingKeys: String, CodingKey {
      case sprite
      case forceTranslucent = "force_translucent"
    }
    init(from decoder: Decoder) throws {
      if let string = try? decoder.singleValueContainer().decode(String.self) {
        sprite = string
        forceTranslucent = false
      } else {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sprite = try container.decode(String.self, forKey: .sprite)
        forceTranslucent =
          try container.decodeIfPresent(Bool.self, forKey: .forceTranslucent) ?? false
      }
    }
  }
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    parent = try container.decodeIfPresent(String.self, forKey: .parent)
    display = try container.decodeIfPresent([String: DisplayTransform].self, forKey: .display)
    ambientOcclusion = try container.decodeIfPresent(Bool.self, forKey: .ambientOcclusion)
    elements = try container.decodeIfPresent([ModelElement].self, forKey: .elements)
    let values = try container.decodeIfPresent([String: Texture].self, forKey: .textures)
    textures = values?.mapValues(\.sprite)
    translucent = Set((values ?? [:]).filter { $0.value.forceTranslucent }.map(\.key))
  }
}

struct ResolvedModel {
  var textures: [String: String]
  var elements: [ModelElement]
  var translucent: Set<String> = []
  var ambientOcclusion = true
  var display: [String: ModelDefinition.DisplayTransform] = [:]
  func isTranslucent(_ reference: String) -> Bool {
    var value = !reference.hasPrefix("#") && textures[reference] != nil ? "#" + reference : reference
    var visited = Set<String>()
    while value.hasPrefix("#"), visited.insert(value).inserted {
      let key = String(value.dropFirst())
      if translucent.contains(key) { return true }
      guard let next = textures[key] else { return false }
      value = next
    }
    return false
  }
  func texture(_ reference: String) throws -> String {
    // A face may name its texture variable without the `#` (heavy_core's faces say "all"); the
    // game reads that as the variable too.
    var value = !reference.hasPrefix("#") && textures[reference] != nil ? "#" + reference : reference
    var visited = Set<String>()
    while value.hasPrefix("#") {
      guard visited.insert(value).inserted, let next = textures[String(value.dropFirst())] else {
        throw ModelError.invalidAsset(reference)
      }
      value = next
    }
    return try BlockResource(value).name
  }
}

// Each meshing job owns a resolver. A held snapshot's skins are one too, read by the meshers
// of every picture taken of it (they adopt them) from any thread: so every field is behind one
// lock, held only for the access itself, never while a model, a texture or a skin is made.
final class VanillaAssets: @unchecked Sendable {
  let root: URL
  private let lock = NSRecursiveLock()
  private var state = State()
  private struct State {
    var models: [String: ResolvedModel] = [:]
    var states: [String: BlockStateDefinition] = [:]
    var textures: [String: BlockTexture] = [:]
    var textureFacts: [String: TextureFacts] = [:]
    var skins: [String: SkinLibrary.Skin] = [:]
    var skinPlaces: [String: SIMD3<Int>] = [:]
    var unavailableSkins: Set<String> = []
    var glyphs: [Unicode.Scalar: SignTextModel.Glyph] = [:]
    var budget: DetailAccount?
    var bannerPatterns: [String: String] = [:]
    var bannerSprites: [String: [UInt8]] = [:]
  }
  private func locked<T>(_ body: (inout State) throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body(&state)
  }

  var skins: [String: SkinLibrary.Skin] {
    get { locked { $0.skins } }
    _modify {
      lock.lock()
      defer { lock.unlock() }
      yield &state.skins
    }
  }
  /// The block a skin key belongs to, for the skins of heads and shelves; entities' skins are
  /// keyed by entity and have no place.
  var skinPlaces: [String: SIMD3<Int>] {
    get { locked { $0.skinPlaces } }
    _modify {
      lock.lock()
      defer { lock.unlock() }
      yield &state.skinPlaces
    }
  }
  var unavailableSkins: Set<String> {
    get { locked { $0.unavailableSkins } }
    _modify {
      lock.lock()
      defer { lock.unlock() }
      yield &state.unavailableSkins
    }
  }
  /// The glyphs `SignTextModel` laid out with this resolver, their textures registered here.
  var glyphs: [Unicode.Scalar: SignTextModel.Glyph] {
    get { locked { $0.glyphs } }
    _modify {
      lock.lock()
      defer { lock.unlock() }
      yield &state.glyphs
    }
  }
  /// The snapshot budget the models built with this resolver charge their work to, when a
  /// mesher builds them.
  var budget: DetailAccount? {
    get { locked { $0.budget } }
    set { locked { $0.budget = newValue } }
  }
  /// Banner patterns' sprite textures by pattern, and sprites' pixels, read by `BannerModel`.
  var bannerPatterns: [String: String] {
    get { locked { $0.bannerPatterns } }
    _modify {
      lock.lock()
      defer { lock.unlock() }
      yield &state.bannerPatterns
    }
  }
  var bannerSprites: [String: [UInt8]] {
    get { locked { $0.bannerSprites } }
    _modify {
      lock.lock()
      defer { lock.unlock() }
      yield &state.bannerSprites
    }
  }

  struct TextureFacts {
    var width: Int
    var height: Int
    var opaque: Bool
    var translucent: Bool
    var animation: TextureAnimation.Table?
    /// Whether the texture changes from tick to tick, as the old renderer animated it.
    var animated: Bool { (animation?.ticks ?? 1) > 1 }
  }

  struct BlockTexture {
    var image: CGImage
    var opaque: Bool
    var animation: TextureAnimation? = nil
    var translucent = false
  }

  init(root: URL) { self.root = root }
  /// Takes another instance's skins and the textures registered with it (skins, capes),
  /// so a worker's own resolver draws the heads and players a snapshot's skins were prepared
  /// for.
  func adopt(_ other: VanillaAssets) {
    let theirs = other.locked { $0 }
    locked { state in
      state.skins.merge(theirs.skins) { _, theirs in theirs }
      state.unavailableSkins.formUnion(theirs.unavailableSkins)
      state.skinPlaces.merge(theirs.skinPlaces) { _, theirs in theirs }
      for (name, texture) in theirs.textures where name.hasPrefix("buildex:") {
        state.textures[name] = texture
      }
    }
  }

  /// Whether a texture of this name was made or given to this resolver.
  func hasRegisteredTexture(_ name: String) -> Bool { locked { $0.textures[name] != nil } }

  func registerTexture(_ name: String, image: CGImage, animation: TextureAnimation? = nil) {
    locked {
      $0.textures[name] = BlockTexture(image: image, opaque: false, animation: animation)
    }
  }

  /// The folder of extracted vanilla assets (`assets/`, `data/` and `manifest.json`), set once
  /// by the caller before anything is rendered.
  nonisolated(unsafe) static var directory: URL?

  /// The assets in `directory`, which must hold Minecraft `version`.
  static func installed(version: String) throws -> VanillaAssets {
    guard let root = directory,
      FileManager.default.fileExists(atPath: root.appendingPathComponent("manifest.json").path)
    else { throw ModelError.missingAssets }
    return VanillaAssets(root: root)
  }

  func url(_ resource: String, category: String, suffix: String) throws -> URL {
    let id = try BlockResource(resource)
    return root.appendingPathComponent("assets/\(id.namespace)/\(category)/\(id.path).\(suffix)")
  }

  private func decode<T: Decodable>(_ type: T.Type, _ name: String, category: String) throws -> T {
    try JSONDecoder().decode(
      type, from: Data(contentsOf: url(name, category: category, suffix: "json")))
  }

  func state(_ name: String) throws -> BlockStateDefinition {
    if let value = locked({ $0.states[name] }) { return value }
    let value = try decode(BlockStateDefinition.self, name, category: "blockstates")
    locked { $0.states[name] = value }
    return value
  }

  func model(_ name: String, ancestors: Set<String> = []) throws -> ResolvedModel {
    let name = try BlockResource(name).name
    if let value = locked({ $0.models[name] }) { return value }
    if ["minecraft:builtin/generated", "minecraft:builtin/entity"].contains(name) {
      return ResolvedModel(textures: [:], elements: [])
    }
    guard ancestors.count < 64, !ancestors.contains(name) else {
      throw ModelError.invalidAsset(name)
    }
    let definition = try decode(ModelDefinition.self, name, category: "models")
    var value = ResolvedModel(textures: [:], elements: [])
    if let parent = definition.parent {
      value = try model(parent, ancestors: ancestors.union([name]))
    }
    value.textures.merge(definition.textures ?? [:], uniquingKeysWith: { _, child in child })
    var display = definition.display ?? [:]
    for prefix in ["firstperson", "thirdperson"] {
      if display[prefix + "_lefthand"] == nil, let right = display[prefix + "_righthand"] {
        display[prefix + "_lefthand"] = right
      }
    }
    value.display.merge(display, uniquingKeysWith: { _, child in child })
    value.translucent.subtract((definition.textures ?? [:]).keys)
    value.translucent.formUnion(definition.translucent)
    if let elements = definition.elements { value.elements = elements }
    if let ao = definition.ambientOcclusion { value.ambientOcclusion = ao }
    locked { $0.models[name] = value }
    return value
  }

  func texture(_ name: String) throws -> BlockTexture {
    if let value = locked({ $0.textures[name] }) { return value }
    if let generated = TrimTexture.generate(name, assets: self) {
      let texture = BlockTexture(image: generated, opaque: false, animation: nil)
      locked { $0.textures[name] = texture }
      return texture
    }
    let url = try url(name, category: "textures", suffix: "png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let original = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
      throw ModelError.invalidAsset(name)
    }
    var animation: TextureAnimation?
    if let data = try? Data(contentsOf: url.appendingPathExtension("mcmeta")),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let metadata = json["animation"] as? [String: Any]
    {
      animation = try TextureAnimation(sheet: original, metadata: metadata)
    }
    let image = animation?.frames.first ?? original
    let alpha = Self.alpha(of: original)
    let value = BlockTexture(
      image: image, opaque: alpha.opaque, animation: animation, translucent: alpha.translucent)
    locked { $0.textures[name] = value }
    return value
  }

  /// Whether every pixel of a texture sheet is opaque, and whether any is partly transparent.
  static func alpha(of image: CGImage) -> (opaque: Bool, translucent: Bool) {
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    var translucent = false
    let opaque = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height,
          bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      translucent = stride(from: 3, to: buffer.count, by: 4).contains {
        buffer[$0] > 0 && buffer[$0] < 255
      }
      return stride(from: 3, to: buffer.count, by: 4).allSatisfy { buffer[$0] == 255 }
    }
    return (opaque, translucent)
  }

  /// What the mesher needs of a texture file, without keeping its pixels: its size, its alpha,
  /// and its animation table. Throws where `texture` throws.
  func textureInfo(_ name: String) throws -> TextureFacts {
    if let value = locked({ $0.textureFacts[name] }) { return value }
    let url = try url(name, category: "textures", suffix: "png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let original = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
      throw ModelError.invalidAsset(name)
    }
    var animation: TextureAnimation.Table?
    if let data = try? Data(contentsOf: url.appendingPathExtension("mcmeta")),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let metadata = json["animation"] as? [String: Any]
    {
      animation = try TextureAnimation.Table(
        sheetWidth: original.width, sheetHeight: original.height, metadata: metadata)
    }
    let alpha = Self.alpha(of: original)
    let value = TextureFacts(
      width: animation?.width ?? original.width, height: animation?.height ?? original.height,
      opaque: alpha.opaque, translucent: alpha.translucent, animation: animation)
    locked { $0.textureFacts[name] = value }
    return value
  }
}
