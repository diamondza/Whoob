// swift-tools-version:6.0
import PackageDescription
let package = Package(
  name: "WhoopCore",
  platforms: [.macOS(.v13), .iOS(.v16)],
  products: [
    .library(name: "WhoopCore", targets: ["WhoopCore"]),
    .library(name: "WhoopUI", targets: ["WhoopUI"]),
  ],
  dependencies: [
    // Argon2id (memory-hard KDF) for the production E2EE wrap-key derivation (envelope v2). swift-sodium vendors
    // libsodium for Apple platforms; the same Argon2id is available on Android via kotlin-multiplatform-libsodium.
    .package(url: "https://github.com/jedisct1/swift-sodium", from: "0.9.1"),
  ],
  targets: [
    .target(name: "WhoopCore", dependencies: [.product(name: "Sodium", package: "swift-sodium")]),
    .target(name: "WhoopUI", dependencies: ["WhoopCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "WhoopMacCollector", dependencies: ["WhoopCore"],
                      swiftSettings: [.swiftLanguageMode(.v5)]),
    .testTarget(name: "WhoopCoreTests", dependencies: ["WhoopCore"], resources: [.copy("Fixtures")]),
  ]
)
