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
                .onOpenURL { app.handle(url: $0) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: app.lock.lock()
            case .active: Task { await app.becameActive() }
            default: break
            }
        }
    }
}
