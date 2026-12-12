import SwiftData
import SwiftUI

/// Family sharing: start sharing, invite relatives, see who can see what, remove someone.
struct MembersView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @Query(sort: \MemberProfile.joinedAt) private var members: [MemberProfile]
    @State private var inviting = false
    @State private var savingCode = false
    @State private var removing: MemberProfile?

    var body: some View {
        Form {
            if !SyncEngine.isAvailable {
                Section { Text("Family sharing isn't switched on in this test build yet. Everything stays on this iPhone.") }
            } else if app.link == nil {
                Section {
                    Button(sync.isSyncing ? "Starting…" : "Start family sharing") { Task { await sync.createFamily() } }
                        .disabled(sync.isSyncing)
                } footer: {
                    Text("Your record is encrypted on this iPhone before it's shared. Our relay only holds locked data and can't read names, stories, photos or health details.")
                }
            } else {
                Section {
                    Button("Invite a relative", systemImage: "person.badge.plus") {
                        // The recovery code must be saved before anyone else depends on this record.
                        if app.recoveryCodeSaved { inviting = true } else { savingCode = true }
                    }
                    Button(sync.isSyncing ? "Sharing…" : "Share latest changes now", systemImage: "arrow.triangle.2.circlepath") {
                        Task { await sync.publishNow() }
                    }
                    .disabled(sync.isSyncing)
                }
                Section("Who can see what") {
                    if members.filter({ $0.memberID != app.identity.memberID }).isEmpty { Text("No relatives yet.").foregroundStyle(Palette.muted) }
                    ForEach(members.filter { $0.memberID != app.identity.memberID }) { m in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(m.name).font(.headline)
                                Text(m.role.label).font(.caption).foregroundStyle(Palette.muted)
                            }
                            Spacer()
                            ForEach(app.lines.filter { m.scopes.contains(Scope(side: $0.id)) }) { l in
                                Tag(text: SideTag.shortName(l.name), kind: .line(l.colorIndex))
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { removing = m } }
                        .accessibilityAction(named: "Remove") { removing = m }
                    }
                }
                if let last = app.link?.lastSync {
                    Section { LabeledContent("Last shared", value: last.formatted(date: .abbreviated, time: .shortened)) }
                }
            }
            if let e = sync.lastError { Text(e).foregroundStyle(Palette.error) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Family sharing")
        .sheet(isPresented: $inviting) { NavigationStack { InviteView() } }
        .sheet(isPresented: $savingCode) {
            NavigationStack {
                RecoveryCodeView(code: app.vault?.recoveryCode ?? "") { app.recoveryCodeSaved = true; savingCode = false }
            }
        }
        .confirmationDialog("Remove \(removing?.name ?? "this relative")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let m = removing { Task { await sync.remove(memberID: m.memberID) } } }
        } message: {
            Text("They lose access to anything new at once, and the sides they held get new keys. What they already saw may still be on their phone.")
        }
    }
}

/// Screen 8: invite a relative in person with a one-time code.
struct InviteView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Person.givenName) private var people: [Person]
    @State private var shared: Set<Side> = []
    @State private var role: Role = .contributor
    @State private var personID: UUID?
    @State private var invite: Invite?
    @State private var candidates: [SyncEngine.JoinCandidate] = []
    @State private var error: String?

    var body: some View {
        Form {
            if invite == nil {
                Section {
                    Picker("Who is this?", selection: $personID) {
                        Text("Not in the tree yet").tag(UUID?.none)
                        ForEach(people) { Text($0.fullName).tag(UUID?.some($0.id)) }
                    }
                }
                Section {
                    ForEach(app.lines) { l in
                        Toggle(l.name, isOn: Binding(get: { shared.contains(l.id) },
                                                     set: { if $0 { shared.insert(l.id) } else { shared.remove(l.id) } }))
                            .tint(Palette.mulberry)
                    }
                    Label("Your private items stay with you", systemImage: "lock.fill").foregroundStyle(Palette.muted)
                } header: { Text("What can they see?") } footer: {
                    Text("Everyone invited sees your immediate family. Health for your immediate family and children stays private unless you share an entry. Relatives can see how many family lines there are, but not the names or people in lines they aren't given.")
                }
                Section {
                    Picker("Access", selection: $role) {
                        Text("View only").tag(Role.viewer)
                        Text("Can contribute").tag(Role.contributor)
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    if role == .contributor { Text("Anything they add waits in your Inbox until you approve it.") }
                }
            } else if let invite {
                Section {
                    QRCodeView(text: invite.url.absoluteString)
                        .frame(maxWidth: 260, maxHeight: 260).frame(maxWidth: .infinity).padding(.vertical)
                    Text("They open Sinew on their iPhone, tap I have an invitation, and scan this code. It works once and expires in 24 hours.")
                        .font(.subheadline).foregroundStyle(Palette.muted)
                    Label("Key shared in person", systemImage: "person.2.wave.2").foregroundStyle(Palette.sageInk)
                }
                Section("Waiting for them") {
                    if candidates.isEmpty { HStack { ProgressView(); Text("Watching for their request…").foregroundStyle(Palette.muted) } }
                    ForEach(candidates) { c in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(c.name).font(.headline)
                            Text("Check their screen shows \(c.safetyCode)").font(.subheadline).foregroundStyle(Palette.muted)
                            Button("Add \(c.name)") { Task { await sync.admit(c, invite: invite, personID: personID); if sync.lastError == nil { dismiss() } } }
                                .buttonStyle(GoldButtonStyle())
                        }
                    }
                }
            }
            if let e = error ?? sync.lastError { Text(e).foregroundStyle(Palette.error) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Invite a relative")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            if invite == nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Show code") {
                        var scopes: [Scope] = [.core]
                        scopes += app.lines.filter { shared.contains($0.id) }.map { Scope(side: $0.id) }
                        do { invite = try sync.makeInvite(role: role, scopes: scopes) } catch { self.error = "Only the keeper can invite." }
                    }
                }
            }
        }
        .task(id: invite?.inviteID) {
            guard let invite else { return }
            while !Task.isCancelled {
                if let found = try? await sync.checkJoins(invite) { candidates = found }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}
