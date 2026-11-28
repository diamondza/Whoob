// swift-tools-version:6.0
// Exporter for an AUTHENTIC but SYNTHETIC PersistedState blob (no personal data). Encodes a PersistedState built
// with fake values via the REAL Swift JSONEncoder, so the Kotlin PersistedStateDoc round-trip golden tests against
// genuine Swift-encoded JSON. Depends on WhoopCore by PATH (does NOT modify whoop-app).
// Place at ~/state-golden-export on the Mac. Run:  swift run stategolden > synthetic_state.json
import PackageDescription
let package = Package(
  name: "stategolden",
  platforms: [.macOS(.v13)],
  dependencies: [.package(path: "../whoop-app/WhoopCore")],
  targets: [
    .executableTarget(name: "stategolden", dependencies: [.product(name: "WhoopCore", package: "WhoopCore")])
  ]
)
