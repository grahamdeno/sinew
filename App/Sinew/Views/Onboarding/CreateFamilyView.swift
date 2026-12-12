import SwiftUI

/// Starts a family record with just a name. The family name and the two sides get sensible defaults that can be
/// changed in Settings; the recovery code comes later, after the first relatives are in the tree.
struct CreateFamilyView: View {
    @EnvironmentObject private var app: AppState
    @State private var givenName = ""
    @State private var surname = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("First name", text: $givenName).textContentType(.givenName).focused($focused)
                TextField("Last name", text: $surname).textContentType(.familyName)
            } header: { Text("What's your name?") } footer: {
                Text("You're the centre of your tree. Next you'll add the people around you.")
            }
            if let error { Text(error).foregroundStyle(Palette.rosewood) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Start your record")
        .safeAreaInset(edge: .bottom) {
            Button("Continue") { create() }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(givenName.trimmingCharacters(in: .whitespaces).isEmpty)
                .padding()
        }
        .onAppear { focused = true }
    }

    private func create() {
        do {
            _ = try app.createVault()
            let first = givenName.trimmingCharacters(in: .whitespaces), last = surname.trimmingCharacters(in: .whitespaces)
            app.startFamily(familyName: "The \(last.isEmpty ? first : last) family", myGivenName: first, myFamilyName: last,
                            sideA: "Mom's side", sideB: "Dad's side")
        } catch { self.error = "Couldn't create your keys on this iPhone. Try again." }
    }
}

extension VaultKeys: Hashable, Identifiable {
    var id: Data { seed }
    static func == (a: VaultKeys, b: VaultKeys) -> Bool { a.seed == b.seed }
    func hash(into h: inout Hasher) { h.combine(seed) }
}

/// Shows the recovery code once. It is the only way to open a backup on a new phone.
struct RecoveryCodeView: View {
    let code: String
    let onDone: () -> Void
    @State private var confirmed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Your recovery code").font(Typeface.serif(30, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                Text("Print it, save it to Files, or write it down, and keep it somewhere safe, like with your will. It opens your encrypted backup on a new iPhone and lets your heirs take over. Nobody, including us, can recover it for you.")
                    .foregroundStyle(Palette.ink)
                Text(code)
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Palette.nightPlum)
                    .textSelection(.enabled)
                    .cardStyle(padding: 18)
                    .accessibilityLabel("Recovery code: \(code.map { String($0) }.joined(separator: " "))")
                ShareLink(item: "Sinew recovery code: \(code)") {
                    Label("Print or save a copy", systemImage: "printer").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(SecondaryButtonStyle())
                Toggle("I've saved it somewhere safe", isOn: $confirmed).tint(Palette.mulberry)
                Button("Finish", action: onDone).buttonStyle(PrimaryButtonStyle()).disabled(!confirmed)
            }
            .padding(24)
        }
        .screenBackground()
        .navigationBarBackButtonHidden()
    }
}
