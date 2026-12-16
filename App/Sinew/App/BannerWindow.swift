import SwiftUI
import UIKit

/// Shows the bottom confirmations in a window of their own above the app, so a save made inside a sheet (Settings,
/// Family lines, the interview) is confirmed too. The window never takes a touch: everything passes through.
@MainActor
enum BannerWindow {
    private static var window: UIWindow?

    static func install(app: AppState) {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let w = PassthroughWindow(windowScene: scene)
        let host = UIHostingController(rootView: BannerLayer().environmentObject(app).environmentObject(app.lock))
        host.view.backgroundColor = .clear
        w.rootViewController = host
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        w.isUserInteractionEnabled = false // never takes a touch
        w.isHidden = false
        window = w
    }
}

private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === rootViewController?.view ? nil : hit
    }
}

private struct BannerLayer: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var lock: LockManager
    var body: some View {
        ZStack {
            if let error = app.errorBanner, !lock.isLocked {
                VStack {
                    Spacer()
                    BannerView(text: error, isError: true).padding(.bottom, 64)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: error) {
                    AccessibilityNotification.Announcement("Problem: \(error)").post()
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    withAnimation { app.errorBanner = nil }
                }
            } else if let banner = app.banner, !lock.isLocked {
                // Near the bottom, where the thumb and eyes already are, above the tab bar.
                VStack {
                    Spacer()
                    BannerView(text: banner).padding(.bottom, 64)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: banner) {
                    AccessibilityNotification.Announcement(banner).post()
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    withAnimation { app.banner = nil }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(.default, value: app.banner)
        .animation(.default, value: app.errorBanner)
    }
}
