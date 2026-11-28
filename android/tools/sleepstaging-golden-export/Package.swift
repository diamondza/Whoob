// swift-tools-version:6.0
// Standalone golden-vector exporter for SleepStaging. Runs on the Mac, depends on WhoopCore by PATH
// (does NOT modify whoop-app). Placed at ~/sleepstaging-golden-export on the Mac so the relative path
// ../whoop-app/WhoopCore resolves. Run with:  TZ=UTC swift run sleepgolden > sleepstaging.json
import PackageDescription
let package = Package(
  name: "sleepgolden",
  platforms: [.macOS(.v13)],
  dependencies: [.package(path: "../whoop-app/WhoopCore")],
  targets: [
    .executableTarget(name: "sleepgolden", dependencies: [.product(name: "WhoopCore", package: "WhoopCore")])
  ]
)
