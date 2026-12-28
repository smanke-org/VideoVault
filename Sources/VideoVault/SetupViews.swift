import SwiftUI
import UniformTypeIdentifiers
import VaultCore

struct Notice: View { let text: String?; var body: some View { if let text { Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) } } }

/// The one centered column every screen before the library uses.
struct Page<Content: View>: View {
    let symbol: String, title: String, text: String; @ViewBuilder var content: Content
    var body: some View {
        ScrollView { VStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(.tint).accessibilityHidden(true)
            Text(title).font(.title.bold()).multilineTextAlignment(.center)
            if !text.isEmpty { Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            content
        }.frame(maxWidth: 420).padding(32).frame(maxWidth: .infinity) }.defaultScrollAnchor(.center)
    }
}

/// Two password fields that say what's still wrong.
struct NewPasswordFields: View {
    @Binding var password: String; @Binding var again: String
    var note: String? { password.isEmpty ? nil : !Passwords.isStrongEnough(password) ? "Use at least \(Passwords.minimumLength) characters. A few unrelated words work well." : !again.isEmpty && again != password ? "The passwords don't match." : nil }
    static func ok(_ p: String, _ a: String) -> Bool { Passwords.isStrongEnough(p) && p == a }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SecureField("New password", text: $password); SecureField("New password again", text: $again)
            Text(note ?? "At least \(Passwords.minimumLength) characters.").font(.caption).foregroundStyle(.secondary)
        }.textFieldStyle(.roundedBorder)
    }
}

/// Shows the eight words, then asks for them back.
struct EmergencyWords: View {
    let words: [String]; let busy: Bool; let done: () -> Void
    @State private var typing = false
    @State private var typed = ""
    var body: some View {
        if !typing {
            Grid(alignment: .leading, horizontalSpacing: 32, verticalSpacing: 8) { ForEach(0..<4, id: \.self) { r in GridRow { ForEach([r, r + 4], id: \.self) { i in
                HStack { Text("\(i + 1)").foregroundStyle(.secondary).monospacedDigit(); Text(words[i]).font(.title3.weight(.medium)) } } } } }
                .padding(16).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
            Text("Write these down and keep them somewhere safe. They aren't saved and won't be shown again. If you print them, use a printer you trust: the page passes through the Mac's print queue.").font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack { Button("Print…") { printWords() }; Button("I've Written Them Down") { typing = true }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
        } else {
            TextField("Type the eight words, in order", text: $typed, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(2...3).autocorrectionDisabled()
            let match = Passwords.normalizeWords(typed) == words.joined(separator: " ")
            Text(match ? "That's right." : "Capitals and spacing don't matter.").font(.caption).foregroundStyle(.secondary)
            HStack { Button("Show the Words Again") { typing = false }.disabled(busy); Button("Continue", action: done).buttonStyle(.borderedProminent).disabled(!match || busy); if busy { ProgressView().controlSize(.small) } }
        }
    }
    private func printWords() {
        let text = "VideoVault emergency words\n\n" + words.enumerated().map { "\($0 + 1).  \($1)" }.joined(separator: "\n") + "\n\nThese open the video library if the password is lost. Keep this page somewhere safe."
        let v = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 600)); v.string = text; v.font = .systemFont(ofSize: 18)
        let op = NSPrintOperation(view: v); op.jobTitle = "VideoVault"; op.run()
    }
}

struct WelcomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var mode: Mode = .start
    enum Mode { case start, create, open }
    var moved: Bool
    var body: some View {
        switch mode {
        case .start:
            Page(symbol: moved ? "arrow.left.arrow.right" : "lock.rectangle.stack", title: moved ? "Your Library Is on Another Mac" : "Welcome to VideoVault",
                 text: moved ? "Another Mac opened this library and holds it now, so this Mac has stopped using it." : "An encrypted library for your videos. Only this app can open it, and only after you unlock it.") {
                if moved { Button("Use the Library on This Mac Again…") { mode = .open }.buttonStyle(.borderedProminent); Button("Create a New Library…") { mode = .create } }
                else { Button("Create a Library") { mode = .create }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction); Button("Open an Existing Library…") { mode = .open } }
                Button("Play from Another Mac…") { AppSettings.shared.playsFromMac = true }
            }.controlSize(.large)
        case .create: CreateView { mode = .start }
        case .open: OpenView { mode = .start }
        }
    }
}

struct CreateView: View {
    @EnvironmentObject var model: AppModel; let back: () -> Void
    @State private var step = 0
    @State private var password = ""
    @State private var again = ""
    @State private var words = Passwords.newEmergencyWords()
    @State private var folder: URL?
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        switch step {
        case 0: Page(symbol: "key", title: "Choose a Password", text: "You'll use it to open the library, on this Mac or another one.") {
            NewPasswordFields(password: $password, again: $again)
            HStack { Button("Back", action: back); Button("Continue") { step = 1 }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!NewPasswordFields.ok(password, again)) } }
        case 1: Page(symbol: "lifepreserver", title: "Emergency Words", text: "If you ever lose your password, these eight words are the only other way in.") { EmergencyWords(words: words, busy: false) { step = 2 } }
        default: Page(symbol: "externaldrive", title: "Where to Keep the Videos", text: "Choose a folder on this Mac, an external drive, or a network drive. VideoVault makes its own folder inside. You can add more places later.") {
            if let folder { Label(folder.path(percentEncoded: false), systemImage: "folder").lineLimit(2).truncationMode(.middle) }
            Notice(text: error)
            HStack { Button(folder == nil ? "Choose Folder…" : "Change…") { if let u = AppModel.chooseFolder("Choose where to keep the encrypted videos.") { folder = u; error = nil } }.disabled(busy)
                Button("Create Library") { create() }.buttonStyle(.borderedProminent).disabled(folder == nil || busy); if busy { ProgressView().controlSize(.small) } } }
        }
    }
    private func create() { guard let folder else { return }; busy = true; error = nil
        Task { do { try await model.library.create(password: password, emergency: words, firstLocation: folder) } catch { self.error = error.localizedDescription }; busy = false } }
}

