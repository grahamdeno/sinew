import AppIntents
import SwiftUI

/// Requests that arrive from outside the app (Siri, Spotlight, the Action button, Shortcuts) and open a screen.
@MainActor
final class QuickActions: ObservableObject {
    static let shared = QuickActions()
    @Published var recordStory = false
    /// The person a widget prompt was about, if any; the new story is tagged with them.
    var recordAbout: UUID?

    /// True when a sheet or other screen is already shown over the tabs.
    static var somethingPresented: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).contains { $0.rootViewController?.presentedViewController != nil }
    }
}

/// "Record a story": opens Sinew straight to the recorder. Nothing is read or sent; the app just opens.
struct RecordStoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Record a story"
    static let description = IntentDescription("Opens Sinew ready to record a family story.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickActions.shared.recordStory = true
        return .result()
    }
}

/// App Shortcuts appear in Spotlight and Siri with no setup, and can be put on the Action button.
struct SinewShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RecordStoryIntent(),
                    phrases: ["Record a story in \(.applicationName)",
                              "Tell a family story in \(.applicationName)"],
                    shortTitle: "Record a story",
                    systemImageName: "mic.fill")
    }
}
