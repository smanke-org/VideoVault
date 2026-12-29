import SwiftUI

/// Videos being sent to the library on the other Mac.
struct SendPanel: View {
    @ObservedObject var sender: Sender; let shown: Bool
    var body: some View {
        let done = sender.items.count { $0.isFinished }, n = sender.items.count
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(sender.isBusy ? (sender.isPaused ? "Sending paused" : "Sending \(min(done + 1, n)) of \(n)") : "Sending finished").font(.headline)
                if sender.isBusy, !sender.isPaused, let t = sender.trouble { Text(t).foregroundStyle(.orange) }; Spacer()
                if sender.isBusy { Button(sender.isPaused ? "Resume" : "Pause") { sender.pause(!sender.isPaused) }; Button("Cancel All") { sender.cancelAll() } }
                if done > 0 { Button("Clear Finished") { sender.clearFinished() } }
            }.controlSize(.small)
            ScrollView { LazyVStack(alignment: .leading, spacing: 6) { ForEach(sender.items) { SendRow(sender: sender, item: $0, shown: shown) } } }.frame(maxHeight: min(150, CGFloat(n) * 26))
        }.padding(12)
    }
}
private struct SendRow: View {
    let sender: Sender, item: Sender.Item, shown: Bool
    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 18); VideoTitle(item.name, shown: shown).lineLimit(1).truncationMode(.middle); Spacer(minLength: 12)
            Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing).help(status)
            switch item.phase {
            case .sending, .importing, .verifying: ProgressView(value: item.progress).frame(width: 90); stop
            case .waiting: stop
            case .duplicate: Button("Send Anyway") { sender.retry(item.id, again: true) }.controlSize(.small)
            case .failed, .cancelled: Button("Try Again") { sender.retry(item.id, again: item.again) }.controlSize(.small)
            case .done: EmptyView()
            }
        }
    }
    private var stop: some View { Button { sender.cancel(item.id) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Cancel sending this video") }
    @ViewBuilder private var icon: some View {
        switch item.phase {
        case .done(let n): Image(systemName: n == nil ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(n == nil ? .green : .orange)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .duplicate: Image(systemName: "equal.circle").foregroundStyle(.secondary)
        case .cancelled: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
        default: Image(systemName: "arrow.up.circle").foregroundStyle(.tint)
        }
    }
    private var status: String {
        switch item.phase {
        case .waiting: "Waiting"; case .sending: "Sending"; case .importing: "Importing there"; case .verifying: "Checking the copy"; case .cancelled: "Cancelled"
        case .done(let n): n.map { "Imported. \($0)" } ?? "Imported and verified"
        case .duplicate(let t): "Already in the library as “\(t)”"; case .failed(let w): w
        }
    }
}
/// On the locked page, without any names.
struct SendingNote: View {
    @ObservedObject var sender: Sender
    var body: some View { if sender.isBusy { let n = sender.items.count { !$0.isFinished }; Label(sender.trouble ?? (n == 1 ? "Still sending 1 video" : "Still sending \(n) videos"), systemImage: "arrow.up.circle").foregroundStyle(.secondary) } }
}
