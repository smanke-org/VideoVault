import Foundation

/// Asks the public GitHub repository about releases. No account, and nothing about this Mac or the library is sent.
nonisolated enum GitHub {
    private static let session: URLSession = { let c = URLSessionConfiguration.ephemeral; c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = 1800; c.httpCookieStorage = nil; return URLSession(configuration: c) }()
    private static func request(_ u: URL) -> URLRequest { var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData); r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept"); r.setValue("VideoVault", forHTTPHeaderField: "User-Agent"); return r }
    /// JSON for an API path, or nil when there is nothing there (404). Anything else that isn't an answer is an error.
    static func get(_ path: String) async throws -> Data? {
        let (d, r) = try await session.data(for: request(URL(string: "https://api.github.com/\(path)")!))
        switch (r as? HTTPURLResponse)?.statusCode {
        case 200: return d
        case 404: return nil
        case 403, 429: throw UpdateController.fail("GitHub is limiting requests from this network. Try again in an hour.")
        case let s: throw UpdateController.fail("GitHub answered with an error (\(s ?? 0)). Try again later.")
        }
    }
    static func download(_ u: URL, to file: URL) async throws {
        let (t, r) = try await session.download(for: URLRequest(url: u)); guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateController.fail("The download failed.") }
        try FileManager.default.moveItem(at: t, to: file)
    }
}
