import Foundation

/// The work one snapshot's entity and block-entity data may cost, so a broken or hostile capture
/// takes bounded time and memory: text read from the data (bytes parsed or scanned, components
/// expanded), text quads laid out, textures the app makes, and moving parts. Past a limit the
/// item asking draws its placeholder and is named unsupported with the reason.
///
/// Shared by the jobs meshing the snapshot's sections and its effects; thread-safe.
final class DetailBudget: @unchecked Sendable {
  enum Kind: Int, CaseIterable {
    case textBytes, textComponents, textQuads, madeTextures, parts

    /// What an agent reads when an item is past this limit.
    var reason: String {
      switch self {
      case .textBytes, .textComponents: return "text too complex"
      case .textQuads: return "too much text in the capture"
      case .madeTextures: return "too many banners, maps, glyphs or skins in the capture"
      case .parts: return "too many moving parts in the capture"
      }
    }
  }

  struct Limits: Sendable {
    /// Bytes of text components parsed from strings, and of text scanned for characters.
    var textBytes = 4_194_304
    /// Text components expanded, translation arguments included.
    var textComponents = 524_288
    /// Quads of laid-out text: glyphs, their shadows, bold copies, outlines and lines.
    var textQuads = 131_072
    /// Distinct textures the app makes for the snapshot.
    var madeTextures = 8_192
    /// Moving parts across the snapshot's detail meshes.
    var parts = DetailBuilder.totalPartLimit

    func value(_ kind: Kind) -> Int {
      switch kind {
      case .textBytes: return textBytes
      case .textComponents: return textComponents
      case .textQuads: return textQuads
      case .madeTextures: return madeTextures
      case .parts: return parts
      }
    }
  }

  let limits: Limits
  private let lock = NSLock()
  private var spent = [Int](repeating: 0, count: Kind.allCases.count)
  private var made = Set<String>()

  init(_ limits: Limits = Limits()) { self.limits = limits }

  /// Takes `amount` of `kind`, or nothing and throws `ModelError.overBudget` when it does not
  /// fit.
  func spend(_ kind: Kind, _ amount: Int) throws {
    guard amount > 0 else { return }
    try lock.withLock {
      let total = spent[kind.rawValue].addingReportingOverflow(amount)
      guard !total.overflow, total.partialValue <= limits.value(kind) else {
        // Spent: whatever asks next is refused before it does the work.
        spent[kind.rawValue] = limits.value(kind)
        throw ModelError.overBudget(kind.reason)
      }
      spent[kind.rawValue] = total.partialValue
    }
  }

  /// Throws when `kind` is spent, so an item asks before doing work it would be refused.
  func check(_ kind: Kind) throws {
    try lock.withLock {
      guard spent[kind.rawValue] < limits.value(kind) else {
        throw ModelError.overBudget(kind.reason)
      }
    }
  }

  /// Counts a made texture once per snapshot by its name; throws past the limit.
  func make(_ name: String) throws {
    try lock.withLock {
      guard !made.contains(name) else { return }
      guard made.count < limits.madeTextures else {
        throw ModelError.overBudget(Kind.madeTextures.reason)
      }
      made.insert(name)
      spent[Kind.madeTextures.rawValue] = made.count
    }
  }

  func spent(_ kind: Kind) -> Int { lock.withLock { spent[kind.rawValue] } }

  /// Takes what a job took before (a cached mesh's charges) all at once if it all fits, and
  /// returns true; otherwise takes nothing and returns false.
  func charge(_ charges: DetailCharges) -> Bool {
    lock.withLock {
      for kind in Kind.allCases where kind != .madeTextures {
        let total = spent[kind.rawValue].addingReportingOverflow(charges.amounts[kind.rawValue])
        guard !total.overflow, total.partialValue <= limits.value(kind) else { return false }
      }
      let added = charges.made.subtracting(made)
      guard made.count + added.count <= limits.madeTextures else { return false }
      for kind in Kind.allCases where kind != .madeTextures {
        spent[kind.rawValue] += charges.amounts[kind.rawValue]
      }
      made.formUnion(added)
      spent[Kind.madeTextures.rawValue] = made.count
      return true
    }
  }
}

/// What one job took of a snapshot's budget: amounts by kind and the made textures it named.
/// A cached mesh keeps its charges, so a later snapshot drawing it pays them again.
struct DetailCharges: Sendable, Equatable {
  var amounts = [Int](repeating: 0, count: DetailBudget.Kind.allCases.count)
  var made = Set<String>()
  var isEmpty: Bool { made.isEmpty && amounts.allSatisfy { $0 == 0 } }
}

/// One job's use of a snapshot's budget: whether it took any and whether it was refused, so the
/// snapshot can be meshed again in a fixed order when the budget ran out (`SectionMesher`).
/// Used by one thread at a time.
final class DetailAccount: @unchecked Sendable {
  let budget: DetailBudget
  private(set) var used = false
  private(set) var refused = false
  /// What it took.
  private(set) var charges = DetailCharges()

  init(_ budget: DetailBudget) { self.budget = budget }

  func spend(_ kind: DetailBudget.Kind, _ amount: Int) throws {
    guard amount > 0 else { return }
    used = true
    do { try budget.spend(kind, amount) } catch {
      refused = true
      throw error
    }
    charges.amounts[kind.rawValue] += amount
  }

  func check(_ kind: DetailBudget.Kind) throws {
    do { try budget.check(kind) } catch {
      used = true
      refused = true
      throw error
    }
  }

  func make(_ name: String) throws {
    used = true
    do { try budget.make(name) } catch {
      refused = true
      throw error
    }
    charges.made.insert(name)
  }
}
