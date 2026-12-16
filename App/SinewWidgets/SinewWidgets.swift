import SwiftUI
import WidgetKit

/// Home Screen widget: one question a day, and a tap opens Sinew straight to the recorder.
/// It reads one small file the app writes; it has no network access and no other data.
@main
struct SinewWidgetBundle: WidgetBundle {
    var body: some Widget { PromptWidget() }
}

struct PromptEntry: TimelineEntry {
    let date: Date
    let prompt: WidgetPrompt
}

struct PromptProvider: TimelineProvider {
    func placeholder(in context: Context) -> PromptEntry { PromptEntry(date: .now, prompt: .generic) }
    func getSnapshot(in context: Context, completion: @escaping (PromptEntry) -> Void) {
        if context.isPreview {
            completion(PromptEntry(date: .now, prompt: WidgetPrompt(question: "Ask Linda about a first job", personID: nil)))
        } else {
            completion(PromptEntry(date: .now, prompt: WidgetPrompt.loadWeek()?.last { ($0.day ?? .distantPast) <= .now } ?? .generic))
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<PromptEntry>) -> Void) {
        guard let week = WidgetPrompt.loadWeek(), !week.isEmpty else {
            // Locked phone (the file is protected) or nothing written yet: a general prompt, and try again soon.
            let retry: Date = WidgetPrompt.fileExists ? .now.addingTimeInterval(15 * 60) : .now.addingTimeInterval(6 * 3600)
            completion(Timeline(entries: [PromptEntry(date: .now, prompt: .generic)], policy: .after(retry)))
            return
        }
        // One entry per day from the week the app wrote; today's (or the latest past one) first.
        let today = Calendar.current.startOfDay(for: .now)
        let current = week.last { ($0.day ?? .distantPast) <= today } ?? week[0]
        var entries = [PromptEntry(date: .now, prompt: current)]
        for p in week { if let d = p.day, d > today { entries.append(PromptEntry(date: d, prompt: p)) } }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct PromptWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SinewPrompt", provider: PromptProvider()) { entry in
            PromptWidgetView(entry: entry)
        }
        .configurationDisplayName("Story prompt")
        .description("One question a day to record with family.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct PromptWidgetView: View {
    let entry: PromptEntry
    @Environment(\.colorScheme) private var scheme

    private var paper: Color { scheme == .dark ? Color(red: 0x22 / 255, green: 0x11 / 255, blue: 0x1F / 255) : Color(red: 0xF5 / 255, green: 0xEF / 255, blue: 0xE8 / 255) }
    private var ink: Color { scheme == .dark ? Color(red: 0xEB / 255, green: 0xDC / 255, blue: 0xE8 / 255) : Color(red: 0x3B / 255, green: 0x1E / 255, blue: 0x36 / 255) }
    private let mulberry = Color(red: 0x6E / 255, green: 0x3A / 255, blue: 0x63 / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Sinew · today").font(.caption2.weight(.semibold)).foregroundStyle(ink.opacity(0.75))
            Text(entry.prompt.question)
                .font(.system(.headline, design: .serif))
                .foregroundStyle(ink)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Label("Record", systemImage: "mic.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(mulberry, in: Capsule())
                .widgetAccentable()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(paper, for: .widget)
        .widgetURL(entry.prompt.url)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Story prompt: \(entry.prompt.question). Opens Sinew to record.")
    }
}
