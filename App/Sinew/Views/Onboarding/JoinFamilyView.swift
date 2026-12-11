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
    @State private var error: String?

    var body: some View {
        Form {
            if let invite = invite ?? prefilled {
                Section {
                    Label("Invitation found", systemImage: "checkmark.seal.fill").foregroundStyle(Palette.sageInk)
                    Text(invite.role == .contributor ? "You'll be able to view and suggest additions." : "You'll be able to view the family record.")
                        .font(.subheadline).foregroundStyle(Palette.muted)
                }
                Section {
                    TextField("Your name", text: $name).textContentType(.name)
                } header: { Text("How the keeper will see you") }
                footer: { Text("Your name is sealed before it leaves this iPhone.") }
            } else {
                Section {
                    Button { scanning = true } label: { Label("Scan the keeper's code", systemImage: "qrcode.viewfinder") }
                } footer: {
                    Text("Ask the family keeper to open Invite a relative on their iPhone, then scan the code they show you.")
                }
            }
            if !SyncEngine.isAvailable {
                Text("Family sharing isn't switched on in this test build yet.").foregroundStyle(Palette.rosewood)
            }
            if let error = error ?? sync.lastError { Text(error).foregroundStyle(Palette.rosewood) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Join a family")
        .safeAreaInset(edge: .bottom) {
            if invite ?? prefilled != nil {
                Button(sync.isSyncing ? "Sending…" : "Ask to join") { Task { await join() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || sync.isSyncing || !SyncEngine.isAvailable)
                    .padding()
            }
        }
        .sheet(isPresented: $scanning) {
            QRScannerView { code in
                scanning = false
                if let url = URL(string: code), let i = Invite(url: url) { invite = i } else { error = "That code isn't a Sinew invitation." }
            }
            .ignoresSafeArea()
        }
    }

    private func join() async {
        guard let invite = invite ?? prefilled else { return }
        if app.vault == nil { _ = try? app.createVault() }
        await sync.requestJoin(invite, name: name.trimmingCharacters(in: .whitespaces))
        if sync.lastError == nil { app.pendingInvite = nil; app.objectWillChange.send() }
    }
}

/// Shown on a relative's phone until the keeper adds them.
struct JoinWaitingView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            ProgressView().tint(Palette.mulberry)
            Text("Waiting for the keeper").font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
            Text("The keeper's iPhone shows your name. Once they tap Add, the family record appears here.")
                .multilineTextAlignment(.center).foregroundStyle(Palette.muted)
            if let code = sync.safetyCode() {
                Text("Their screen should show \(code)").font(.headline).foregroundStyle(Palette.plumNoir)
            }
            if let e = sync.lastError { Text(e).foregroundStyle(Palette.rosewood).multilineTextAlignment(.center) }
            Button("Check now") { Task { await app.refreshSharing() } }.buttonStyle(SecondaryButtonStyle()).padding(.horizontal, 60)
            Button("Cancel and start over", role: .destructive) { app.eraseAll() }.font(.subheadline)
            Spacer()
        }
        .padding(24)
        .task {
            while !Task.isCancelled && app.isWaitingToJoin {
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

    var body: some View {
        Form {
            Section {
                Button { importing = true } label: {
                    Label(file == nil ? "Choose the backup file" : "Backup file chosen", systemImage: file == nil ? "doc" : "checkmark.circle.fill")
                }
            }
            Section {
                TextField("52 letters and numbers", text: $code, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
            } header: { Text("Recovery code") }
            if let error { Text(error).foregroundStyle(Palette.rosewood) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Restore")
        .safeAreaInset(edge: .bottom) {
            Button(working ? "Restoring…" : "Restore") { Task { await restore() } }
                .buttonStyle(PrimaryButtonStyle()).disabled(file == nil || code.count < 52 || working).padding()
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
            // A keeper on a new phone takes back the family with the recovery key.
            if app.isKeeper && app.link != nil && SyncEngine.isAvailable { await sync.reclaimKeeper() }
            app.objectWillChange.send()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
