// swift-tools-version:6.0
// Standalone golden-vector exporter for the BLE codec (WhoopFrame / WhoopDecode / Accum).
// Runs on the Mac, depends on WhoopCore by PATH (does NOT modify whoop-app). Place at
// ~/whoopcodec-golden-export on the Mac so ../whoop-app/WhoopCore and the test fixture path resolve.
// Run:  swift run whoopcodec > codec.json     (no TZ needed — codec is timezone-independent)
import PackageDescription
let package = Package(
  name: "whoopcodec",
  platforms: [.macOS(.v13)],
  dependencies: [.package(path: "../whoop-app/WhoopCore")],
  targets: [
    .executableTarget(name: "whoopcodec", dependencies: [.product(name: "WhoopCore", package: "WhoopCore")])
  ]
)
