import XCTest

@testable import BuildexRender

final class SkinTexturesTests: XCTestCase {
  // A textures property as a profile carries it: base64 of JSON naming a slim skin and a cape.
  // The URLs come back exactly as written; a URL off textures.minecraft.net is not taken.
  func testReadsSkinAndCapeURLsFromATexturesProperty() {
    let skin = "http://textures.minecraft.net/texture/" + String(repeating: "0a", count: 32)
    let cape = "https://textures.minecraft.net/texture/" + String(repeating: "1b", count: 16)
    let json = """
      {"timestamp":1,"profileName":"Someone","textures":{\
      "SKIN":{"url":"\(skin)","metadata":{"model":"slim"}},\
      "CAPE":{"url":"\(cape)"}}}
      """
    let found = SkinLibrary.textures(Data(json.utf8).base64EncodedString())
    XCTAssertEqual(found.skin, SkinLibrary.SkinRequest(url: skin, slim: true))
    XCTAssertEqual(found.cape, cape)
    XCTAssertEqual(SkinLibrary.fileName(skin), String(repeating: "0a", count: 32) + ".png")

    let wide = #"{"textures":{"SKIN":{"url":"\#(skin)"}}}"#
    XCTAssertEqual(
      SkinLibrary.textures(Data(wide.utf8).base64EncodedString()).skin,
      SkinLibrary.SkinRequest(url: skin, slim: false))

    let elsewhere = #"{"textures":{"SKIN":{"url":"https://example.com/texture/\#(String(repeating: "0a", count: 32))"}}}"#
    XCTAssertNil(SkinLibrary.textures(Data(elsewhere.utf8).base64EncodedString()).skin)
    XCTAssertNil(SkinLibrary.textures("not base64").skin)
  }
}
