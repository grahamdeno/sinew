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
    @State private var reclaiming = false
    @State private var deleting = false
    @State private var inviteAfterCode = false
    @State private var offerContinueInvite = false

    /// The keeper's sharing ID, so the family server can be set to accept only this iPhone during testing (SR-08).
    @ViewBuilder private var sharingIDSection: some View {
        if BuildInfo.isTestBuild { sharingIDContent }
    }

    private var sharingIDContent: some View {
        Section {
            DisclosureGroup("Testing details") {
                Text(app.identity.signPub.sha256.hex).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                Text("Not secret. It lets a test setup accept a new family only from this iPhone. You can ignore this.")
                    .font(.footnote).foregroundStyle(Palette.muted)
            }
        }
    }

    var body: some View {
        Form {
            if !SyncEngine.isAvailable {
                Section { Text("Everything stays on this iPhone.") }
                sharingIDSection
            } else if app.link == nil {
                Section {
                    Button(sync.isSyncing ? "Starting…" : "Start family sharing") { Task { await sync.createFamily() } }
                        .disabled(sync.isSyncing)
                } footer: {
                    Text("Your record is locked on this iPhone before it's shared. The service that carries it between iPhones can't read names, stories, photos or health details.")
                }
                sharingIDSection
            } else if sync.needsReclaim() {
                // Restored from a backup: taking over is a choice, because it signs out the old iPhone (CR-17).
                Section {
                    Button(sync.isSyncing ? "Taking over…" : "Share from this iPhone") { reclaiming = true }
                        .disabled(sync.isSyncing)
                } footer: {
                    Text("This iPhone was restored from a backup. Sharing from this iPhone lets you invite and approve again. Your old iPhone stops sharing. Anything shared that is newer than the backup replaces the backup's copy, including changes and removals.")
                }
            } else {
                if let m = sync.lastMerge {
                    Section {
                        Text("From the shared copy: \(m.added) added, \(m.replaced) updated, \(m.removed) removed since your backup.")
                        Button("OK") { sync.lastMerge = nil }
                    }
                }
                if sync.unreadableRecords > 0 {
                    Section {
                        Button(sync.isSyncing ? "Removing…" : "Remove them from the shared copy", role: .destructive) {
                            Task { await sync.dropUnreadable() }
                        }
                        .disabled(sync.isSyncing)
                    } header: { Text("Can't be recovered") } footer: {
                        Text("\(sync.unreadableRecords) \(sync.unreadableRecords == 1 ? "item was" : "items were") added after your backup was made, and this backup can't open them. Until they are removed, relatives can't receive updates for that part of the family.")
                    }
                }
                if sync.backupSuggested {
                    Section {
                        Text("Make a new backup now. An older backup can't open what's shared after this change.")
                        Button("OK") { sync.backupSuggested = false }
                    }
                }
                if !sync.pendingWidening.isEmpty {
                    Section {
                        ForEach(sync.pendingWidening) { w in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(w.title.isEmpty ? "An item" : w.title).font(.headline)
                                Text("\(ScopePolicy.audience(w.from, lines: app.lines)) → \(ScopePolicy.audience(w.to, lines: app.lines)), \(w.newReaders) more \(w.newReaders == 1 ? "person" : "people")")
                                    .font(.caption).foregroundStyle(Palette.muted)
                            }
                        }
                        Button(sync.isSyncing ? "Sharing…" : "Share with more people") {
                            Task { await sync.confirmWidening(sync.pendingWidening) }
                        }
                        .disabled(sync.isSyncing)
                    } header: { Text("Waiting for you") } footer: {
                        Text("These changes would let more relatives see these items. Until you agree, they stay shared as before.")
                    }
                }
                Section {
                    Button("Invite a relative", systemImage: "person.badge.plus") {
                        // The recovery code must be saved before anyone else depends on this record.
                        if app.recoveryCodeSaved { inviting = true } else { inviteAfterCode = true; savingCode = true }
                    }
                    // Changes are shared automatically; a manual retry only when something didn't go through.
                    if sync.lastError != nil || !sync.pendingRemovals.isEmpty {
                        Button(sync.isSyncing ? "Sharing…" : "Try again", systemImage: "arrow.triangle.2.circlepath") {
                            Task { await sync.publishNow() }
                        }
                        .disabled(sync.isSyncing)
                    }
                }
                if !sync.remoteInvites.isEmpty {
                    Section("Invitations sent") {
                        ForEach(sync.remoteInvites, id: \.id) { item in
                            NavigationLink { RemoteInviteView(id: item.id) } label: {
                                LabeledContent(item.record.name.isEmpty ? "Invitation" : item.record.name,
                                               value: Self.status(item.record))
                            }
                        }
                    }
                }
                Section("Who can see what") {
                    if members.filter({ $0.memberID != app.identity.memberID }).isEmpty { Text("No relatives yet.").foregroundStyle(Palette.muted) }
                    ForEach(members.filter { $0.memberID != app.identity.memberID }) { m in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(m.name).font(.headline)
                                Text(m.role.label).font(.caption).foregroundStyle(Palette.muted)
                                if sync.pendingRemovals.contains(m.memberID) {
                                    Text("Removal not finished yet. Tap Try again above.").font(.caption).foregroundStyle(Palette.error)
                                }
                            }
                            Spacer()
                            ForEach(app.lines.filter { m.scopes.contains(Scope(side: $0.id)) }) { l in
                                Tag(text: SideTag.shortName(l.name), kind: .line(l.colorIndex))
                            }
                            Menu {
                                Button("Remove \(m.name)", systemImage: "person.badge.minus", role: .destructive) { removing = m }
                            } label: {
                                Image(systemName: "ellipsis").foregroundStyle(Palette.muted)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel("More for \(m.name)")
                        }
                        .swipeActions { Button("Remove", role: .destructive) { removing = m } }
                        .accessibilityAction(named: "Remove") { removing = m }
                    }
                }
                if let last = app.link?.lastSync {
                    Section { LabeledContent("Last shared", value: last.formatted(date: .abbreviated, time: .shortened)) }
                }
                if sync.unopenedSuggestions > 0 {
                    Section {
                        Text("\(sync.unopenedSuggestions) \(sync.unopenedSuggestions == 1 ? "suggestion" : "suggestions") couldn't be opened on this iPhone. They stay in the shared copy. Ask the sender to open Sinew so it can send them again.")
                            .font(.footnote).foregroundStyle(Palette.muted)
                    }
                }
                Section {
                    Text("Relatives can see each other's names, how many family lines there are and who holds which line, but not the line names or anything in lines they don't hold. What passes between iPhones is locked, so nobody carrying it can read it.")
                        .font(.footnote).foregroundStyle(Palette.muted)
                    Button("Stop sharing this family", role: .destructive) { deleting = true }
                }
            }
            if let e = sync.lastError { Text(e).foregroundStyle(Palette.error) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Family sharing")
        .sheet(isPresented: $inviting) { NavigationStack { InviteView() } }
        .sheet(isPresented: $savingCode, onDismiss: {
            // Saving the code was a step on the way to inviting. If they put it off, ask before leaving the invitation.
            if inviteAfterCode && app.recoveryCodeSaved {
                inviting = true
                inviteAfterCode = false
            } else if inviteAfterCode {
                offerContinueInvite = true
            }
        }) {
            NavigationStack {
                RecoveryCodeView(code: app.vault?.recoveryCode ?? "") { app.recoveryCodeSaved = true; savingCode = false }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { savingCode = false } } }
            }
        }
        .confirmationDialog("Share from this iPhone?", isPresented: $reclaiming, titleVisibility: .visible) {
            Button("Share from this iPhone") { Task { await sync.reclaimKeeper() } }
        } message: {
            Text("Your old iPhone will stop sharing with the family. Use this only if you no longer use it.")
        }
        .confirmationDialog("Save the code later?", isPresented: $offerContinueInvite, titleVisibility: .visible) {
            Button("Continue to the invitation") { inviteAfterCode = false; inviting = true }
            Button("Not now", role: .cancel) { inviteAfterCode = false }
        } message: {
            Text("The invitation is still here. You can save the code afterwards from Settings, under Keep it safe. Without that code, a new iPhone can't open this family record.")
        }
        .sensoryFeedback(.warning, trigger: deleting) { _, shown in shown }
        .confirmationDialog("Stop sharing this family?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Stop sharing", role: .destructive) { Task { await sync.deleteFromServer() } }
        } message: {
            Text("Relatives stop receiving updates, and the shared copy is removed. Your own record stays on this iPhone.")
        }
        .confirmationDialog("Remove \(removing?.name ?? "this relative")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let m = removing { Task { await sync.remove(memberID: m.memberID) } } }
        } message: {
            Text("They lose access to anything new at once. What they already saw may still be on their phone.")
        }
    }
}

