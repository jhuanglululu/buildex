/// What a picture draws, as `--show` takes it: a comma-separated list of ids and sets applied
/// left to right, starting from nothing. A name adds its id or every id of its set; with a
/// leading `-` it removes them instead.
///
/// ```text
/// default                    every id but player
/// default,player             every id
/// default,-labels            the default without name labels
/// blocks,sky                 blocks and the sky, no entities
/// ```
///
/// A name that is neither an id nor a set is an error, unless a later `-name` removes it.
public struct PictureShow: Equatable, Sendable {
  /// The ids that are not entity types.
  public static let blocks = "blocks"
  public static let sky = "sky"
  public static let labels = "labels"

  /// Every entity type the renderer draws, the game's entity id without `minecraft:`.
  public static let entityTypes = [
    "acacia_boat", "acacia_chest_boat", "armor_stand", "bamboo_chest_raft", "bamboo_raft",
    "birch_boat", "birch_chest_boat", "block_display", "cherry_boat", "cherry_chest_boat",
    "chest_minecart", "command_block_minecart", "cushion", "dark_oak_boat",
    "dark_oak_chest_boat", "end_crystal", "furnace_minecart", "glow_item_frame",
    "hopper_minecart", "item_display", "item_frame", "jungle_boat", "jungle_chest_boat",
    "mangrove_boat", "mangrove_chest_boat", "mannequin", "minecart", "oak_boat",
    "oak_chest_boat", "painting", "pale_oak_boat", "pale_oak_chest_boat", "player",
    "poplar_boat", "poplar_chest_boat", "spawner_minecart", "spruce_boat", "spruce_chest_boat",
    "text_display", "tnt_minecart",
  ] + MobModels.types

  /// Every particle type the renderer draws, the game's particle id without `minecraft:`.
  public static let particleTypes = ParticleType.allCases.map(\.rawValue)

  /// Every id, in the order `--list` prints them.
  public static let ids = [blocks, sky, labels] + entityTypes + particleTypes

  /// The set `--show` is when not given: every id but `player`, because the people online stand
  /// in the way of the build more often than they are the subject.
  public static let defaultSet = "default"

  /// Every set and the ids it holds, in the order `--list` prints them.
  public static let sets: [(name: String, ids: [String])] = [
    (defaultSet, ids.filter { $0 != "player" }),
    ("entities", entityTypes),
    ("players", ["player", "mannequin"]),
    ("mobs", MobModels.types), ("hostile", MobModels.hostile), ("passive", MobModels.passive),
    ("particles", particleTypes),
  ]

  /// A name that is neither an id nor a set, with the ids and sets whose names are close to it.
  public struct Unknown: Equatable, Sendable {
    public var name: String
    public var close: [String]
  }

  /// Why a `--show` list could not be resolved.
  public enum Problem: Error, Equatable, CustomStringConvertible {
    /// An entry with no name: `""` or a lone `"-"`.
    case emptyEntry
    /// Names that no later entry removed, in the order given.
    case unknown([Unknown])

    public var description: String {
      switch self {
      case .emptyEntry:
        return "--show has an empty entry; give ids and sets separated by commas."
      case .unknown(let names):
        let lines = names.map { unknown in
          let close = unknown.close.joined(separator: " ")
          return close.isEmpty
            ? "There is no id or set \"\(unknown.name)\"."
            : "There is no id or set \"\(unknown.name)\"; close names: \(close)."
        }
        return (lines + ["--list prints every id and set."]).joined(separator: "\n")
      }
    }
  }

  /// The ids selected.
  public let ids: Set<String>

  public init(ids: Set<String>) { self.ids = ids }

  /// What `default` resolves to.
  public static let standard = PictureShow(ids: Set(ids).subtracting(["player"]))

  /// The selection `text` resolves to with the built-in ids and sets.
  public static func resolve(_ text: String) throws -> PictureShow {
    PictureShow(ids: Set(try resolve(text, ids: ids, sets: sets)))
  }