struct OpenView: View {
    @EnvironmentObject var model: AppModel; let back: () -> Void
    @State private var folder: URL?
    @State private var secret = ""
    @State private var emergency = false
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        Page(symbol: "externaldrive.badge.checkmark", title: "Open an Existing Library", text: "Choose one of the library's storage folders. This Mac will hold the library from now on, and the other Mac will stop using it.") {
            Button(folder == nil ? "Choose Folder…" : "Change Folder…") { choose() }.disabled(busy)
            if let folder { Label(folder.path(percentEncoded: false), systemImage: "folder").lineLimit(2).truncationMode(.middle)
                if emergency { TextField("Emergency words", text: $secret, axis: .vertical).lineLimit(2...3).textFieldStyle(.roundedBorder).autocorrectionDisabled() } else { SecureField("Password", text: $secret).textFieldStyle(.roundedBorder).onSubmit(open) }
                Toggle("Use the emergency words instead", isOn: $emergency).onChange(of: emergency) { secret = "" } }
            Notice(text: error)
            HStack { Button("Back", action: back).disabled(busy); Button("Open") { open() }.buttonStyle(.borderedProminent).disabled(folder == nil || secret.isEmpty || busy); if busy { ProgressView().controlSize(.small) } }
        }
    }
    private func choose() { guard let u = AppModel.chooseFolder("Choose the VideoVault folder, or the folder that contains it.", create: false) else { return }; if Library.holdsLibrary(u) != nil { folder = u; error = nil } else { folder = nil; error = VaultError.notALibrary.localizedDescription } }
    private func open() { guard let folder, !secret.isEmpty, !busy else { return }; busy = true; error = nil
        Task { do { try await model.library.takeOver(from: folder, secret: secret, emergency: emergency); secret = "" } catch { self.error = error.localizedDescription }; busy = false } }
}

struct LockedView: View {
    @EnvironmentObject var model: AppModel
    @State private var password = ""
    @State private var words = ""
    @State private var emergency = false
    @State private var error: String?
    @State private var busy = false
    @State private var repairing = false
    @FocusState private var focused: Bool
    var body: some View {
        if repairing { OpenView { repairing = false } } else {
            Page(symbol: "lock.fill", title: "VideoVault Is Locked", text: model.isCovered ? "The import continues behind the lock." : emergency ? "Enter your eight emergency words. You'll then choose a new password and get new words." : "") {
                if emergency && model.canUseEmergency {
                    TextField("Emergency words", text: $words, axis: .vertical).lineLimit(2...3).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    HStack { Button("Back") { emergency = false; error = nil; words = "" }.disabled(busy); Button("Unlock") { go { try await model.library.unlock(emergency: words); words = "" } }.buttonStyle(.borderedProminent).disabled(words.isEmpty || busy) }
                } else {
                    SecureField("Password", text: $password).textFieldStyle(.roundedBorder).focused($focused).onSubmit(unlock).disabled(busy)
                    HStack { if model.library.hasTouchID { Button { touch() } label: { Label("Touch ID", systemImage: "touchid") }.disabled(busy) }; Button("Unlock", action: unlock).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(password.isEmpty || busy) }
                    if model.canUseEmergency { Button("Use Emergency Words…") { emergency = true; error = nil; password = "" }.buttonStyle(.link).disabled(busy) }
                }
                if busy { ProgressView().controlSize(.small) }
                Notice(text: error)
                if error?.contains("damaged") == true { Button("Restore from a Storage Folder…") { repairing = true } }
            }.onAppear { focused = true }
        }
    }
    private func unlock() { guard !password.isEmpty, !busy else { return }; go { let p = password; password = ""; try await model.unlock(password: p) } }
    private func touch() { go { try await model.unlockWithTouchID() } }
    private func go(_ f: @escaping () async throws -> Void) { busy = true; error = nil; Task { do { try await f() } catch { self.error = error.localizedDescription }; busy = false; focused = true } }
}

struct AfterEmergencyView: View {
    @EnvironmentObject var model: AppModel
    @State private var password = ""
    @State private var again = ""
    @State private var words = Passwords.newEmergencyWords()
    @State private var step = 0
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        if step == 0 { Page(symbol: "key", title: "Choose a New Password", text: "The words you used stop working once this is done. Touch ID needs turning on again afterward.") { NewPasswordFields(password: $password, again: $again)
            HStack { Button("Cancel") { model.lock() }; Button("Continue") { step = 1 }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!NewPasswordFields.ok(password, again)) } } }
        else { Page(symbol: "lifepreserver", title: "New Emergency Words", text: "These replace the ones you just used.") { EmergencyWords(words: words, busy: busy) { busy = true; Task { do { try await model.library.finishEmergency(password: password, words: words) } catch { self.error = error.localizedDescription }; busy = false } }; Notice(text: error) } }
    }
}
