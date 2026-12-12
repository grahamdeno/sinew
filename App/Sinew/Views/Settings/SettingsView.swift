import SwiftData
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var lock: LockManager
    @EnvironmentObject private var sync: SyncEngine
    @State private var familyName = ""
    @State private var exportURL: URL?
    @State private var confirmExport = false
    @State private var savingCode = false
    @State private var backupAfterCode = false
    @State private var confirmErase = false
    @State private var loaded = false

    var body: some View {
        Form {
            if app.isKeeper {
                Section("Family") {
                    TextField("Family name", text: $familyName)
                    Button("Save family name") {
                        Task { _ = await app.commit(.settings(SettingsData(familyName: familyName))) }
                    }
                    NavigationLink("Family lines (\(app.lines.count))") { FamilyLinesView() }
                }
                Section { NavigationLink("Family sharing") { MembersView() } }
            } else if let link = app.link {
                Section("Family sharing") {
                    LabeledContent("Your access", value: link.role.label)
                    if let last = link.lastSync { LabeledContent("Last updated", value: last.formatted(date: .abbreviated, time: .shortened)) }
                    Button("Update now") { Task { await app.refreshSharing() } }
                }
            }
            Section {
                Toggle("Lock with \(lock.biometryName)", isOn: $lock.lockEnabled).tint(Palette.mulberry)
            } footer: { Text("Sinew locks whenever you leave it.") }
            Section {
                NavigationLink("Pass it down") { PassDownView() }
                if app.isKeeper {
                    NavigationLink(app.recoveryCodeSaved ? "Show recovery code" : "Save your recovery code") {
                        RecoveryCodeView(code: app.vault?.recoveryCode ?? "") { app.recoveryCodeSaved = true }
                    }
                }
                Button("Save an encrypted backup") {
                    // The backup opens only with the recovery code, so it is saved first.
                    if app.isKeeper && !app.recoveryCodeSaved { savingCode = true } else { confirmExport = true }
                }
            } header: { Text("Keep it safe") } footer: {
                Text("The backup opens only with your recovery code. Keep a copy somewhere other than this iPhone, such as Files or a USB drive.")
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                Text("Sinew keeps family-reported history. It isn't a medical record and doesn't give medical advice.")
                    .font(.footnote).foregroundStyle(Palette.muted)
            }
            Section {
                Button(app.isKeeper ? "Erase everything on this iPhone" : "Leave this family", role: .destructive) { confirmErase = true }
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Settings")
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let s = app.settingsData
            familyName = s.familyName
        }
        .sheet(isPresented: $savingCode, onDismiss: {
            // Ask about the backup only once the code sheet has gone, so the question isn't lost.
            if backupAfterCode { backupAfterCode = false; confirmExport = true }
        }) {
            NavigationStack {
                RecoveryCodeView(code: app.vault?.recoveryCode ?? "") {
                    app.recoveryCodeSaved = true; backupAfterCode = true; savingCode = false
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { savingCode = false } } }
            }
        }
        .alert("Save an encrypted backup?", isPresented: $confirmExport) {
            Button("Save") { makeBackup() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The file stays encrypted. Only your recovery code opens it.") }
        .confirmationDialog(app.isKeeper ? "Erase everything?" : "Leave this family?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button(app.isKeeper ? "Erase" : "Leave", role: .destructive) { app.eraseAll() }
        } message: {
            Text(app.isKeeper ? "Your record and keys are removed from this iPhone. Without a backup and your recovery code, it can't be recovered."
                              : "Your copy of the family record is removed from this iPhone.")
        }
        .sheet(item: Binding(get: { exportURL.map(ShareBox.init) }, set: { if $0 == nil { cleanUp() } })) { box in
            ShareSheet(items: [box.url])
        }
    }

    private func makeBackup() {
        guard let vault = app.vault, let data = try? BackupService.make(store: app.store, vault: vault) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(BackupService.suggestedFileName)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        exportURL = url
    }

    private func cleanUp() {
        if let exportURL { try? FileManager.default.removeItem(at: exportURL) }
        exportURL = nil
    }
}

/// Screen 10: pass it down. Recovery kit, who can see what, and a printable family book.
struct PassDownView: View {
    @EnvironmentObject private var app: AppState
    @Query private var people: [Person]
    @Query private var stories: [Story]
    @Query private var photos: [PhotoItem]
    @Query(sort: \MemberProfile.joinedAt) private var members: [MemberProfile]
    @State private var showCode = false
    @State private var confirmBook = false
    @State private var bookURL: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenTitle(text: "Pass it down")
                VStack(alignment: .leading, spacing: 8) {
                    Text(app.settingsData.familyName).font(Typeface.serif(22, relativeTo: .title2)).foregroundStyle(.white)
                    Text("Family Book").font(.headline).foregroundStyle(Palette.antiqueGold)
                    Text("\(people.count) people · \(stories.count) stories · \(photos.count) photos, set as a printable book.")
                        .font(.subheadline).foregroundStyle(Palette.orchidMist)
                    Button("Export PDF") { confirmBook = true }.buttonStyle(GoldButtonStyle())
                }
                .padding(18)
                .background(Palette.plumNoir, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                SectionLabel(text: "Recovery kit")
                VStack(alignment: .leading, spacing: 10) {
                    Text("Keys pass to your heirs through your printed recovery code and an encrypted backup. We can never open them.")
                        .font(.subheadline).foregroundStyle(Palette.ink)
                    Button(showCode ? "Hide recovery code" : "Show recovery code") { showCode.toggle() }.buttonStyle(SecondaryButtonStyle())
                    if showCode, let code = app.vault?.recoveryCode {
                        Text(code).font(.system(.body, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                    }
                }
                .cardStyle()

                if app.isKeeper && !members.isEmpty {
                    SectionLabel(text: "Who can see what")
                    ForEach(members.filter { $0.memberID != app.identity.memberID }) { m in
                        HStack {
                            Text(m.name).foregroundStyle(Palette.ink)
                            Spacer()
                            ForEach(app.lines.filter { m.scopes.contains(Scope(side: $0.id)) }) { l in
                                Tag(text: SideTag.shortName(l.name), kind: .line(l.colorIndex))
                            }
                        }
                        .cardStyle(padding: 12)
                    }
                }
            }
            .padding(20)
        }
        .screenBackground()
        .alert("Export the family book?", isPresented: $confirmBook) {
            Button("Make PDF") { makeBook() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The PDF isn't encrypted. It includes your private items, so keep it somewhere safe.") }
        .sheet(item: Binding(get: { bookURL.map(ShareBox.init) }, set: { if $0 == nil { if let u = bookURL { try? FileManager.default.removeItem(at: u) }; bookURL = nil } })) {
            ShareSheet(items: [$0.url])
        }
    }

    private func makeBook() {
        let data = FamilyBook.pdf(store: app.store, settings: app.settingsData)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(app.settingsData.familyName) - Family Book.pdf")
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        bookURL = url
    }
}
