import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures as PNG, encoded once with ImageIO from the image the renderer or Core Graphics
/// made: no NSImage, no TIFF in between.
enum PNGWriter {
  /// ImageIO could not make or finish the PNG.
  struct Failure: LocalizedError {
    var errorDescription: String? { "The picture could not be encoded." }
  }

  static func png(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
    else { throw Failure() }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw Failure() }
    return data as Data
  }
}
