import SwiftData
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var lock: LockManager

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if app.keysUnavailable {
                    EmptyStateView(symbol: "key.slash", title: "Sinew couldn't open just now",
                                   message: "Unlock your iPhone. Then swipe up from the bottom of the screen, swipe Sinew up and off, and open it again. Nothing has been changed.")
                        .frame(maxHeight: .infinity)
                } else if !app.isSetUp {
                    WelcomeView()
                } else if app.isWaitingToJoin {
                    JoinWaitingView()
                } else {
                    MainTabs()
                }
            }
            // Bigger segmented controls and bordered buttons everywhere, for easier tapping.
            .controlSize(.large)
            // The lock screen lives in its own window above sheets (LockWindow).
        }
        .screenBackground()
        .task { await app.becameActive() }
        // Links into the app: the widget's "Record" (sinew://record), checked like any outside data.
        .onOpenURL { url in
            if url.scheme == "sinew", url.host == "record" {
                let person = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "person" }?.value.flatMap(UUID.init(uuidString:))
                QuickActions.shared.recordAbout = person.flatMap { app.store.person($0) != nil ? $0 : nil }
                QuickActions.shared.recordStory = true
            } else if url.scheme == "sinew", url.host == "join" {
                app.handle(url: url) // checked in full by Invite(url:) before use
            }
        }
        .onAppear { BannerWindow.install(app: app); LockWindow.install(app: app) }
        .alert("This invitation wasn't opened", isPresented: Binding(get: { app.inviteBlockedMessage != nil },
                                                                     set: { if !$0 { app.inviteBlockedMessage = nil } })) {
            Button("OK", role: .cancel) { app.inviteBlockedMessage = nil }
        } message: {
            Text(app.inviteBlockedMessage ?? "")
        }
        .sheet(item: Binding(get: { app.isSetUp ? nil : app.pendingInvite.map(InviteBox.init) },
                             set: { if $0 == nil { app.pendingInvite = nil } })) { box in
            NavigationStack { JoinFamilyView(prefilled: box.invite) }
        }
    }
}

struct InviteBox: Identifiable {
    let invite: Invite
    var id: String { invite.inviteID }
}

struct MainTabs: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject private var quick = QuickActions.shared
    @State private var recordingStory = false
    @State private var storyAbout: UUID?

    private func takeQuickAction(_ on: Bool) {
        guard on else { return }
        quick.recordStory = false
        storyAbout = quick.recordAbout
        quick.recordAbout = nil
        if app.canEdit && !app.showRecoveryCode && !QuickActions.somethingPresented { recordingStory = true }
    }
    @Query private var suggestions: [SuggestionItem]

    private var waiting: Int { suggestions.filter { $0.isIncoming && $0.status == .waiting }.count }
    /// What a relative has sent that is not in the record on this phone yet.
    private var sentWaiting: Int {
        suggestions.filter { !$0.isIncoming && $0.status != .approved && $0.status != .declined }.count
    }

    var body: some View {
        TabView {
            NavigationStack { TreeView().accountButton() }
                .tabItem { Label("Family", systemImage: "tree") }
            NavigationStack { MemoriesView().accountButton() }
                .tabItem { Label("Memories", systemImage: "book.closed") }
            NavigationStack { VaultView().accountButton() }
                .tabItem { Label("Papers", systemImage: "doc.text") }
            NavigationStack { HealthView().accountButton() }
                .tabItem { Label("Health", systemImage: "heart.text.square") }
            NavigationStack { InboxView().accountButton() }
                .tabItem { Label(app.isKeeper ? "Inbox" : "Waiting", systemImage: "tray") }
                .badge(app.isKeeper ? waiting : sentWaiting)
        }
        // "Record a story" from Siri, Spotlight or the Action button. Viewers can't add, so it just opens the app.
        .sheet(isPresented: $recordingStory) { NavigationStack { StoryEditor(about: storyAbout.map { [$0] } ?? []) } }
        // The request is taken once and cleared at once, so it never pops up later. If another sheet is already
        // open, the app simply opens where it was.
        .onChange(of: quick.recordStory) { _, on in takeQuickAction(on) }
        .onAppear { takeQuickAction(quick.recordStory) }
        .sheet(isPresented: $app.showRecoveryCode) {
            NavigationStack {
                RecoveryCodeView(code: app.vault?.recoveryCode ?? "") {
                    app.recoveryCodeSaved = true
                    app.showRecoveryCode = false
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { app.showRecoveryCode = false } } }
            }
        }
    }
}

struct LockedView: View {
    @EnvironmentObject private var lock: LockManager
    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(Palette.antiqueGold)
                .accessibilityHidden(true)
            Text("Sinew is locked").font(Typeface.serif(28, relativeTo: .title)).foregroundStyle(.white)
            if let e = lock.lastError { Text(e).foregroundStyle(Palette.orchidMist) }
            Button("Unlock with \(lock.biometryName)") { Task { await lock.unlock() } }
                .buttonStyle(GoldButtonStyle())
                .padding(.horizontal, 48)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.nightPlum.ignoresSafeArea())
    }
}
