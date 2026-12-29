import MacClient
import SwiftUI
import VaultCore

/// Settings › Storage › Remove Videos: everything in the library with its size, to clear out several at once.
struct RemoveVideosSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<UUID> = []
    @State private var search = ""
    @Bindable private var settings = AppSettings.shared
    @State private var bySize = true
    @State private var asking = false
    @State private var busy = false
    @State private var error: String?
    private var shown: [Video] {
        let v = model.library.videos.filter { search.isEmpty || $0.title.localizedStandardContains(search) || $0.tags.contains { $0.localizedStandardContains(search) } }
        return bySize ? v.sorted { $0.sizeOnDisk > $1.sizeOnDisk } : v.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    private func size(_ n: Int) -> String { Int64(n).formatted(.byteCount(style: .file)) }
    var body: some View {
        let chosen = model.library.videos.filter { picked.contains($0.id) }, can = shown.filter { model.library.isAvailable($0) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Remove Videos").font(.title2.bold())
            HStack { TextField("Search", text: $search, prompt: Text("Titles and tags")).textFieldStyle(.roundedBorder).labelsHidden(); Picker("Sort by", selection: $bySize) { Text("Size").tag(true); Text("Title").tag(false) }.fixedSize(); Toggle(isOn: $settings.showTitles) { Label(Veil.name, systemImage: Veil.symbol(settings.showTitles)) }.toggleStyle(.button).labelStyle(.iconOnly).help(settings.showTitles ? "Hide thumbnails and titles" : "Show thumbnails and titles") }
            List(shown) { v in
                let there = model.library.isAvailable(v)
                Toggle(isOn: Binding(get: { picked.contains(v.id) }, set: { if $0 { picked.insert(v.id) } else { picked.remove(v.id) } })) {
                    HStack { VideoTitle(v.title, shown: settings.showTitles).lineLimit(1).truncationMode(.middle); Spacer(minLength: 12); Text(there ? size(v.sizeOnDisk) : "Not connected").foregroundStyle(.secondary).monospacedDigit() }.contentShape(Rectangle())
                }.toggleStyle(.checkbox).disabled(!there)
            }
            .overlay { if shown.isEmpty { ContentUnavailableView(search.isEmpty ? "No Videos" : "Nothing Found", systemImage: "film") } }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            HStack {
                Button(!can.isEmpty && can.allSatisfy { picked.contains($0.id) } ? "Select None" : "Select All") { let all = Set(can.map(\.id)); if all.isSubset(of: picked) { picked.subtract(all) } else { picked.formUnion(all) } }.disabled(can.isEmpty)
                Text(chosen.isEmpty ? "" : "\(chosen.count) selected, \(size(chosen.reduce(0) { $0 + $1.sizeOnDisk }))").foregroundStyle(.secondary); Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Remove…", role: .destructive) { asking = true }.disabled(chosen.isEmpty || busy)
            }
        }
        .padding(20).frame(minWidth: 520, idealWidth: 600, minHeight: 380, idealHeight: 480)
        .confirmationDialog(chosen.count == 1 && !settings.showTitles ? "Remove this video?" : chosen.count == 1 ? "Remove “\(chosen[0].title)”?" : "Remove \(chosen.count) videos?", isPresented: $asking) {
            Button("Remove", role: .destructive) { remove(Set(chosen.map(\.id))) }; Button("Cancel", role: .cancel) {}
        } message: { Text("This can't be undone. The library's copy is removed for good, and from the backup the next time it runs. It doesn't go to the Trash. Your original files aren't touched.") }
    }
    private func remove(_ ids: Set<UUID>) {
        busy = true; error = nil; if let p = model.player, ids.contains(p.video.id) { model.closePlayer() }
        Task { do { try await model.library.delete(ids); model.selection.subtract(ids); picked.subtract(ids) } catch { self.error = error.localizedDescription }; busy = false }
    }
}
