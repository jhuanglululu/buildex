import BuildexRender
import Foundation

let usage = """
  usage: buildex-render --assets DIR --sections DIR --out DIR [--width N] [--height N]
                        [--skins DIR] [--time TIME] [--show LIST] [--cut LIST]
                        (--views NAME[,NAME...] | --eye X Y Z --look-at X Y Z [--fov DEGREES] |
                         --pose NAME X Y Z X Y Z DEGREES)...
                        MANIFEST...
         buildex-render --list
         buildex-render skins --sections DIR MANIFEST...
         buildex-render face-colors --assets DIR --out FILE
  views: \(PictureView.allCases.map(\.rawValue).joined(separator: " "))
  pose: a view of your own: its name, the eye, the point it looks at and the field of view;
        any number of them, with --views or without
  time: \(PictureTime.names.map(\.name).joined(separator: " ")), or ticks 0 to 23999 (default noon)
  show: ids and sets separated by commas, applied left to right from none; a leading - removes
        (default \(PictureShow.defaultSet)); --list prints every id and set
  cut: SIDE=N separated by commas; leaves out every block past N toward that side
        (\(PictureCut.sides.joined(separator: " ")))
  """

struct UsageError: Error {
  var message: String
}

struct Options {
  var assets: URL?
  var sections: URL?
  var out: URL?
  var skins: URL?
  var width = 1024
  var height = 768
  var views: [PictureView]?
  var eye: SIMD3<Double>?
  var lookAt: SIMD3<Double>?
  var fov: Double?
  var time = PictureTime.noon
  var show = PictureShow.standard
  var cut = PictureCut.none
  var poses: [(name: String, camera: PictureCamera)] = []
  var manifests: [URL] = []
}

func parse(_ arguments: [String]) throws -> Options {
  var options = Options()
  var rest = arguments[...]
  func value(_ flag: String) throws -> String {
    guard let next = rest.popFirst() else { throw UsageError(message: "\(flag) needs a value.") }
    return next
  }
  func number(_ flag: String) throws -> Double {
    let text = try value(flag)
    guard let number = Double(text), number.isFinite else {
      throw UsageError(message: "\(flag) takes numbers; \"\(text)\" is not one.")
    }
    return number
  }
  func size(_ flag: String) throws -> Int {
    let text = try value(flag)
    guard let size = Int(text), size > 0 else {
      throw UsageError(message: "\(flag) takes a whole number of pixels above 0; \"\(text)\" is not one.")
    }
    return size
  }
  func point(_ flag: String) throws -> SIMD3<Double> {
    SIMD3(try number(flag), try number(flag), try number(flag))
  }
  func folder(_ flag: String) throws -> URL {
    URL(fileURLWithPath: try value(flag), isDirectory: true)
  }
  while let argument = rest.popFirst() {
    switch argument {
    case "--assets": options.assets = try folder(argument)
    case "--sections": options.sections = try folder(argument)
    case "--out": options.out = try folder(argument)
    case "--skins": options.skins = try folder(argument)
    case "--width": options.width = try size(argument)
    case "--height": options.height = try size(argument)
    case "--views":
      options.views = try value(argument).split(separator: ",", omittingEmptySubsequences: false)
        .map { name in
          guard let view = PictureView(rawValue: String(name)) else {
            throw UsageError(message: "There is no view \"\(name)\".")
          }
          return view
        }
    case "--eye": options.eye = try point(argument)
    case "--look-at": options.lookAt = try point(argument)
    case "--fov": options.fov = try number(argument)
    case "--time":
      let text = try value(argument)
      guard let ticks = PictureTime.ticks(text) else {
        throw UsageError(
          message:
            "There is no time \"\(text)\"; times: \(PictureTime.names.map(\.name).joined(separator: " ")), or ticks 0 to 23999."
        )
      }
      options.time = ticks
    case "--show":
      do { options.show = try PictureShow.resolve(try value(argument)) } catch let problem
        as PictureShow.Problem
      {
        throw UsageError(message: problem.description)
      }
    case "--cut":
      do { options.cut = try PictureCut(try value(argument)) } catch let problem
        as PictureCut.Problem
      {
        throw UsageError(message: problem.description)
      }
    case "--pose":
      let name = try value(argument)
      guard !name.isEmpty, !name.contains("/"), PictureView(rawValue: name) == nil else {
        throw UsageError(message: "\"\(name)\" cannot name a pose.")
      }
      let eye = try point(argument)
      let target = try point(argument)
      options.poses.append((name, .pose(eye: eye, lookAt: target, fov: try number(argument))))
    case "--list":
      print(PictureShow.listing)
      exit(0)
    case "-h", "--help":
      print(usage)
      exit(0)
    default:
      if argument.hasPrefix("--") { throw UsageError(message: "Unknown option \(argument).") }
      options.manifests.append(URL(fileURLWithPath: argument))
    }
  }
  guard options.assets != nil else { throw UsageError(message: "--assets is required.") }
  guard options.sections != nil else { throw UsageError(message: "--sections is required.") }
  guard options.out != nil else { throw UsageError(message: "--out is required.") }
  if options.views != nil || !options.poses.isEmpty {
    guard options.eye == nil, options.lookAt == nil, options.fov == nil else {
      throw UsageError(message: "Give either --views and --pose or --eye and --look-at, not both.")
    }
  } else {
    guard options.eye != nil, options.lookAt != nil else {
      throw UsageError(message: "Give --views, --pose, or --eye and --look-at.")
    }
  }
  guard !options.manifests.isEmpty else { throw UsageError(message: "Name at least one manifest.") }
  return options
}

