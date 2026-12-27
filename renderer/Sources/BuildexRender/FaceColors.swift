import CoreGraphics
import Foundation
import simd

/// The average colour of each block's faces, for colour search in the catalog: for every block
/// the vanilla assets define, its default state's model faces, their textures as the files hold
/// them (the first frame of an animation), before biome tint and lighting. A tinted texture
/// such as grass, leaves or water counts with its own grey pixels.
///
/// Each face's texture is sampled over its UV rectangle; transparent pixels weigh by their
/// alpha, and each face weighs by its area (and a random variant by its weight). A face counts
/// for the side its normal points to most, and for `all`. `variation` is the root mean square
/// of the three channels' standard deviations, divided by 255. Blocks whose model has no faces
/// (chests, signs, banners and other blocks drawn from their block entity) or does not load are
/// left out.
///
/// The client assets do not say which state is a block's default; `defaultProperties` picks
/// the values vanilla uses for most blocks.
public enum FaceColors {
  /// The format of the written file.
  public static let formatVersion = 1

  /// Writes `{"version", "minecraft_version", "blocks": {id: {face: {color, variation}}}}` to
  /// `out` for the extracted assets in `assets`. Returns how many blocks it lists.
  @discardableResult
  public static func write(assets: URL, out: URL) throws -> Int {
    let manifest = assets.appendingPathComponent("manifest.json")
    guard let data = try? Data(contentsOf: manifest),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let version = json["version"] as? String
    else {
      throw CapturePictures.Failure(
        reason: "\(assets.path) holds no extracted Minecraft assets (no manifest.json with a version).")
    }
    let folder = assets.appendingPathComponent("assets/minecraft/blockstates")
    let files: [String]
    do {
      files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch {
      throw CapturePictures.Failure(reason: "Cannot read the block states in \(folder.path).")
    }
    let resolver = VanillaAssets(root: assets)
    let baker = BlockModelBaker(assets: resolver)
    var blocks: [String: Any] = [:]
    for file in files.sorted() where file.hasSuffix(".json") {
      let name = String(file.dropLast(5))
      guard let faces = try? Self.faces(block: name, assets: resolver, baker: baker),
        !faces.isEmpty
      else { continue }
      blocks["minecraft:" + name] = faces
    }
    let document: [String: Any] = [
      "version": formatVersion, "minecraft_version": version, "blocks": blocks,
    ]
    let encoded = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    do {
      try FileManager.default.createDirectory(
        at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoded.write(to: out, options: .atomic)
    } catch {
      throw CapturePictures.Failure(reason: "Cannot write \(out.path).")
    }
    return blocks.count
  }

  /// The faces of one block's default state: `{face: {"color": [r, g, b], "variation": v}}`.
  static func faces(block: String, assets: VanillaAssets, baker: BlockModelBaker) throws
    -> [String: Any]
  {
    let definition = try assets.state(block)
    var moments: [String: Moments] = [:]
    for options in definition.matching(defaultProperties(block: block, definition: definition)) {
      let total = Double(options.values.reduce(0) { $0 + max(1, $1.weight ?? 1) })
      for variant in options.values {
        let weight = Double(max(1, variant.weight ?? 1)) / total
        for quad in try baker.bake(variant) {
          let cross = simd_cross(
            quad.vertices[1] - quad.vertices[0], quad.vertices[3] - quad.vertices[0])
          let area = Double(simd_length(cross))
          guard area > 0 else { continue }
          let sample = try sample(assets.texture(quad.texture).image, uv: quad.uv)
          moments[BlockFace.nearest(cross).rawValue, default: Moments()].add(
            sample, scale: area * weight)
          moments["all", default: Moments()].add(sample, scale: area * weight)
        }
      }
    }
    return moments.compactMapValues { $0.result }
  }

  /// The value of every property the block state file names, as vanilla's default state has
  /// it for most blocks: `axis` y, `facing` north, the bottom or lower half, booleans false,
  /// sides none, numbers their smallest, and a few blocks' own defaults.
  static func defaultProperties(block: String, definition: BlockStateDefinition) -> [String: String]
  {
    var values: [String: Set<String>] = [:]
    func note(_ key: String, _ value: String) {
      let text = value.hasPrefix("!") ? String(value.dropFirst()) : value
      for part in text.split(separator: "|") { values[key, default: []].insert(String(part)) }
    }
    func walk(_ condition: StateCondition) {
      switch condition {
      case .all(let parts), .any(let parts): parts.forEach(walk)
      case .property(let key, let value): note(key, value)
      }
    }
    for key in (definition.variants ?? [:]).keys {
      for clause in key.split(separator: ",") {
        let pair = clause.split(separator: "=", maxSplits: 1).map(String.init)
        if pair.count == 2 { note(pair[0], pair[1]) }
      }
    }
    for part in definition.multipart ?? [] { part.when.map(walk) }
    var result: [String: String] = [:]
    for (key, seen) in values {
      result[key] = override(block: block, property: key) ?? usual(property: key, seen: seen)
    }
    return result
  }

  private static func usual(property: String, seen: Set<String>) -> String {
    func first(_ preferred: [String]) -> String? { preferred.first { seen.contains($0) } }
    switch property {
    case "axis": return "y"
    case "facing": return first(["north", "down", "up"]) ?? seen.min()!
    case "half": return first(["lower", "bottom"]) ?? seen.min()!
    case "type": return first(["bottom", "single", "normal"]) ?? seen.min()!
    case "shape": return first(["straight", "north_south"]) ?? seen.min()!
    case "face": return first(["wall"]) ?? seen.min()!
    case "attachment": return first(["floor"]) ?? seen.min()!
    case "hinge": return first(["left"]) ?? seen.min()!
    default: break
    }
    if seen.isSubset(of: ["true", "false"]) { return "false" }
    if seen.isSubset(of: ["none", "low", "tall", "side", "up"]) { return "none" }
    let numbers = seen.compactMap { Int($0) }
    if numbers.count == seen.count, let smallest = numbers.min() { return String(smallest) }
    return seen.min()!
  }

  private static func override(block: String, property: String) -> String? {
    let mushroom = ["brown_mushroom_block", "red_mushroom_block", "mushroom_stem"]
    if mushroom.contains(block),
      ["north", "east", "south", "west", "up", "down"].contains(property)
    {
      return "true"
    }
    if property == "up", block.hasSuffix("_wall") { return "true" }
    if property == "lit", block.hasSuffix("campfire") { return "true" }
    if property == "facing" {
      if block == "hopper" { return "down" }
      if block == "observer" { return "south" }
      if block == "end_rod" || block.hasSuffix("lightning_rod") || block == "amethyst_cluster"
        || block.hasSuffix("_amethyst_bud") || block == "ice_crystal"
        || block.hasSuffix("shulker_box")
      {
        return "up"
      }
    }
    return nil
  }

  /// Alpha-weighted sums of a texture's pixels and of their squares, per channel.
  struct Moments {
    var weight = 0.0
    var sum = SIMD3<Double>(repeating: 0)
    var squares = SIMD3<Double>(repeating: 0)
    mutating func add(_ other: Moments, scale: Double) {
      weight += other.weight * scale
      sum += other.sum * scale
      squares += other.squares * scale
    }
    var result: [String: Any]? {
      guard weight > 0 else { return nil }
      let mean = sum / weight
      let variance = squares / weight - mean * mean
      let variation = sqrt(max(0, (variance.x + variance.y + variance.z) / 3)) / 255
      return [
        "color": [mean.x, mean.y, mean.z].map { Int(max(0, min(255, $0.rounded()))) },
        "variation": (variation * 10000).rounded() / 10000,
      ]
    }
  }

  /// The pixels of `image` inside the rectangle the UVs span, each weighing its alpha over the
  /// rectangle's pixel count, colours not premultiplied.
  static func sample(_ image: CGImage, uv: [SIMD2<Float>]) throws -> Moments {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height,
          bitsPerComponent: 8, bytesPerRow: width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw ModelError.invalidAsset("texture pixels") }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    let minU = Double(uv.map(\.x).min() ?? 0)
    let maxU = Double(uv.map(\.x).max() ?? 1)
    let minV = Double(uv.map(\.y).min() ?? 0)
    let maxV = Double(uv.map(\.y).max() ?? 1)
    let x0 = max(0, min(width - 1, Int(floor(minU * Double(width)))))
    let x1 = max(x0 + 1, min(width, Int(ceil(maxU * Double(width)))))
    let y0 = max(0, min(height - 1, Int(floor(minV * Double(height)))))
    let y1 = max(y0 + 1, min(height, Int(ceil(maxV * Double(height)))))
    var result = Moments()
    let count = Double((x1 - x0) * (y1 - y0))
    for y in y0..<y1 {
      for x in x0..<x1 {
        let i = (y * width + x) * 4
        let alpha = Double(bytes[i + 3]) / 255
        guard alpha > 0 else { continue }
        let rgb =
          SIMD3<Double>(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])) / alpha
        result.weight += alpha / count
        result.sum += rgb * alpha / count
        result.squares += rgb * rgb * alpha / count
      }
    }
    return result
  }
}
