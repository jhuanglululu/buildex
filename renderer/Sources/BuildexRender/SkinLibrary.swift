import CoreGraphics
import Foundation
import ImageIO

/// The skins a capture draws its players, mannequins, player heads and head items with. The
/// renderer does no networking: `needs` finds the texture URLs in the capture's textures
/// properties, something else downloads them into a folder as `<hex>.png` (the URL's last
/// path component), and `prepare` registers the ones found there. A skin that is not there, or
/// a profile with no textures property, is drawn with the default skin.
enum SkinLibrary {
  struct Skin {
    var texture: String
    var slim: Bool
    var cape: String? = nil
  }

  /// A skin texture a capture names: its URL as written in the textures property, and whether
  /// the model has slim arms.
  struct SkinRequest: Equatable {
    var url: String
    var slim: Bool
  }

  /// What a capture's pictures need, by skin key: the key is the entity's id (its own skin, or
  /// the head item an item frame or item display shows), the entity's id, ":" and an equipment
  /// slot, a head block's "x,y,z", or that and ":shelf:" and a shelf slot.
  struct Needs {
    var skins: [String: SkinRequest] = [:]
    var capes: [String: String] = [:]
    /// The block each head and shelf key belongs to.
    var places: [String: SIMD3<Int>] = [:]

    /// Every URL needed, skins and capes, without duplicates, sorted.
    var urls: [String] { Array(Set(skins.values.map(\.url)).union(capes.values)).sorted() }
  }

  /// The skins and capes the textures properties of `record` name, for the heads, shelves and
  /// entities it draws (those in its box).
  static func needs(_ record: SnapshotRecord) -> Needs {
    var needs = Needs()
    var requests: [String: [String]] = [:]
    // Any long text in SNBT may be a textures property; the ones that are not fail to decode.
    func values(_ nbt: SNBTValue) -> [String] {
      switch nbt {
      case .scalar(let value): return value.count > 40 ? [value] : []
      case .list(let list): return list.flatMap(values)
      case .compound(let fields): return fields.values.flatMap(values)
      }
    }
    let box = record.coreBounds
    for tile in record.tiles where box.contains(x: tile.x, y: tile.y, z: tile.z) {
      let place = SIMD3(tile.x, tile.y, tile.z)
      let key = "\(tile.x),\(tile.y),\(tile.z)"
      if tile.state.contains("player"), let data = try? SNBTValue.parse(tile.clientSnbt) {
        requests[key] = values(data)
        needs.places[key] = place
      }
      var items = tile.shelfItems ?? [:]
      if tile.state.split(separator: "[").first?.hasSuffix("_shelf") == true,
        let snbt = try? SNBTValue.parse(tile.clientSnbt)
      {
        for item in (snbt["Items"]?.items ?? []).prefix(3) {
          guard let slot = item["Slot"]?.number, slot >= 0, slot < 3 else { continue }
          let slotKey = String(Int(slot))
          if items[slotKey] == nil { items[slotKey] = ShelfModel.appearance(item) }
        }
      }
      for (slot, appearance) in items {
        let shelfKey = key + ":shelf:" + slot
        requests[shelfKey] = appearance.textures
        needs.places[shelfKey] = place
      }
    }
    for entity in record.entities ?? [] {
      if let address = entity.playerAppearance?.capeTexture, allowedURL(address) != nil {
        needs.capes[entity.id] = address
      }
      let data = try? SNBTValue.parse(entity.snbt)
      let appearance = entity.frame?.appearance ?? entity.displayAppearance
      requests[entity.id] =
        entity.textures + (appearance?.textures ?? []) + (data.map(values) ?? [])
      for (slot, appearance) in entity.equipmentAppearance ?? [:] {
        requests[entity.id + ":" + slot] = appearance.textures
      }
    }
    for (key, values) in requests {
      for value in values {
        let found = textures(value)
        if let cape = found.cape { needs.capes[key] = cape }
        if needs.skins[key] == nil, let skin = found.skin { needs.skins[key] = skin }
      }
    }
    return needs
  }

