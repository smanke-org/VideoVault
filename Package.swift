// swift-tools-version: 6.2
import PackageDescription

let brew = "/opt/homebrew/opt"
let package = Package(
    name: "VideoVault",
    platforms: [.macOS("27.0")],
    targets: [
        // Reads any container and copies its tracks untouched; also Argon2id from OpenSSL.
        .target(name: "CMedia",
                cSettings: [.unsafeFlags(["-I\(brew)/ffmpeg/include", "-I\(brew)/openssl@3/include"])],
                linkerSettings: [.unsafeFlags(["-L\(brew)/ffmpeg/lib", "-L\(brew)/openssl@3/lib"]),
                                 .linkedLibrary("avformat"), .linkedLibrary("avcodec"), .linkedLibrary("avutil"), .linkedLibrary("avfilter"), .linkedLibrary("swscale"), .linkedLibrary("swresample"),
                                 .linkedFramework("CoreVideo"), .linkedFramework("CoreMedia"), .linkedFramework("CoreFoundation"), .linkedFramework("VideoToolbox"), .linkedLibrary("crypto")]),
        // The paired connection. The device apps build the same files, so nothing here is Mac only.
        .target(name: "Link", swiftSettings: [.swiftLanguageMode(.v5)]),
        // The library itself: encryption, passwords, catalog, locations, import. No UI.
        .target(name: "VaultCore", dependencies: ["CMedia", "Link"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "VideoVault", dependencies: ["VaultCore", "Link"], swiftSettings: [.defaultIsolation(MainActor.self), .swiftLanguageMode(.v5)]),
        .testTarget(name: "VaultCoreTests", dependencies: ["VaultCore", "Link"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