func fail(_ message: String, code: Int32) -> Never {
  FileHandle.standardError.write(Data("buildex-render: \(message)\n".utf8))
  exit(code)
}

let launched = Date()
let arguments = Array(CommandLine.arguments.dropFirst())
let timing = ProcessInfo.processInfo.environment["BUILDEX_RENDER_TIMING"] == "1"

// A developer command, not part of the interface: writes the manifests and section files of the
// scenes built in code (`buildex-render dev-scene NAME... --sections DIR --out DIR`).
if arguments.first == "dev-scene" {
  var names: [String] = []
  var sections: URL?
  var out: URL?
  var rest = arguments.dropFirst()
  while let argument = rest.popFirst() {
    switch argument {
    case "--sections": sections = rest.popFirst().map { URL(fileURLWithPath: $0) }
    case "--out": out = rest.popFirst().map { URL(fileURLWithPath: $0) }
    default: names.append(argument)
    }
  }
  guard let sections, let out, !names.isEmpty else {
    fail("usage: buildex-render dev-scene NAME... --sections DIR --out DIR (scenes: \(DevelopmentScenes.names.joined(separator: ", ")))", code: 2)
  }
  do {
    for name in names {
      print(try DevelopmentScenes.write(name, sections: sections, captures: out).path)
    }
  } catch {
    fail(error.localizedDescription, code: 1)
  }
  exit(0)
}

// The texture URLs of the skins the captures need, one per line, for something else to
// download into a skins folder.
if arguments.first == "skins" {
  var sections: URL?
  var manifests: [URL] = []
  var rest = arguments.dropFirst()
  while let argument = rest.popFirst() {
    switch argument {
    case "--sections":
      guard let next = rest.popFirst() else { fail("--sections needs a value.\n\(usage)", code: 2) }
      sections = URL(fileURLWithPath: next, isDirectory: true)
    case "-h", "--help":
      print(usage)
      exit(0)
    default:
      if argument.hasPrefix("--") { fail("Unknown option \(argument).\n\(usage)", code: 2) }
      manifests.append(URL(fileURLWithPath: argument))
    }
  }
  guard let sections else { fail("--sections is required.\n\(usage)", code: 2) }
  guard !manifests.isEmpty else { fail("Name at least one manifest.\n\(usage)", code: 2) }
  do {
    for url in try CapturePictures.skinURLs(sections: sections, manifests: manifests) {
      print(url)
    }
  } catch {
    fail(error.localizedDescription, code: 1)
  }
  exit(0)
}

