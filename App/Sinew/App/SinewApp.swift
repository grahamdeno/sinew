import SwiftData
import SwiftUI

@main
struct SinewApp: App {
    @StateObject private var app = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(app.lock)
                .environmentObject(app.sync)
                .modelContainer(app.container)
                .tint(Palette.mulberry)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                app.lock.lock()
            case .inactive:
                LockWindow.cover(true, app: app)
            case .active:
                LockWindow.cover(false, app: app)
                Task { await app.becameActive() }
            @unknown default:
                break
            }
        }
    }
}
