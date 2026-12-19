import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// A relative scans the keeper's code in person, gives their name, and waits to be added.
struct JoinFamilyView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    let prefilled: Invite?
    @State private var invite: Invite?
    @State private var name = ""
    @State private var scanning = false
    @State private var cameraDenied = false
    @State private var error: String?

    private var hostPhrase: String {
        let found = (invite ?? prefilled)?.hostName
        return (found?.isEmpty == false) ? found! : "the person who invited you"
    }

    var body: some View {
        Form {
            if let invite = invite ?? prefilled {
                Section {
                    Label("Invitation found", systemImage: "checkmark.seal.fill").foregroundStyle(Palette.sageInk)
                    Text(invite.role == .contributor ? "You'll be able to view and suggest additions." : "You'll be able to view the family record.")
                        .font(.subheadline).foregroundStyle(Palette.muted)
                    if invite.remote {
                        Text("After you ask to join, stay on the next screen and read \(hostPhrase) the 6 numbers.")
                            .font(.subheadline).foregroundStyle(Palette.muted)
                    }
                }
                Section {
                    TextField("Your name", text: $name).textContentType(.name)
                } header: { Text("How the family will see you") }
                footer: { Text(hostPhrase == "the person who invited you" ? "Only the family organizer can read this." : "Only \(hostPhrase) can read this.") }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Paste the invitation message")
                            .font(.headline).foregroundStyle(Palette.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Press and hold the message in Messages, tap Copy, then come back here and tap Paste.")
                            .font(.subheadline).foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        PasteButton(payloadType: String.self) { strings in
                            Task { @MainActor in
                                if let i = strings.lazy.compactMap({ Invite(pasted: $0) }).first { invite = i; error = nil; cameraDenied = false }
                                else { error = "That isn't a Sinew invitation. Copy the whole message and try again." }
                            }
                        }
                        .labelStyle(.titleAndIcon)
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.mulberry)
                        .controlSize(.large)
                    }
                    Button("Scan a code on their iPhone") { startScan() }
                        .font(.subheadline)
                        .frame(minHeight: 44)
                } footer: {
                    Text("Paste the message they texted you, or scan the code on their iPhone.")
                }
                if cameraDenied {
                    Section {
                        Text("Sinew can't use the camera. Allow it in Settings, or paste the invitation message instead.")
                            .foregroundStyle(Palette.error)
                        Button("Open Settings") { openSettings() }
                    }
                }
            }
            if !SyncEngine.isAvailable {
                Text("Joining a family isn't available in this version. Everything stays on this iPhone.").foregroundStyle(Palette.muted)
            }
            if let error = error ?? sync.lastError { Text(error).foregroundStyle(Palette.error) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("I have an invitation")
        .safeAreaInset(edge: .bottom) {
            if invite ?? prefilled != nil {
                Button(sync.isSyncing ? "Sending…" : "Ask to join") { Task { await join() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || sync.isSyncing || !SyncEngine.isAvailable)
                    .padding()
            }
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                QRScannerView { code in
                    scanning = false
                    if let url = URL(string: code), let i = Invite(url: url) { invite = i; cameraDenied = false }
                    else { error = "That code isn't a Sinew invitation." }
                } onUnavailable: {
                    scanning = false
                    cameraDenied = true
                }
                .ignoresSafeArea()
                .navigationTitle("Scan their code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { scanning = false } } }
            }
        }
    }

    private func startScan() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            cameraDenied = true
            error = nil
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { allowed in
                Task { @MainActor in
                    if allowed { scanning = true } else { cameraDenied = true }
                }
            }
        default:
            scanning = true
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func join() async {
        guard let invite = invite ?? prefilled else { return }
        if app.vault == nil { _ = try? app.createVault() }
        let failure = await sync.requestJoin(invite, name: name.trimmingCharacters(in: .whitespaces))
        if failure == nil { app.pendingInvite = nil; app.objectWillChange.send() }
    }
}