// The average colour of every block's faces in the assets, as JSON, for colour search.
if arguments.first == "face-colors" {
  var assets: URL?
  var out: URL?
  var rest = arguments.dropFirst()
  while let argument = rest.popFirst() {
    switch argument {
    case "--assets", "--out":
      guard let next = rest.popFirst() else { fail("\(argument) needs a value.\n\(usage)", code: 2) }
      if argument == "--assets" {
        assets = URL(fileURLWithPath: next, isDirectory: true)
      } else {
        out = URL(fileURLWithPath: next)
      }
    case "-h", "--help":
      print(usage)
      exit(0)
    default: fail("Unknown argument \(argument).\n\(usage)", code: 2)
    }
  }
  guard let assets else { fail("--assets is required.\n\(usage)", code: 2) }
  guard let out else { fail("--out is required.\n\(usage)", code: 2) }
  do {
    let count = try FaceColors.write(assets: assets, out: out)
    print("\(out.path)  \(count) blocks")
  } catch {
    fail(error.localizedDescription, code: 1)
  }
  exit(0)
}

let options: Options
do { options = try parse(arguments) } catch {
  fail("\((error as? UsageError)?.message ?? "\(error)")\n\(usage)", code: 2)
}

do {
  let pictures = try CapturePictures(
    assets: options.assets!, sections: options.sections!, skins: options.skins)
  try FileManager.default.createDirectory(at: options.out!, withIntermediateDirectories: true)
  var cameras: [(String, PictureCamera)] =
    (options.views ?? []).map { ($0.rawValue, .view($0)) } + options.poses.map { ($0.name, $0.camera) }
  if cameras.isEmpty {
    cameras = [
      ("pose", .pose(eye: options.eye!, lookAt: options.lookAt!, fov: options.fov ?? 70))
    ]
  }
  var first: Double?
  for manifest in options.manifests {
    let capture = try pictures.capture(manifest, cut: options.cut)
    for (label, camera) in cameras {
      let png = try pictures.picture(
        capture, camera: camera, width: options.width, height: options.height,
        time: options.time, show: options.show)
      let url = options.out!.appendingPathComponent("\(capture.name)-\(label)\(options.cut.suffix).png")
      do { try png.write(to: url, options: .atomic) } catch {
        throw CapturePictures.Failure(reason: "Cannot write \(url.path).")
      }
      print(url.path)
      fflush(stdout)
      if first == nil { first = Date().timeIntervalSince(launched) }
    }
    if let note = pictures.particleNote(capture) {
      FileHandle.standardError.write(Data("\(capture.name): \(note)\n".utf8))
    }
    if timing {
      for thing in pictures.unsupported(capture) {
        FileHandle.standardError.write(Data("unsupported in \(capture.name): \(thing)\n".utf8))
      }
    }
  }
  if timing {
    let t = pictures.timings
    let lines = String(
      format:
        "timing: first picture %.3f s after main; total %.3f s; context %.3f, reading %.3f (light %.4f), meshing %.3f, drawing %.3f, encoding %.3f, particles %.3f; %d section files decoded, %d section meshes built, %d particles drawn\n",
      first ?? 0, Date().timeIntervalSince(launched), t.context, t.reading, t.lighting, t.meshing, t.drawing,
      t.encoding, t.particles, t.sectionsDecoded, t.sectionsMeshed, t.particleCount)
    FileHandle.standardError.write(Data(lines.utf8))
  }
} catch {
  fail(error.localizedDescription, code: 1)
}
