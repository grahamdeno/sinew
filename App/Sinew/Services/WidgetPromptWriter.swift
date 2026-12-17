import Foundation
import WidgetKit

/// Chooses today's story prompt and leaves it in the App Group folder for the Home Screen widget.
/// Only a first name and a question are written. With the app lock on, the prompt has no name at all.
enum WidgetPromptWriter {
    private static let askLiving = [
        "Ask %@ about a first job",
        "Ask %@ about the house they grew up in",
        "Ask %@ about a family recipe",
        "Ask %@ what school was like",
        "Ask %@ about a favourite holiday",
        "Ask %@ about a photo that matters to them",
        "Ask %@ how they met someone important",
    ]
    private static let remember = [
        "Record a memory of %@",
        "What did %@ always say?",
        "Tell a story about %@",
    ]

    /// Writes a week of prompts, one per day. Not set up, keys unreadable or the app lock on: general prompts only.
    @MainActor
    static func update(app: AppState) {
        guard let url = WidgetPrompt.fileURL else { return }
        let named = app.isSetUp && !app.keysUnavailable && !app.lock.lockEnabled
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let week: [WidgetPrompt] = (0..<7).map { offset in
            let day = cal.date(byAdding: .day, value: offset, to: today) ?? today
            var p = named ? choose(app: app, on: day) : .generic
            p.day = day
            return p
        }
        if let data = try? JSONEncoder().encode(week) {
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Removes the prompts (erasing or leaving the family), so no name from the old record stays on the Home Screen.
    static func clear() {
        if let url = WidgetPrompt.fileURL { try? FileManager.default.removeItem(at: url) }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Someone with few stories, a different person each day, never the keeper themselves.
    @MainActor
    private static func choose(app: AppState, on date: Date) -> WidgetPrompt {
        let people = app.store.people().filter { $0.id != app.keeperPersonID && !$0.givenName.isEmpty }
        guard !people.isEmpty else { return .generic }
        var storyCount: [UUID: Int] = [:]
        for s in app.store.stories() { for id in s.personIDs { storyCount[id, default: 0] += 1 } }
        let fewest = people.map { storyCount[$0.id] ?? 0 }.min() ?? 0
        let candidates = people.filter { (storyCount[$0.id] ?? 0) == fewest }.sorted { $0.id.uuidString < $1.id.uuidString }
        let day = Calendar.current.ordinality(of: .day, in: .era, for: date) ?? 0
        let person = candidates[day % candidates.count]
        let templates = person.isLiving ? askLiving : remember
        let question = String(format: templates[day % templates.count], person.givenName)
        return WidgetPrompt(question: question, personID: person.id)
    }
}
