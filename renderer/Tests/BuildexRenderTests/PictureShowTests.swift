import XCTest

@testable import BuildexRender

final class PictureShowTests: XCTestCase {
  // A small table of its own, so the expected values do not move as ids are added.
  private let ids = ["blocks", "sky", "cat", "dog", "player"]
  private let sets: [(name: String, ids: [String])] = [
    ("default", ["blocks", "sky", "cat", "dog", "player"]),
    ("pets", ["cat", "dog"]),
  ]

  private func resolve(_ text: String) throws -> [String] {
    try PictureShow.resolve(text, ids: ids, sets: sets)
  }

  func testEntriesApplyLeftToRight() throws {
    XCTAssertEqual(try resolve("pets,blocks,-cat"), ["dog", "blocks"])
    // A removal only takes away what is already there.
    XCTAssertEqual(try resolve("-cat,pets"), ["cat", "dog"])
    XCTAssertEqual(try resolve("default,-pets,cat"), ["blocks", "sky", "player", "cat"])
    XCTAssertEqual(try resolve("pets,-pets"), [])
  }

  func testAnUnknownNameIsAnErrorWithCloseNames() {
    XCTAssertThrowsError(try resolve("default,-pet,plyer")) { error in
      XCTAssertEqual(
        error as? PictureShow.Problem,
        .unknown([PictureShow.Unknown(name: "plyer", close: ["player"])]))
    }
    XCTAssertThrowsError(try resolve("pet")) { error in
      XCTAssertEqual(
        error as? PictureShow.Problem,
        .unknown([PictureShow.Unknown(name: "pet", close: ["pets"])]))
    }
    XCTAssertThrowsError(try resolve("default,,cat")) { error in
      XCTAssertEqual(error as? PictureShow.Problem, .emptyEntry)
    }
  }

  func testAnUnknownNameRemovedLaterIsNoError() throws {
    XCTAssertEqual(try resolve("pets,zombie,-zombie"), ["cat", "dog"])
    XCTAssertEqual(try resolve("pets,-zombie"), ["cat", "dog"])
  }
}
