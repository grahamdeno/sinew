import SwiftUI

/// Which people and which part of the app a suggestion belongs to. Display only.
enum SuggestionPeople {
    enum Place { case stories, photos, papers, health, about }

    static func ids(in payload: RecordPayload) -> [UUID] {
        switch payload {
        case .person(let d): return [d.id]
        case .story(let d): return d.personIDs
        case .photo(let d): return d.personIDs
        case .document(let d): return d.personIDs
        case .condition(let d): return [d.personID]
        case .relationship(let d): return [d.fromID, d.toID]
        default: return []
        }
    }

    static func place(_ payload: RecordPayload) -> Place {
        switch payload {
        case .story: return .stories
        case .photo: return .photos
        case .document: return .papers
        case .condition: return .health
        default: return .about
        }
    }
}

/// A new person a relative suggested, before that person has a page of their own.
struct PendingPeopleBanner: View {
    let items: [SuggestionItem]
    let phrase: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(items.count == 1 ? "1 person is waiting to be added" : "\(items.count) people are waiting to be added")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
            ForEach(items) { PendingSuggestionCard(item: $0, phrase: phrase) }
        }
    }
}

enum PendingPeople {
    static func waiting(_ items: [SuggestionItem], alreadyThere: (UUID) -> Bool) -> [SuggestionItem] {
        items.filter { item in
            guard !item.isIncoming, item.status != .approved, item.status != .declined,
                  let payload = item.payload, case .person(let person) = payload else { return false }
            return !alreadyThere(person.id)
        }
    }
}

/// A suggestion the relative sent, shown where the finished item will live.
struct PendingSuggestionCard: View {
    let item: SuggestionItem
    let phrase: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.status(item, phrase: phrase))
                .font(.caption.weight(.bold))
                .foregroundStyle(item.status == .approved ? Palette.sageInk : Palette.goldInk)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.payload?.summary ?? "Something you added")
                .font(.headline).foregroundStyle(Palette.ink)
            if !item.note.isEmpty {
                Text("“\(item.note)”").font(.subheadline).italic().foregroundStyle(Palette.muted)
            }
        }
        .cardStyle()
        .accessibilityElement(children: .combine)
    }

    static func status(_ item: SuggestionItem, phrase: String) -> String {
        switch item.status {
        case .approved: return "Approved"
        case .declined: return "Not added"
        case .failed: return "Didn't send"
        case .sent, .waiting: return "Waiting for \(phrase) to approve"
        }
    }
}