extension MembersView {
    static func status(_ r: RemoteInviteRecord) -> String {
        if r.added { return "Added" }
        if r.dead { return "Stopped" }
        if !r.ready.isEmpty { return "Check the code" }
        if !r.requests.isEmpty { return "Checking" }
        return "Sent"
    }
}

/// Screen 8: invite a relative in person with a one-time code, or by link with a code read on a call (change 40).
struct InviteView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Person.givenName) private var people: [Person]
    @State private var shared: Set<Side> = []
    /// The line turned on automatically from the chosen person, until the keeper touches that toggle.
    @State private var autoLine: Side?
    @State private var role: Role = .contributor
    @State private var personID: UUID?
    @State private var invite: Invite?
    @State private var candidates: [SyncEngine.JoinCandidate] = []
    @State private var error: String?
    /// Sent as a link: the share sheet, then the check screen for that invitation (change 40).
    @State private var shareText: String?
    @State private var remoteID: String?
    @State private var makingLink = false
    /// Set when the invite starts from a person's page.
    /// Shown when this invitation is step 3 of the first-time setup.
    var stepLabel: String? = nil
    /// They chose to invite before saving the recovery code.
    var remindRecovery = false
    private let presetPersonID: UUID?

    init(personID: UUID? = nil, stepLabel: String? = nil, remindRecovery: Bool = false) {
        self.stepLabel = stepLabel
        self.remindRecovery = remindRecovery
        presetPersonID = personID
        _personID = State(initialValue: personID)
    }

    /// Turns on the chosen person's own family line, and turns off a line that only an earlier choice turned on.
    private func applyAutoLine(for id: UUID?) {
        if let auto = autoLine { shared.remove(auto); autoLine = nil }
        if let side = people.first(where: { $0.id == id })?.side, app.lines.contains(where: { $0.id == side }),
           !shared.contains(side) {
            shared.insert(side)
            autoLine = side
        }
    }

    private var chosenName: String { people.first { $0.id == personID }?.givenName ?? "" }

    private var navigationTitle: String {
        people.first { $0.id == presetPersonID }.map { "Invite \($0.givenName)" } ?? "Invite a relative"
    }

    private var scopes: [Scope] {
        [.core] + app.lines.filter { shared.contains($0.id) }.map { Scope(side: $0.id) }
    }

    /// Written for pasting, because a sinew:// link may not be tappable in Messages (Q4).
    /// There is no hosted web page for the link, so it is not a Universal Link.
    private func message(for invite: Invite) -> String {
        let greeting = chosenName.isEmpty ? "Here's" : "\(chosenName), here's"
        let mine = app.keeperPersonID.flatMap { app.store.person($0)?.givenName.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let call = mine.isEmpty
            ? "I will call you. Stay in Sinew and read me the 6 numbers on your screen."
            : "\(mine) will call you. Stay in Sinew and read them the 6 numbers on your screen."
        return """
        \(greeting) your invitation to our family in Sinew. Open Sinew and tap 'I have an invitation'. Press and hold this message, tap Copy, then tap Paste. \(call)

        \(invite.url.absoluteString)
        """
    }

    private func sendLink() {
        makingLink = true
        Task {
            if let made = await sync.makeRemoteInvite(role: role, scopes: scopes, name: chosenName, personID: personID) {
                shareText = message(for: made)
                remoteID = made.inviteID
            } else { error = sync.lastError ?? "Only the iPhone that shares the family can invite." }
            makingLink = false
        }
    }

    var body: some View {
        if let remoteID, shareText == nil {
            RemoteInviteView(id: remoteID)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        } else {
            form
        }
    }

    private var form: some View {
        Form {
            if let stepLabel, invite == nil {
                Section {
                    Text(stepLabel).font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                    Text(navigationTitle).font(Typeface.serif(26, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                }
                .listRowBackground(Color.clear)
            }
            if remindRecovery, invite == nil {
                Section {
                    Text("Your recovery code isn't saved yet. After this invitation, save it from Settings, under Keep it safe. Without it, a new iPhone can't open this family record.")
                        .font(.subheadline).foregroundStyle(Palette.ink)
                }
            }
            if invite == nil {
                Section {
                    Picker("Who is this?", selection: $personID) {
                        Text("Not in the tree yet").tag(UUID?.none)
                        ForEach(people) { Text($0.fullName).tag(UUID?.some($0.id)) }
                    }
                } footer: { Text("Choosing them turns on their own family line below.") }
                Section {
                    ForEach(app.lines) { l in
                        Toggle(l.name, isOn: Binding(get: { shared.contains(l.id) },
                                                     set: { if autoLine == l.id { autoLine = nil }
                                                            if $0 { shared.insert(l.id) } else { shared.remove(l.id) } }))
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
                .sensoryFeedback(.selection, trigger: role)
                } footer: {
                    if role == .contributor { Text("Anything they add waits in your Inbox until you approve it.") }
                }
            } else if let invite {
                Section {
                    QRCodeView(text: invite.url.absoluteString)
                        .frame(minWidth: 220, maxWidth: 300, minHeight: 220, maxHeight: 300).frame(maxWidth: .infinity).padding(.vertical)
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
                            Button("Add \(c.name)") { Task { if await sync.admit(c, invite: invite, personID: personID) == nil { dismiss() } } }
                                .buttonStyle(GoldButtonStyle())
                        }
                    }
                }
            }
            if let e = error ?? sync.lastError { Text(e).foregroundStyle(Palette.error) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if invite == nil {
                VStack(spacing: 8) {
                    Button("Show code to scan here", systemImage: "qrcode") {
                        do { invite = try sync.makeInvite(role: role, scopes: scopes) } catch { self.error = "Only the iPhone that shares the family can invite." }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    // Each link is a new invitation, never the code on screen (K1).
                    Button(makingLink ? "Making the link…" : "Send by Messages", systemImage: "message") { sendLink() }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(makingLink)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.bar)
            }
        }
        // The person's own family line is the likely choice; it stays a toggle they can change. A line turned on
        // only because of an earlier choice of person is turned off again, so a mistaken pick shares nothing.
        .onChange(of: personID) { _, id in applyAutoLine(for: id) }
        .onAppear { if presetPersonID != nil && autoLine == nil && shared.isEmpty { applyAutoLine(for: presetPersonID) } }
        .sheet(isPresented: Binding(get: { shareText != nil }, set: { if !$0 { shareText = nil } })) {
            ShareSheet(items: [shareText ?? ""])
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
