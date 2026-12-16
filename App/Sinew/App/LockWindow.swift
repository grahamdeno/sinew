import Combine
import SwiftUI
import UIKit

/// The lock screen in a window of its own above everything, so open sheets (a medical document, a health entry, the
/// recovery code) are covered too. While the app is inactive the same window covers the screen, so the app switcher's
/// picture shows nothing private (CR-28).
@MainActor
enum LockWindow {
    private static var window: UIWindow?
    private static var watch: AnyCancellable?
    private static var covering = false

    static func install(app: AppState) {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let w = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: LockLayer().environmentObject(app).environmentObject(app.lock))
        host.view.backgroundColor = .clear
        w.rootViewController = host
        w.overrideUserInterfaceStyle = .light
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 2)
        window = w
        watch = app.lock.$isLocked.receive(on: RunLoop.main).sink { _ in update(app) }
        update(app)
    }

    /// Covers the screen while the app is inactive (before the app switcher takes its picture).
    static func cover(_ on: Bool, app: AppState) {
        covering = on
        update(app)
    }

    private static func update(_ app: AppState) {
        let show = app.isSetUp && (covering || app.lock.isLocked)
        window?.isHidden = !show
        if show {
            // Any keyboard or text field in a sheet stops editing, so nothing shows above the lock.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
}

private struct LockLayer: View {
    @EnvironmentObject private var lock: LockManager
    var body: some View {
        if lock.isLocked {
            LockedView()
        } else {
            ZStack {
                Palette.nightPlum.ignoresSafeArea()
                Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(Palette.antiqueGold)
            }
            .accessibilityHidden(true)
        }
    }
}
