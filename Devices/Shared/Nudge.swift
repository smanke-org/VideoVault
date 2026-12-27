#if !os(visionOS)
import Foundation
import Network

/// How an Apple TV brings VideoVault to the front on an iPhone: tvOS shows its own list of nearby iPhones, and the one
/// picked gets a notification that opens the app. All that's sent is which request to show. The answer still goes
/// through the Mac, with Face ID.
enum Nudge { static let service = "videovault-unlock" }

#if os(tvOS)
extension Nudge {
    static func send(_ id: UUID, to e: NWEndpoint) async -> Bool {
        let c = NWConnection(to: e, using: .applicationService); defer { Task { try? await Task.sleep(for: .seconds(3)); c.cancel() } }
        let done = AsyncStream<Bool> { k in
            c.stateUpdateHandler = { s in switch s {
                case .ready: c.send(content: Data(id.uuidString.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { k.yield($0 == nil); k.finish() })
                case .failed, .cancelled: k.yield(false); k.finish()
                default: break } }
            c.start(queue: .global())
        }
        let limit = Task { try await Task.sleep(for: .seconds(30)); c.cancel() }; defer { limit.cancel() }
        for await ok in done { return ok }; return false
    }
}
#else
/// Waits for that connection while the app is in front.
final class NudgeListener {
    private var listener: NWListener?
    func start(_ got: @escaping @MainActor (UUID) -> Void) {
        guard listener == nil, let l = try? NWListener(using: .applicationService) else { return }
        l.service = .init(applicationService: Nudge.service); listener = l
        l.newConnectionHandler = { c in
            c.start(queue: .global()); Task { try? await Task.sleep(for: .seconds(20)); c.cancel() }
            c.receive(minimumIncompleteLength: 36, maximumLength: 36) { d, _, _, _ in if let d, let id = UUID(uuidString: String(decoding: d, as: UTF8.self)) { Task { @MainActor in got(id) } } }
        }
        l.stateUpdateHandler = { s in if case .failed(let e) = s { Debug.log("NUDGE \(e)") } }; l.start(queue: .global())
    }
    func stop() { listener?.cancel(); listener = nil }
}
#endif
#endif
