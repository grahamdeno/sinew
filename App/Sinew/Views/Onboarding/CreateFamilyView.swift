import SwiftUI

/// Names the family and its two sides, then shows the recovery code.
struct CreateFamilyView: View {
    @EnvironmentObject private var app: AppState
    @State private var familyName = ""
    @State private var givenName = ""
    @State private var surname = ""
    @State private var sideA = "Mom's side"
    @State private var sideB = "Dad's side"
    @State private var vault: VaultKeys?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("Family name, for example The Harper Family", text: $familyName)
                TextField("Your first name", text: $givenName).textContentType(.givenName)
                TextField("Your last name", text: $surname).textContentType(.familyName)
            } header: { Text("Your family") }
            Section {
                TextField("First side", text: $sideA)
                TextField("Second side", text: $sideB)
            } header: {
                Text("The two sides")
            } footer: {
                Text("Each side has its own key. Relatives see only the sides you share with them, so your brother can see your parents' family without seeing your partner's. Name them from your children's point of view, or any way that suits you.")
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
        .navigationDestination(item: $vault) { v in
            RecoveryCodeView(code: v.recoveryCode) {
                app.startFamily(familyName: familyName.isEmpty ? "\(surname.isEmpty ? givenName : surname) family" : familyName,
                                myGivenName: givenName, myFamilyName: surname,
                                sideA: sideA.isEmpty ? "Mom's side" : sideA, sideB: sideB.isEmpty ? "Dad's side" : sideB)
            }
        }
    }

    private func create() {
        do { vault = try app.createVault() } catch { self.error = "Couldn't create your keys on this iPhone. Try again." }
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
                Text("Write this down and keep it somewhere safe, like with your will. It opens your encrypted backup on a new iPhone and lets your heirs take over. Nobody, including us, can recover it for you.")
                    .foregroundStyle(Palette.ink)
                Text(code)
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Palette.nightPlum)
                    .textSelection(.enabled)
                    .cardStyle(padding: 18)
                    .accessibilityLabel("Recovery code: \(code.map { String($0) }.joined(separator: " "))")
                Toggle("I've written it down", isOn: $confirmed).tint(Palette.mulberry)
                Button("Finish", action: onDone).buttonStyle(PrimaryButtonStyle()).disabled(!confirmed)
            }
            .padding(24)
        }
        .screenBackground()
        .navigationBarBackButtonHidden()
    }
}
