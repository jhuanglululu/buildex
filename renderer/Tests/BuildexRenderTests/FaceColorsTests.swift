import CoreGraphics
import XCTest

@testable import BuildexRender

final class FaceColorsTests: XCTestCase {
  private let full: [SIMD2<Float>] = [[0, 0], [0, 1], [1, 1], [1, 0]]

  private func image(_ bytes: [UInt8], width: Int, height: Int) throws -> CGImage {
    try XCTUnwrap(
      CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
        provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent))
  }

  // A half-transparent red pixel counts as red, not darkened; a fully transparent one not at all.
  func testTransparentPixelsAreLeftOutAndAlphaIsUndone() throws {
    let pixels = try image([255, 0, 0, 128, 0, 0, 255, 0], width: 2, height: 1)
    let result = try XCTUnwrap(FaceColors.sample(pixels, uv: full).result)
    XCTAssertEqual(result["color"] as? [Int], [255, 0, 0])
    XCTAssertEqual(result["variation"] as? Double, 0)
  }

  // Red over blue: mean (127.5, 0, 127.5); each of red and blue deviates 127.5, so the RMS over
  // three channels is sqrt(2 * 127.5² / 3) / 255 = 0.4082. The top half of the UVs is red only.
  func testVariationIsScaledTo255AndTheUVsChooseThePixels() throws {
    let pixels = try image([255, 0, 0, 255, 0, 0, 255, 255], width: 1, height: 2)
    let whole = try XCTUnwrap(FaceColors.sample(pixels, uv: full).result)
    XCTAssertEqual(whole["color"] as? [Int], [128, 0, 128])
    XCTAssertEqual(try XCTUnwrap(whole["variation"] as? Double), 0.4082, accuracy: 0.00005)
    let top = try XCTUnwrap(
      FaceColors.sample(pixels, uv: [[0, 0], [0, 0.5], [1, 0.5], [1, 0]]).result)
    XCTAssertEqual(top["color"] as? [Int], [255, 0, 0])
  }
}
