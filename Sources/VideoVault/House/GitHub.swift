import Foundation

/// Talks to GitHub for updates. VideoVault's repository is private, so a plain request is told there is nothing there.
/// The `gh` tool, when it's installed and signed in on this Mac, asks on the app's behalf; VideoVault never sees a token.
nonisolated enum GitHub {
    static let tool = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    static let signInNote = "VideoVault's releases are private. To get updates on this Mac, install GitHub's gh tool and sign in with gh auth login."

    private static func run(_ args: [String], to file: URL? = nil) async -> (status: Int32, data: Data)? {
        guard let tool else { return nil }
        return await Task.detached { () -> (Int32, Data)? in
            let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            var e = ProcessInfo.processInfo.environment; e["GH_PROMPT_DISABLED"] = "1"; e["GH_NO_UPDATE_NOTIFIER"] = "1"; p.environment = e
            if let file { FileManager.default.createFile(atPath: file.path, contents: nil); guard let h = FileHandle(forWritingAtPath: file.path) else { return nil }; p.standardOutput = h } else { p.standardOutput = out }
            do { try p.run() } catch { return nil }
            let stop = DispatchWorkItem { p.terminate() }; DispatchQueue.global().asyncAfter(deadline: .now() + (file == nil ? 30 : 1800), execute: stop)
            let d = file == nil ? out.fileHandleForReading.readDataToEndOfFile() : Data(); p.waitUntilExit(); stop.cancel(); return (p.terminationStatus, d)
        }.value
    }
    /// Whether this Mac can see the releases at all, so "no updates" is never said when the answer is "not allowed to look".
    static func canSeeReleases() async -> Bool { await run(["api", "repos/\(UpdateController.repository)", "--jq", ".id"])?.status == 0 }
    /// JSON for an API path, or nil when it doesn't exist or can't be seen.
    static func get(_ path: String) async -> Data? { guard let r = await run(["api", path]), r.status == 0 else { return nil }; return r.data }
    static func download(asset api: String, to file: URL) async -> Bool { await run(["api", "-H", "Accept: application/octet-stream", api], to: file)?.status == 0 }
}