/// Shown on a relative's phone until the keeper adds them.
struct JoinWaitingView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @State private var confirmCancel = false

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            ProgressView().tint(Palette.mulberryInk)
            if let attempt = sync.joining {
                // Joined by link: read the code aloud. The other person types it (change 40, J3).
                if !attempt.failed.isEmpty {
                    Text("Read these 6 numbers to \(app.approverPhrase)")
                        .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                        .multilineTextAlignment(.center)
                    Text(attempt.failed).foregroundStyle(Palette.error).multilineTextAlignment(.center)
                } else if let code = sync.joinCode {
                    Text("Read these 6 numbers to \(app.approverPhrase)")
                        .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                        .multilineTextAlignment(.center)
                    Text("Stay on this screen. Once they add you, the family record appears here.")
                        .multilineTextAlignment(.center).foregroundStyle(Palette.muted)
                    Text(code).font(.system(size: 44, weight: .semibold, design: .monospaced)).foregroundStyle(Palette.plumNoir)
                        .accessibilityLabel("The 6 numbers. \(code.filter(\.isNumber).map { String($0) }.joined(separator: " "))")
                } else {
                    Text("Stay on this screen")
                        .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                        .multilineTextAlignment(.center)
                    Text("The 6 numbers will appear here in a moment.")
                        .foregroundStyle(Palette.muted).multilineTextAlignment(.center)
                }
            } else if let code = sync.safetyCode() {
                Text("Show this number to \(app.approverPhrase)")
                    .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                    .multilineTextAlignment(.center)
                Text(code).font(.system(size: 44, weight: .semibold, design: .monospaced)).foregroundStyle(Palette.plumNoir)
                    .accessibilityLabel("The number. \(code.filter(\.isNumber).map { String($0) }.joined(separator: " "))")
                Text("Their screen should match.")
                    .multilineTextAlignment(.center).foregroundStyle(Palette.muted)
            } else {
                Text("Stay on this screen")
                    .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                    .multilineTextAlignment(.center)
                Text("Once they add you, the family record appears here.")
                    .multilineTextAlignment(.center).foregroundStyle(Palette.muted)
            }
            if let e = sync.lastError { Text(e).foregroundStyle(Palette.error).multilineTextAlignment(.center) }
            Spacer()
            Button("Stop waiting") { confirmCancel = true }
                .font(.subheadline).foregroundStyle(Palette.muted)
                .frame(minHeight: 44)
        }
        .padding(24)
        .confirmationDialog("Stop waiting to join?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Stop waiting", role: .destructive) { app.eraseAll() }
            Button("Keep waiting", role: .cancel) {}
        } message: { Text("You can ask \(app.approverPhrase) for a new invitation later.") }
        .task {
            while !Task.isCancelled && app.isWaitingToJoin {
                if sync.joining != nil { await sync.advanceRemoteJoin() }
                await app.refreshSharing()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

/// Opens an encrypted backup with the recovery code. Used on a new iPhone.
struct RestoreView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @State private var importing = false
    @State private var file: Data?
    @State private var code = ""
    @State private var error: String?
    @State private var working = false
    @State private var scanning = false
    /// The code as it came from a scan; once edited, the label goes back to "Scan".
    @State private var scannedCode: String?
    private var scanned: Bool { scannedCode != nil && scannedCode == code }

    var body: some View {
        Form {
            Section {
                Button { importing = true } label: {
                    Label(file == nil ? "Choose the backup file" : "Backup file chosen", systemImage: file == nil ? "doc" : "checkmark.circle.fill")
                }
            }
            Section {
                Button {
                    // With the camera refused, say how to allow it rather than showing a black screen.
                    if AVCaptureDevice.authorizationStatus(for: .video) == .denied || AVCaptureDevice.authorizationStatus(for: .video) == .restricted {
                        error = "Sinew can't use the camera. Allow it in Settings > Sinew > Camera, or type the code."
                    } else { scanning = true }
                } label: {
                    Label(scanned ? "Code filled in from the sheet" : "Scan the recovery sheet",
                          systemImage: scanned ? "checkmark.circle.fill" : "qrcode.viewfinder")
                }
                TextField("Or type or paste your recovery code", text: $code, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                // The system paste button: no permission prompt, and one tap.
                PasteButton(payloadType: String.self) { strings in if let s = strings.first { code = s } }
                    .labelStyle(.titleAndIcon)
            } header: { Text("Recovery code") } footer: { Text("It's on the recovery sheet you printed or saved. Spaces and letter case don't matter.") }
            if let error { Text(error).foregroundStyle(Palette.error) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Restore")
        .safeAreaInset(edge: .bottom) {
            Button(working ? "Restoring…" : "Restore") { Task { await restore() } }
                .buttonStyle(PrimaryButtonStyle()).disabled(file == nil || code.count < 52 || working).padding()
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                QRScannerView { text in
                    // Only a Sinew recovery sheet fills the code; anything else is ignored. The code stays on this iPhone.
                    if let found = RecoveryKit.code(fromScan: text) { code = found; scannedCode = found; error = nil }
                    else { error = "That QR code isn't a Sinew recovery sheet." }
                    scanning = false
                }
                .ignoresSafeArea()
                .navigationTitle("Scan the recovery sheet")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { scanning = false } } }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            file = try? Data(contentsOf: url)
        }
    }

    private func restore() async {
        guard let file, let seed = RecoveryCode.decode(code) else { error = "That recovery code isn't complete. Check each group of four."; return }
        working = true
        defer { working = false }
        let vault = VaultKeys(seed: seed)
        do {
            let contents = try BackupService.open(file, vault: vault)
            try app.adopt(vault)
            try BackupService.restore(contents, into: app.store)
            // Taking back a shared family is offered on the Members screen, with what it does to the old iPhone (CR-17).
            app.objectWillChange.send()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