  /// The skin and cape a textures property names: base64 of JSON whose `textures` holds `SKIN`
  /// (`url`, and `metadata.model` "slim" for slim arms) and `CAPE` (`url`). Only URLs on
  /// textures.minecraft.net are taken.
  static func textures(_ value: String) -> (skin: SkinRequest?, cape: String?) {
    guard let decoded = Data(base64Encoded: value),
      let json = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any],
      let textures = json["textures"] as? [String: Any]
    else { return (nil, nil) }
    var cape: String? = nil
    if let entry = textures["CAPE"] as? [String: Any], let address = entry["url"] as? String,
      allowedURL(address) != nil
    {
      cape = address
    }
    var skin: SkinRequest? = nil
    if let entry = textures["SKIN"] as? [String: Any], let address = entry["url"] as? String,
      allowedURL(address) != nil
    {
      skin = SkinRequest(
        url: address, slim: (entry["metadata"] as? [String: Any])?["model"] as? String == "slim")
    }
    return (skin, cape)
  }

  /// `value` as an https URL when it is a texture on textures.minecraft.net
  /// (`http(s)://textures.minecraft.net/texture/<32 to 64 hex digits>`, nothing else).
  static func allowedURL(_ value: String) -> URL? {
    guard var parts = URLComponents(string: value),
      ["http", "https"].contains(parts.scheme), parts.host == "textures.minecraft.net",
      parts.user == nil, parts.password == nil, parts.port == nil,
      parts.query == nil, parts.fragment == nil
    else { return nil }
    let path = parts.path.split(separator: "/")
    guard path.count == 2, path[0] == "texture", (32...64).contains(path[1].count),
      path[1].allSatisfy({ $0.isHexDigit && $0.isASCII })
    else { return nil }
    parts.scheme = "https"
    return parts.url
  }

  /// The file name of a texture URL in a skins folder: `<hex>.png`.
  static func fileName(_ url: String) -> String? {
    allowedURL(url).map { $0.lastPathComponent + ".png" }
  }

  /// A skin or cape image: a PNG of at most 1 MiB, 64 pixels wide and 32 or 64 high.
  static func image(_ data: Data) -> CGImage? {
    guard data.count <= 1_048_576, let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      properties[kCGImagePropertyPixelWidth] as? Int == 64,
      [32, 64].contains(properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }

  /// Registers with `assets` the skins and capes of `needs` found in `folder` (nil: none), as
  /// the mesher reads them. Keys whose skin is missing or unreadable are left to the default
  /// skin and listed as unavailable.
  static func prepare(_ needs: Needs, folder: URL?, assets: VanillaAssets) {
    var images: [String: CGImage] = [:]
    func load(_ url: String) -> CGImage? {
      if let image = images[url] { return image }
      guard let folder, let name = fileName(url),
        let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
        let image = image(data)
      else { return nil }
      images[url] = image
      return image
    }
    for (key, place) in needs.places { assets.skinPlaces[key] = place }
    for (key, request) in needs.skins {
      guard let image = load(request.url), let name = fileName(request.url) else {
        assets.unavailableSkins.insert(key)
        continue
      }
      let texture = "buildex:skin/" + name.dropLast(4)
      assets.registerTexture(texture, image: image)
      assets.skins[key] = Skin(texture: texture, slim: request.slim)
    }
    for (key, url) in needs.capes {
      guard let image = load(url), let name = fileName(url) else { continue }
      let texture = "buildex:cape/" + name.dropLast(4)
      assets.registerTexture(texture, image: image)
      var skin = assets.skins[key] ?? Skin(texture: "minecraft:entity/player/wide/steve", slim: false)
      skin.cape = texture
      assets.skins[key] = skin
    }
  }
}
