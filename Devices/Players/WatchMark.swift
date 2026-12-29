import SwiftUI

/// Tells an unwatched video, one in progress and a finished one apart: a dot, a half-filled circle, a check mark.
public struct WatchMark: View {
    let position: Double?, played: Bool, finished: Bool, size: Double
    /// An older Mac doesn't say what's finished; then it's what was watched and has no place to resume.
    public init(position: Double?, played: Bool, finished: Bool?, size: Double) { self.position = position; self.played = played; self.finished = finished ?? (played && position == nil); self.size = size }
    public static func name(position: Double?, played: Bool, finished: Bool) -> String { finished ? "Finished" : position != nil || played ? "In progress" : "Unwatched" }
    public var body: some View {
        let n = Self.name(position: position, played: played, finished: finished)
        Group {
            switch n {
            case "Finished": Image(systemName: "checkmark.circle.fill").resizable().foregroundStyle(.green)
            case "In progress": Image(systemName: "circle.lefthalf.filled").resizable().foregroundStyle(.tint)
            default: Circle().fill(.tint).padding(size * 0.2)
            }
        }.frame(width: size, height: size).accessibilityLabel(n)
        #if !os(tvOS)
        .help(n)
        #endif
    }
}
