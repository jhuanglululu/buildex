// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "BuildexRender",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "BuildexRender", targets: ["BuildexRender"]),
    .executable(name: "buildex-render", targets: ["buildex-render"]),
  ],
  targets: [
    .target(name: "BuildexRender"),
    .executableTarget(name: "buildex-render", dependencies: ["BuildexRender"]),
    .testTarget(name: "BuildexRenderTests", dependencies: ["BuildexRender"]),
  ],
  swiftLanguageModes: [.v5]
)
