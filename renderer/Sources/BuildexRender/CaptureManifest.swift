import Foundation

/// A capture manifest: what was captured (world, branch, box), the sections on the world grid
/// by hash, the render properties of every block state in them and the hash of the entities.
public struct CaptureManifest: Codable, Equatable {
  /// One section: its position (block coordinate ÷ 16, rounded down) and its hash.
  public struct Section: Codable, Equatable {
    public var at: [Int]
    public var hash: String

    public init(at: [Int], hash: String) {
      self.at = at
      self.hash = hash
    }
  }

  /// What the server says of a block state: how it shades its neighbours' corners, whether it is
  /// a full solid cube, and how it takes and gives light. `shade_brightness` and
  /// `collision_full` are null when `dynamic_shape` is true.
  public struct StateProperties: Codable, Equatable {
    public var shadeBrightness: Float?
    public var collisionFull: Bool?
    public var solidRender: Bool
    public var lightDampening: Int
    public var lightEmission: Int
    public var emissiveRendering: Bool
    public var dynamicShape: Bool

    public init(
      shadeBrightness: Float?, collisionFull: Bool?, solidRender: Bool, lightDampening: Int,
      lightEmission: Int, emissiveRendering: Bool, dynamicShape: Bool
    ) {
      self.shadeBrightness = shadeBrightness
      self.collisionFull = collisionFull
      self.solidRender = solidRender
      self.lightDampening = lightDampening
      self.lightEmission = lightEmission
      self.emissiveRendering = emissiveRendering
      self.dynamicShape = dynamicShape
    }

    enum CodingKeys: String, CodingKey {
      case shadeBrightness = "shade_brightness"
      case collisionFull = "collision_full"
      case solidRender = "solid_render"
      case lightDampening = "light_dampening"
      case lightEmission = "light_emission"
      case emissiveRendering = "emissive_rendering"
      case dynamicShape = "dynamic_shape"
    }

    public func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      // Null, not left out, as the plugin writes them.
      try container.encode(shadeBrightness, forKey: .shadeBrightness)
      try container.encode(collisionFull, forKey: .collisionFull)
      try container.encode(solidRender, forKey: .solidRender)
      try container.encode(lightDampening, forKey: .lightDampening)
      try container.encode(lightEmission, forKey: .lightEmission)
      try container.encode(emissiveRendering, forKey: .emissiveRendering)
      try container.encode(dynamicShape, forKey: .dynamicShape)
    }

    /// The properties as the mesher and the sky read them.
    var light: SnapshotLightProperties {
      SnapshotLightProperties(
        shadeBrightness: shadeBrightness, collisionFull: collisionFull, solidRender: solidRender,
        lightDampening: lightDampening, dynamicShape: dynamicShape, lightEmission: lightEmission,
        emissiveRendering: emissiveRendering)
    }
  }

  /// The capture's name, which the client adds; nil in a manifest without one.
  public var name: String?
  public var world: String
  public var branch: String
  /// Two inclusive corners, min corner first: what the pictures frame and show.
  public var box: [Int]
  public var capturedAt: String
  public var minecraftVersion: String
  public var sections: [Section]
  public var states: [String: StateProperties]
  /// The vanilla state that each state of a custom block looks like, and is drawn as; nil when no
  /// section has one.
  public var looks: [String: String]?
  /// The hash of the entities' JSON array in the store; nil when there are none.
  public var entities: String?

  public init(
    name: String?, world: String, branch: String, box: [Int], capturedAt: String,
    minecraftVersion: String, sections: [Section], states: [String: StateProperties],
    looks: [String: String]? = nil, entities: String? = nil
  ) {
    self.name = name
    self.world = world
    self.branch = branch
    self.box = box
    self.capturedAt = capturedAt
    self.minecraftVersion = minecraftVersion
    self.sections = sections
    self.states = states
    self.looks = looks
    self.entities = entities
  }

  enum CodingKeys: String, CodingKey {
    case name, world, branch, box, sections, states, looks, entities
    case capturedAt = "captured_at"
    case minecraftVersion = "minecraft_version"
  }

  /// Why a manifest cannot be rendered.
  public struct Invalid: LocalizedError, Equatable {
    public var reason: String
    public var errorDescription: String? { reason }
  }

  /// The manifest in a file, its fields checked.
  public static func read(_ url: URL) throws -> CaptureManifest {
    let data: Data
    do { data = try Data(contentsOf: url) } catch {
      throw Invalid(reason: "Cannot read the manifest \(url.path).")
    }
    let manifest: CaptureManifest
    do { manifest = try JSONDecoder().decode(CaptureManifest.self, from: data) } catch {
      throw Invalid(reason: "The manifest \(url.path) is not a capture manifest: \(error).")
    }
    try manifest.check(url.path)
    return manifest
  }

  /// The box as bounds.
  var bounds: SnapshotBounds {
    SnapshotBounds(
      minX: box[0], minY: box[1], minZ: box[2], maxX: box[3], maxY: box[4], maxZ: box[5])
  }

  func check(_ path: String) throws {
    func fail(_ reason: String) -> Invalid { Invalid(reason: "The manifest \(path) \(reason).") }
    guard box.count == 6, box[0] <= box[3], box[1] <= box[4], box[2] <= box[5],
      box.allSatisfy({ abs($0) <= 30_000_000 })
    else { throw fail("has no box of two inclusive corners, min corner first") }
    guard !sections.isEmpty else { throw fail("lists no section") }
    for section in sections {
      guard section.at.count == 3, section.at.allSatisfy({ abs($0) <= 2_000_000 }) else {
        throw fail("has a section position that is not [sx, sy, sz]")
      }
      guard ContentHash(hex: section.hash) != nil else {
        throw fail("has a section hash \"\(section.hash)\" that is not 32 hex digits")
      }
    }
    guard Set(sections.map(\.at)).count == sections.count else {
      throw fail("lists a section position twice")
    }
    if let entities, ContentHash(hex: entities) == nil {
      throw fail("has an entities hash \"\(entities)\" that is not 32 hex digits")
    }
    for (name, properties) in states {
      guard (0...15).contains(properties.lightDampening),
        (0...15).contains(properties.lightEmission),
        properties.shadeBrightness.map({ $0.isFinite && (0...1).contains($0) }) != false
      else { throw fail("has render properties out of range for \(name)") }
    }
  }
}
