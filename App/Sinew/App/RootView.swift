import SwiftData
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var lock: LockManager

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if app.keysUnavailable {
                    EmptyStateView(symbol: "key.slash", title: "Sinew can't read its keys right now",
                                   message: "Unlock your iPhone, then close Sinew from the app switcher and open it again. Nothing has been changed.")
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
            if let banner = app.banner {
                // Near the bottom, where the thumb and eyes already are, above the tab bar.
                VStack {
                    Spacer()
                    BannerView(text: banner)
                        .padding(.bottom, 64)
                }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: banner) {
                        AccessibilityNotification.Announcement(banner).post()
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled else { return }
                        withAnimation { app.banner = nil }
                    }
            }
            if lock.isLocked && app.isSetUp {
                LockedView()
            }
        }
        .screenBackground()
        .task { await app.becameActive() }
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
    @Query private var suggestions: [SuggestionItem]

    private var waiting: Int { suggestions.filter { $0.isIncoming && $0.status == .waiting }.count }

    var body: some View {
        TabView {
            NavigationStack { TreeView().accountButton() }
                .tabItem { Label("Family", systemImage: "tree") }
            NavigationStack { MemoriesView().accountButton() }
                .tabItem { Label("Memories", systemImage: "book.closed") }
            NavigationStack { VaultView().accountButton() }
                .tabItem { Label("Vault", systemImage: "lock.doc") }
            NavigationStack { HealthView().accountButton() }
                .tabItem { Label("Health", systemImage: "heart.text.square") }
            NavigationStack { InboxView().accountButton() }
                .tabItem { Label("Inbox", systemImage: "tray") }
                .badge(app.isKeeper ? waiting : 0)
        }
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