  /// The ids `text` resolves to, in the order they were first added, given the known `ids` and
  /// `sets` (each set holding ids). Entries are trimmed of spaces.
  static func resolve(_ text: String, ids: [String], sets: [(name: String, ids: [String])])
    throws -> [String]
  {
    let known = Set(ids)
    let members = Dictionary(sets.map { ($0.name, $0.ids) }, uniquingKeysWith: { a, _ in a })
    // Unknown names are kept until the end, so that a later removal also removes them.
    var selected: [String] = []
    for entry in text.split(separator: ",", omittingEmptySubsequences: false) {
      let entry = entry.trimmingCharacters(in: .whitespaces)
      let remove = entry.hasPrefix("-")
      let name = remove ? String(entry.dropFirst()) : entry
      guard !name.isEmpty else { throw Problem.emptyEntry }
      let named = members[name] ?? [name]
      if remove {
        let gone = Set(named)
        selected.removeAll { gone.contains($0) }
      } else {
        for id in named where !selected.contains(id) { selected.append(id) }
      }
    }
    let names = ids + sets.map(\.name)
    let unknown = selected.filter { !known.contains($0) }
    guard unknown.isEmpty else {
      throw Problem.unknown(unknown.map { Unknown(name: $0, close: close(to: $0, among: names)) })
    }
    return selected
  }

  /// The names in `names` close to `name`: at most two edits away (one for names of four
  /// letters or fewer), or holding it whole when it is three letters or more; nearest first.
  static func close(to name: String, among names: [String]) -> [String] {
    let limit = name.count <= 4 ? 1 : 2
    let scored = names.compactMap { candidate -> (Int, String)? in
      let distance = editDistance(name, candidate)
      if distance <= limit { return (distance, candidate) }
      if name.count >= 3, candidate.contains(name) { return (limit + 1, candidate) }
      return nil
    }
    return scored.sorted { $0 < $1 }.map(\.1)
  }

  /// The number of single-character insertions, deletions and substitutions from `a` to `b`.
  static func editDistance(_ a: String, _ b: String) -> Int {
    let b = Array(b)
    var previous = Array(0...b.count)
    for (i, x) in a.enumerated() {
      var current = [i + 1]
      for (j, y) in b.enumerated() {
        current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (x == y ? 0 : 1)))
      }
      previous = current
    }
    return previous[b.count]
  }

  /// What `--list` prints: every id on its own line, then every set with the ids it holds.
  public static var listing: String {
    var lines = ["ids:"] + ids.map { "  " + $0 }
    lines.append("sets:")
    for set in sets {
      let held = set.name == defaultSet ? "every id but player" : set.ids.joined(separator: " ")
      lines.append("  \(set.name): \(held)")
    }
    return lines.joined(separator: "\n")
  }

  public var blocks: Bool { ids.contains(Self.blocks) }
  public var sky: Bool { ids.contains(Self.sky) }
  public var labels: Bool { ids.contains(Self.labels) }

  /// Whether an entity of `type` (with or without `minecraft:`) is drawn.
  public func shows(entityType type: String) -> Bool {
    ids.contains(type.hasPrefix("minecraft:") ? String(type.dropFirst(10)) : type)
  }

  /// The particle types drawn.
  var particles: Set<ParticleType> {
    Set(ParticleType.allCases.filter { ids.contains($0.rawValue) })
  }

  /// What of a capture is meshed for this selection.
  var meshing: MeshSelection {
    MeshSelection(blocks: blocks, entityTypes: Set(Self.entityTypes.filter(ids.contains)))
  }
}

/// What of a capture is meshed: its blocks (with their block entities and beacon beams) or not,
/// and the entity types drawn (nil: every entity).
struct MeshSelection: Hashable, Sendable {
  var blocks = true
  var entityTypes: Set<String>? = nil

  static let everything = MeshSelection()

  func shows(_ entity: RenderEntity) -> Bool {
    guard let entityTypes else { return true }
    let type = entity.type.hasPrefix("minecraft:") ? String(entity.type.dropFirst(10)) : entity.type
    return entityTypes.contains(type)
  }

  /// A text that differs between selections, for mesh keys; empty for `everything`.
  var key: String {
    guard self != .everything else { return "" }
    let types = entityTypes.map { $0.sorted().joined(separator: ",") } ?? "*"
    return "|blocks=\(blocks)|entities=\(types)"
  }
}
