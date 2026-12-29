import SwiftUI

/// Apps can't use the cameras on an Apple Vision Pro, and no other camera can see what it shows, so it pairs by comparing a number, or with a typed code.
struct TypeCode: View {
    @EnvironmentObject var model: PhoneModel
    @State private var code = ""
    private func pair() { if TypedCode.read(code) != nil { let c = code; code = ""; model.typed(c) } }
    var body: some View {
        Section {
            TextField("XXXX-XXXX-XXXX", text: $code).font(.title2.monospaced()).textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.go).onSubmit(pair)
            Button("Pair", systemImage: "link", action: pair).disabled(TypedCode.read(code) == nil || model.busy != nil)
        } header: { Text("Or type a code") } footer: { Text("On the Mac, open VideoVault, then Settings › Devices, and click Pair a Device. Or use a device that's already paired: choose Devices › Add a Device there. Type the code shown with the square one. Both have to be on the same network.") }
    }
}

/// Added by a paired iPhone or iPad nearby, without any code.
struct Joining: View {
    @EnvironmentObject var model: PhoneModel
    var body: some View {
        Section {
            if let n = model.number {
                Text(n).font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit()).frame(maxWidth: .infinity).padding(.vertical, 8)
                if model.matches { HStack(spacing: 12) { ProgressView(); Text("Now choose Add on your iPhone or iPad.") } }
                else { HStack(spacing: 16) { Button("It's Different") { model.answerNumber(false) }.buttonStyle(.bordered); Button("Same Number") { model.answerNumber(true) }.buttonStyle(.borderedProminent) }.frame(maxWidth: .infinity) }
            } else { HStack(spacing: 12) { ProgressView(); Text("Waiting for your iPhone or iPad…") } }
        } header: { Text("Add this Apple Vision Pro") } footer: { Text(model.number == nil ? "Open VideoVault and your library on an iPhone or iPad that's already paired. It offers to add this Apple Vision Pro: choose Continue there. Both have to be on the same network." : "Does your iPhone or iPad show this same number?") }
    }
}
