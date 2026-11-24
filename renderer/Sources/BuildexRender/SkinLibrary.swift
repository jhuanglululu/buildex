import Foundation

/// The skin a head, player or shelf item is drawn with. The renderer does no networking, so
/// only skins registered with the assets are used; every other one is the default skin.
enum SkinLibrary {
  struct Skin {
    var texture: String
    var slim: Bool
    var cape: String? = nil
  }
}
