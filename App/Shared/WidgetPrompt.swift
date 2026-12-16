import Foundation

/// The one line the Home Screen widget shows, written by the app into the shared App Group folder.
/// It holds a first name and a question, nothing else from the family record. With the app lock on, the app writes
/// a prompt with no name.
struct WidgetPrompt: Codable, Equatable {
    var question: String
    /// The person the question is about, so tapping Record tags the story with them.
    var personID: UUID?

    static let appGroup = "group.com.grahamdeno.sinew"
    static let fileName = "widget-prompt.json"
    static let generic = WidgetPrompt(question: "Record a family story today", personID: nil)

    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?.appendingPathComponent(fileName)
    }

    static func load() -> WidgetPrompt {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              let prompt = try? JSONDecoder().decode(WidgetPrompt.self, from: data) else { return generic }
        return prompt
    }

    /// The link the widget opens: straight to the recorder, tagged with the person if there is one.
    var url: URL {
        var c = URLComponents()
        c.scheme = "sinew"; c.host = "record"
        if let personID { c.queryItems = [URLQueryItem(name: "person", value: personID.uuidString)] }
        return c.url ?? URL(string: "sinew://record")!
    }
}
