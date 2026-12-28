// swift-tools-version: 6.2
import PackageDescription

let brew = "/opt/homebrew/opt"
// FFmpeg without its GPL parts, made by Tools/build-ffmpeg.sh.
let ffmpeg = Context.packageDirectory + "/.build/ffmpeg"
let package = Package(
    name: "VideoVault",
    platforms: [.macOS("27.0")],
    targets: [
        // Reads any container and copies its tracks untouched, shut in a sandbox. The only place FFmpeg is linked.
        .executableTarget(name: "VideoVaultReader",
                cSettings: [.headerSearchPath("../CMedia"), .headerSearchPath("../CMedia/include"), .unsafeFlags(["-I\(ffmpeg)/include"])],
                linkerSettings: [.unsafeFlags(["-L\(ffmpeg)/lib", "-Xlinker", "-rpath", "-Xlinker", "\(ffmpeg)/lib"]),
                                 .linkedLibrary("avformat"), .linkedLibrary("avcodec"), .linkedLibrary("avutil"), .linkedLibrary("avfilter"), .linkedLibrary("swscale"), .linkedLibrary("swresample"),
                                 .linkedFramework("CoreVideo"), .linkedFramework("CoreMedia"), .linkedFramework("CoreFoundation"), .linkedFramework("IOSurface"), .linkedFramework("VideoToolbox")]),
        // Asks the reader; also Argon2id from OpenSSL.
        .target(name: "CMedia",
                cSettings: [.unsafeFlags(["-I\(brew)/openssl@3/include"])],
                linkerSettings: [.unsafeFlags(["-L\(brew)/openssl@3/lib"]), .linkedFramework("CoreVideo"), .linkedFramework("IOSurface"), .linkedLibrary("crypto")]),
        // The paired connection. The device apps build the same files, so nothing here is Mac only.
        .target(name: "Link", swiftSettings: [.swiftLanguageMode(.v5)]),
        // The library itself: encryption, passwords, catalog, locations, import. No UI.
        .target(name: "VaultCore", dependencies: ["CMedia", "Link"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // Plays from another Mac. Its Players folder is the device apps' own, so every player works the same way.
        .target(name: "MacClient", dependencies: ["Link"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "VideoVault", dependencies: ["VaultCore", "Link", "MacClient"], swiftSettings: [.defaultIsolation(MainActor.self), .swiftLanguageMode(.v5)]),
        .testTarget(name: "VaultCoreTests", dependencies: ["VaultCore", "Link", "MacClient", "CMedia", "VideoVaultReader"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
