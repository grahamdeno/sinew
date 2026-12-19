import SwiftData
import SwiftUI

@main
struct SinewApp: App {
    @StateObject private var app = AppState()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // A recovery sheet left behind if the app was closed while sharing it.
        RecoveryKit.remove(RecoveryKit.fileURL)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.lock)
                .environmentObject(app.sync)
                .modelContainer(app.container)
                .tint(Palette.mulberryInk)
                // Follows the system: Heirloom Linen in light mode, Night Plum in dark (Palette tokens adapt).
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                WidgetPromptWriter.update(app: app)
                // No family record yet: they are reading a 6-number code on a phone call. Don't ask for Face ID
                // when they come back from Phone.
                if !app.skipsLockWhileJoining { app.lock.lock() }
            case .inactive:
                if !app.skipsLockWhileJoining { LockWindow.cover(true, app: app) }
            case .active:
                LockWindow.cover(false, app: app)
                Task { await app.becameActive() }
            @unknown default:
                break
            }
        }
    }
}
