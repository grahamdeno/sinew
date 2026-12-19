import SwiftUI

/// An invitation sent as a link (change 40). The relative reads a six-digit code on a call and the keeper types it;
/// the keeper's screen never shows the code. Rules: docs/proposals/remote-invite.md, revision 3.
struct RemoteInviteView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var sync: SyncEngine
    let id: String
    @State private var typed = ""
    @State private var matched: String?
    @State private var wrongMessage: String?
    @State private var confirmCancel = false
    @State private var goOnWithSeveral = false
    @State private var working = false
    @State private var tick = 0
    @FocusState private var codeFocused: Bool

    private var rec: RemoteInviteRecord? { _ = tick; return sync.remoteInvite(id) }

    private func displayName(_ rec: RemoteInviteRecord) -> String { rec.name.isEmpty ? "your relative" : rec.name }

    /// Names the relatives gave themselves, from the requests that passed the check.
    private func askers(_ rec: RemoteInviteRecord) -> [String] {
        guard let invite = rec.invite else { return [] }
        return rec.ready.compactMap { try? WireJSON.decode(JoinRequest.self, $0.request.body).open(secret: invite.secret) }
            .compactMap(Invite.displayName)
    }

    /// What the relative will see, said in full above the Add button (R8).
    private func grantText(_ invite: Invite) -> String {
        let lines = app.lines.filter { invite.scopes.contains(Scope(side: $0.id)) }.map(\.name)
        let seen = (["your immediate family"] + lines).formatted(.list(type: .and))
        let access = invite.role == .contributor ? "can view and suggest additions" : "can view only"
        return "They \(access), and will see \(seen)."
    }

    var body: some View {
        Form {
            if let rec { content(rec) }
            if let e = sync.lastError { Text(e).foregroundStyle(Palette.error) }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle(rec.map { $0.name.isEmpty ? "Invitation" : "Invite \($0.name)" } ?? "Invitation")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomButton }
        .sensoryFeedback(.success, trigger: rec?.added ?? false) { _, added in added }
        .sensoryFeedback(.error, trigger: wrongMessage) { _, m in m != nil }
        .confirmationDialog("Cancel this invitation?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel invitation", role: .destructive) { Task { await sync.cancelRemoteInvite(id); tick += 1 } }
            Button("Keep it", role: .cancel) {}
        } message: { Text("The link stops working. You can send a new one.") }
        .task {
            while !Task.isCancelled, let r = sync.remoteInvite(id), !r.dead, !r.added {
                await sync.pollRemoteInvite(id)
                tick += 1
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    @ViewBuilder private func content(_ rec: RemoteInviteRecord) -> some View {
        let name = displayName(rec)
        if rec.added {
            Section { Label("\(rec.name.isEmpty ? "Your relative" : rec.name) was added to the family.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Palette.sageInk) }
        } else if rec.dead {
            Section {
                Text(rec.deadReason).foregroundStyle(Palette.error)
                if rec.deadReason != "You cancelled this invitation." {
                    Text("Ask \(name) to tap Stop waiting, then send a new invitation.").foregroundStyle(Palette.muted)
                }
            }
        } else if rec.severalPhones && !goOnWithSeveral {
            // One link is for one phone. A second phone answering means it was probably forwarded (K6).
            Section {
                Label("More than one phone answered this invitation. It may have been forwarded.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Palette.error)
                Button("Check each one anyway") { goOnWithSeveral = true }
            } footer: { Text("Cancelling and sending a new invitation is safer.") }
        } else if let hash = matched, let pair = sync.remoteCandidate(id, hash: hash) {
            Section {
                Label("The code matches.", systemImage: "checkmark.seal.fill").foregroundStyle(Palette.sageInk)
                Text(grantText(pair.1)).foregroundStyle(Palette.muted)
            }
        } else if !rec.ready.isEmpty {
            // The heading and the instruction use the name the keeper typed, never the name in the request, so a
            // link holder can't steer the call (Fable S1). Their own name is shown as what they said.
            let asker = askers(rec).formatted(.list(type: .and))
            let who = name
            Section {
                Text(who)
                    .font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(Palette.plumNoir)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !asker.isEmpty {
                    Text("They gave their name as \(asker).").foregroundStyle(Palette.muted)
                }
                Text("Call \(who) the way you usually do and ask for the 6 numbers on their screen. Type them here, so you know it's really them.")
                    .foregroundStyle(Palette.ink)
                TextField("6 numbers from \(who)", text: $typed)
                    .keyboardType(.numberPad)
                    .font(.system(.title2, design: .monospaced))
                    .focused($codeFocused)
                    .accessibilityLabel("6 numbers from \(who)")
                    .onSubmit { check() }
                if let wrongMessage { Text(wrongMessage).foregroundStyle(Palette.error) }
            } header: { Text("Who is joining") } footer: {
                Text("You place the call. Read the numbers back once before you tap Check code. A few mistypes are okay. Only add someone whose voice you recognize.")
            }
            .onAppear { codeFocused = true }
        } else if rec.needsUpdate && rec.requests.isEmpty {
            Section { Text("\(name)'s copy of Sinew needs updating before joining by link. Ask \(name) to update Sinew, then send a new invitation.") }
        } else if !rec.requests.isEmpty {
            Section { HStack { ProgressView(); Text("\(name) asked to join. Waiting for \(name)'s iPhone to finish the check…").foregroundStyle(Palette.muted) } }
        } else {
            Section {
                HStack { ProgressView(); Text("Waiting for \(name) to open the invitation…").foregroundStyle(Palette.muted) }
            } footer: { Text("It works for one person and expires in 24 hours. Your recovery code is in Settings, under Keep it safe.") }
        }
        if !rec.dead && !rec.added {
            Section { Button("Cancel invitation", role: .destructive) { confirmCancel = true } }
        }
    }

    @ViewBuilder private var bottomButton: some View {
        if let rec, !rec.dead, !rec.added {
            Group {
                // The warning about a second phone comes first, here as in the content (Fable C2).
                if rec.severalPhones && !goOnWithSeveral {
                    Button("Cancel and send a new one") { Task { await sync.cancelRemoteInvite(id); tick += 1 } }
                        .buttonStyle(PrimaryButtonStyle())
                } else if let hash = matched, let pair = sync.remoteCandidate(id, hash: hash) {
                    Button(working ? "Adding…" : "Add \(Invite.displayName(pair.0.name) ?? displayName(rec)) to the family") {
                        working = true
                        Task {
                            _ = await sync.admitRemote(id, hash: hash)
                            working = false
                            tick += 1
                        }
                    }
                    .buttonStyle(GoldButtonStyle())
                    .disabled(working)
                } else if !rec.ready.isEmpty {
                    Button(working ? "Checking…" : "Check code") { check() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(SAS.parse(typed) == nil || working)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.bar)
        }
    }

    private func check() {
        guard let code = SAS.parse(typed), !working, let rec else { return }
        working = true
        Task {
            let result = await sync.checkRemoteCode(id, typed: code)
            working = false
            switch result {
            case .match(let hash): matched = hash; wrongMessage = nil
            case .wrong: wrongMessage = "That code doesn't match. Check with \(displayName(rec)) and type it again."; typed = ""
            case .dead: wrongMessage = nil
            }
            tick += 1
        }
    }
}
