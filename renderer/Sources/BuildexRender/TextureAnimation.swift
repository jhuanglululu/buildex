import CoreGraphics
import Foundation

struct TextureAnimation {
  // One entry per Minecraft tick; repeated frames share the same image.
  var frames: [CGImage]
  var ticks: Int { frames.count }

  init(frames: [CGImage]) { self.frames = frames }

  /// How a sheet is cut and played: the frame size, the frames in play order with their
  /// durations in ticks, and whether frames blend into the next. Checked as the game checks
  /// them; a sheet that fails is an invalid asset.
  struct Table {
    var width: Int
    var height: Int
    var columns: Int
    var sequence: [(index: Int, ticks: Int)]
    var interpolate: Bool
    var ticks: Int { sequence.reduce(0) { $0 + $1.ticks } }

    init(sheetWidth: Int, sheetHeight: Int, metadata: [String: Any]) throws {
      let explicitWidth = metadata["width"] as? Int
      let explicitHeight = metadata["height"] as? Int
      width =
        explicitWidth ?? (explicitHeight == nil ? min(sheetWidth, sheetHeight) : sheetWidth)
      height =
        explicitHeight ?? (explicitWidth == nil ? min(sheetWidth, sheetHeight) : sheetHeight)
      let defaultTime = metadata["frametime"] as? Int ?? 1
      guard width > 0, height > 0, width <= 512, height <= 512,
        sheetWidth % width == 0, sheetHeight % height == 0, defaultTime > 0
      else { throw ModelError.invalidAsset("animation dimensions") }
      columns = sheetWidth / width
      let count = columns * (sheetHeight / height)
      sequence = try (metadata["frames"] as? [Any] ?? Array(0..<count)).map { entry in
        let object = entry as? [String: Any]
        guard let index = entry as? Int ?? object?["index"] as? Int else {
          throw ModelError.invalidAsset("animation frame")
        }
        let time = object?["time"] as? Int ?? defaultTime
        guard index >= 0, index < count, time > 0, time <= 4096 else {
          throw ModelError.invalidAsset("animation frame")
        }
        return (index, time)
      }
      interpolate = metadata["interpolate"] as? Bool == true
      let ticks = sequence.reduce(0) { $0 + $1.1 }
      guard !sequence.isEmpty, ticks <= 65_536, ticks * width * height <= 16_777_216 else {
        throw ModelError.invalidAsset("animation length")
      }
    }
  }

  init(sheet: CGImage, metadata: [String: Any]) throws {
    let table = try Table(sheetWidth: sheet.width, sheetHeight: sheet.height, metadata: metadata)
    let (width, height, sequence) = (table.width, table.height, table.sequence)
    var cache: [Int: CGImage] = [:]
    func tile(_ index: Int) throws -> CGImage {
      if let image = cache[index] { return image }
      guard
        let image = sheet.cropping(
          to: CGRect(
            x: index % (sheet.width / width) * width,
            y: index / (sheet.width / width) * height, width: width, height: height))
      else { throw ModelError.invalidAsset("animation frame") }
      cache[index] = image
      return image
    }
    frames = []
    for (i, entry) in sequence.enumerated() {
      let image = try tile(entry.0)
      let next = try tile(sequence[(i + 1) % sequence.count].0)
      for tick in 0..<entry.1 {
        if table.interpolate, tick > 0 {
          frames.append(try Self.blend(image, next, amount: Float(tick) / Float(entry.1)))
        } else {
          frames.append(image)
        }
      }
    }
  }

  private static func blend(_ first: CGImage, _ second: CGImage, amount: Float) throws -> CGImage {
    let width = first.width
    let height = first.height
    func pixels(_ image: CGImage) throws -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: width * height * 4)
      try bytes.withUnsafeMutableBytes { buffer in
        guard
          let context = CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ModelError.invalidAsset("animation interpolation") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      }
      return bytes
    }
    var bytes = try pixels(first)
    let other = try pixels(second)
    for i in bytes.indices {
      bytes[i] = UInt8((Float(bytes[i]) * (1 - amount) + Float(other[i]) * amount).rounded())
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
      let result = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw ModelError.invalidAsset("animation interpolation") }
    return result
  }
}
