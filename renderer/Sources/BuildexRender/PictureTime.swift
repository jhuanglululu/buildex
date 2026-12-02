/// The time of day a picture is lit for: a name or a tick count, as `--time` takes it.
public enum PictureTime {
  /// The names, with the ticks `/time set` gives them in game.
  public static let names: [(name: String, ticks: Int64)] = [
    ("sunrise", 23000), ("day", 1000), ("noon", 6000), ("sunset", 12000), ("night", 13000),
    ("midnight", 18000),
  ]
  public static let noon: Int64 = 6000

  /// The ticks of a name or of a whole number 0 to 23999; nil for anything else.
  public static func ticks(_ text: String) -> Int64? {
    if let named = names.first(where: { $0.name == text }) { return named.ticks }
    guard let ticks = Int64(text), (0..<24000).contains(ticks) else { return nil }
    return ticks
  }
}
