import SwiftUI

/// Apps can't use the cameras on an Apple Vision Pro, and no other camera can see what it shows, so the Mac's code is typed.
struct TypeCode: View {
    @EnvironmentObject var model: PhoneModel
    @State private var code = ""
    private func pair() { if TypedCode.read(code) != nil { let c = code; code = ""; model.typed(c) } }
    var body: some View {
        Section {
            TextField("XXXX-XXXX-XXXX", text: $code).font(.title2.monospaced()).textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.go).onSubmit(pair)
            Button("Pair", systemImage: "link", action: pair).disabled(TypedCode.read(code) == nil || model.busy != nil)
        } header: { Text("Pair with your Mac") } footer: { Text("On the Mac, open VideoVault, then Settings › Devices, and click Pair a Device. Or use a device that's already paired: choose Devices › Add a Device there. Type the code shown with the square one. Both have to be on the same network.") }
    }
}
