import SwiftUI

/// Starts a family record with just a name. The family name and the two sides get sensible defaults that can be
/// changed in Settings; the recovery code comes later, after the first relatives are in the tree.
struct CreateFamilyView: View {
    @EnvironmentObject private var app: AppState
    @State private var givenName = ""
    @State private var surname = ""
    @State private var sideA = "Mom's side"
    @State private var sideB = "Dad's side"
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("First name", text: $givenName).textContentType(.givenName).focused($focused)
                TextField("Last name", text: $surname).textContentType(.familyName)
            } header: { Text("What's your name?") } footer: {
                Text("You're the center of your tree. Next you'll add the people around you.")
            }
            Section {
                TextField("One side of the family", text: $sideA)
                TextField("The other side", text: $sideB)
            } header: { Text("The two sides") } footer: {
                Text("These start as Mom's side and Dad's side. Change them if those words don't fit, such as a parent's family. You can rename them anytime in Settings.")
            }
            if let error { Text(error).foregroundStyle(Palette.error) }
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
            let one = sideA.trimmingCharacters(in: .whitespacesAndNewlines)
            let other = sideB.trimmingCharacters(in: .whitespacesAndNewlines)
            app.startFamily(familyName: "The \(last.isEmpty ? first : last) family", myGivenName: first, myFamilyName: last,
                            sideA: one.isEmpty ? "Mom's side" : one, sideB: other.isEmpty ? "Dad's side" : other)
        } catch { self.error = "Couldn't finish setting up this iPhone. Try again." }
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
    /// Set during the invitation steps, for example "Step 2 of 3".
    var stepLabel: String? = nil
    let onDone: () -> Void

    @State private var kitURL: URL?
    @State private var kitFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let stepLabel {
                    Text(stepLabel).font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                }
                Text(stepLabel == nil ? "Your recovery code" : "Save your recovery code")
                    .font(Typeface.serif(30, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                Text("Write it down, or print or save a copy, and keep it with your important papers. It is how your family keeps this record if you can't. Sinew cannot look the code up for you, so the copy you keep is the one that matters.")
                Text("Opening this family record on a new iPhone takes both this code and a backup file. The code alone cannot bring the family back. Make the backup from Settings, under Keep it safe.")
                    .foregroundStyle(Palette.ink)
                    .foregroundStyle(Palette.ink)
                Text(code)
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .cardStyle(padding: 18)
                    .accessibilityLabel("Recovery code: \(code.map { String($0) }.joined(separator: " "))")
                // A one-page sheet with the code in words and as a QR code, so a restore is one scan.
                Button {
                    kitURL = RecoveryKit.makeFile(code: code)
                    kitFailed = kitURL == nil
                } label: {
                    Label("Print or save a copy", systemImage: "printer").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(SecondaryButtonStyle())
                // One deliberate decision, in words, instead of a switch plus a Finish button.
                Button("I've saved it somewhere safe", action: onDone).buttonStyle(PrimaryButtonStyle())
            }
            .padding(24)
        }
        .screenBackground()
        .navigationBarBackButtonHidden()
        .onAppear { RecoveryKit.remove(RecoveryKit.fileURL) }
        .alert("The recovery sheet couldn't be made", isPresented: $kitFailed) {} message: {
            Text("Write the code down instead, exactly as shown.")
        }
        .sheet(item: Binding(get: { kitURL.map(KitBox.init) }, set: { if $0 == nil { RecoveryKit.remove(kitURL); kitURL = nil } })) { box in
            ShareSheet(items: [box.url])
        }
    }
}

private struct KitBox: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// The printable recovery sheet: the code in groups of four and the same code as a QR code. It is made on this
/// iPhone, shared only where the person sends it, and the temporary file is removed when the share sheet closes.
enum RecoveryKit {
    /// What the QR code holds. The restore screen accepts only this form.
    static let prefix = "SINEW-RECOVERY:"

    static func qrText(code: String) -> String {
        prefix + code.filter { !$0.isWhitespace }.uppercased()
    }

    /// The code from a scanned QR, or nil if it isn't a complete, valid Sinew recovery code.
    static func code(fromScan text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard t.count <= 120, t.hasPrefix(prefix) else { return nil }
        let code = String(t.dropFirst(prefix.count))
        return RecoveryCode.decode(code) != nil ? code : nil
    }

    static var fileURL: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Sinew recovery sheet.pdf") }

    static func makeFile(code: String) -> URL? {
        remove(fileURL) // a copy left behind if the app was closed while sharing
        guard RecoveryCode.decode(code) != nil else { return nil }
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            ctx.beginPage()
            func draw(_ text: String, _ font: UIFont, y: CGFloat) -> CGFloat {
                let style = NSMutableParagraphStyle(); style.alignment = .center
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black, .paragraphStyle: style]
                let rect = CGRect(x: 60, y: y, width: page.width - 120, height: 400)
                let h = (text as NSString).boundingRect(with: rect.size, options: .usesLineFragmentOrigin, attributes: attrs, context: nil).height
                (text as NSString).draw(with: rect, options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
                return y + ceil(h) + 14
            }
            var y = draw("Sinew recovery sheet", .systemFont(ofSize: 26, weight: .semibold), y: 60)
            y = draw("Keep this with your important papers. It opens your family record's backup on a new iPhone, and anyone holding it can open that backup. Don't send it by message or email.", .systemFont(ofSize: 13), y: y)
            if let qr = QRCodeView.make(qrText(code: code), correction: "Q") {
                qr.draw(in: CGRect(x: (page.width - 220) / 2, y: y + 6, width: 220, height: 220))
                y += 236
                y = draw("Scan this only inside Sinew, on the Restore screen. Don't scan it with the Camera or another app.", .systemFont(ofSize: 11, weight: .semibold), y: y)
            }
            y = draw(code, .monospacedSystemFont(ofSize: 18, weight: .semibold), y: y)
            _ = draw("To restore: open Sinew, tap Restore from a backup, choose your backup file, then tap Scan the recovery sheet, or type the code.", .systemFont(ofSize: 12), y: y + 6)
        }
        let url = fileURL
        do { try data.write(to: url, options: [.atomic, .completeFileProtection]) } catch { return nil }
        return url
    }

    static func remove(_ url: URL?) {
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}
