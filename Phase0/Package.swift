// swift-tools-version:6.0
// Phase 0 throwaway proofs. Not product code.
import PackageDescription
let package = Package(name: "Phase0", platforms: [.macOS(.v15)], targets: [
  .target(name: "CMedia", cSettings: [.unsafeFlags(["-I/opt/homebrew/include"])],
    linkerSettings: [.unsafeFlags(["-L/opt/homebrew/lib"]), .linkedLibrary("avformat"), .linkedLibrary("avcodec"),
                     .linkedLibrary("avfilter"), .linkedLibrary("avutil"), .linkedLibrary("swresample")]),
  .target(name: "VaultFile"),
  .target(name: "Link"),
  .executableTarget(name: "phase0", dependencies: ["CMedia", "VaultFile", "Link"]),
], swiftLanguageModes: [.v5])
