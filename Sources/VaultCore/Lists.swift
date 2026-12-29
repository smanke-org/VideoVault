import Foundation

/// The playlists that fill themselves.
public enum SmartList: Hashable, Sendable {
    case all, continueWatching, unwatched, recentlyPlayed, lastImport, days(Int), stars(Int), unrated, tag(String), location(UUID)

    public func contains(_ v: Video, lastBatch: UUID?, now: Date = Date()) -> Bool {
        switch self {
        case .all: true
        case .continueWatching: v.position != nil
        case .unwatched: !v.played
        case .recentlyPlayed: v.lastPlayed.map { now.timeIntervalSince($0) < 30 * 86_400 } ?? false
        case .lastImport: v.batch == lastBatch
        case .days(let n): now.timeIntervalSince(v.added) <= Double(n) * 86_400
        case .stars(let n): v.rating == n
        case .unrated: v.rating == 0
        case .tag(let t): v.tags.contains(t)
        case .location(let id): v.location == id
        }
    }
}

extension Library {
    public func list(_ s: SmartList) -> [Video] { let now = Date(); return videos.filter { s.contains($0, lastBatch: lastBatch, now: now) } }
    public var tags: [String] { Set(videos.flatMap(\.tags)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    public func rate(_ ids: Set<UUID>, _ stars: Int) throws { try change { c in for i in c.videos.indices where ids.contains(c.videos[i].id) { c.videos[i].rating = max(0, min(5, stars)) } } }
    public func setTags(_ id: UUID, _ tags: [String]) throws {
        var seen: Set<String> = []; let clean = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        try edit(id) { $0.tags = clean }
    }
    public func addTag(_ ids: Set<UUID>, _ tag: String) throws {
        let t = tag.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        try change { c in for i in c.videos.indices where ids.contains(c.videos[i].id) && !c.videos[i].tags.contains(where: { $0.lowercased() == t.lowercased() }) { c.videos[i].tags.append(t) } }
    }
    public func setPlayed(_ ids: Set<UUID>, _ on: Bool) throws { try change { c in for i in c.videos.indices where ids.contains(c.videos[i].id) { c.videos[i].played = on; c.videos[i].finished = on; c.videos[i].position = nil } } }
    public func clearHistory(_ ids: Set<UUID>) throws { try change { c in for i in c.videos.indices where ids.contains(c.videos[i].id) { c.videos[i].played = false; c.videos[i].finished = false; c.videos[i].position = nil; c.videos[i].plays = [] } } }

    /// Records a sitting: call it again with the same play as it goes on. It counts as played after 30 seconds, and once 95% has been
    /// watched the next play starts from the beginning.
    public func record(_ id: UUID, _ play: Play, position: Double) throws {
        guard let v = videos.first(where: { $0.id == id }) else { return }
        let done = position >= v.duration * 0.95, short = play.seconds < 5
        try edit(id) { v in
            let before = v.finished ?? v.isFinished
            v.position = done || position < 5 ? nil : position
            v.finished = before; if short { return }   // opening a video by mistake isn't history
            if let i = v.plays.firstIndex(where: { $0.id == play.id }) { v.plays[i] = play } else { v.plays.append(play) }
            if play.seconds >= min(30, v.duration * 0.5) { v.played = true }
            if done, v.played { v.finished = true }
        }
    }
}
