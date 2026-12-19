import Foundation

/// The plaintext inside a record envelope or a suggestion. Also used as the editing draft for every screen, so the
/// same value is saved locally, sent to relatives, or proposed to the keeper.
struct PersonData: Codable, Equatable {
    var id: UUID = UUID()
    var givenName = ""
    var familyName = ""
    var birthName = ""
    var birthYear: Int?
    var deathYear: Int?
    var datesApproximate = false
    var isLiving = true
    var birthPlace = ""
    var notes = ""
    var sexAtBirth = ""
    var side: Side = .core
    var isPrivate = false
    var sourceName = ""
    /// Other last names (change 45). Optional so records, suggestions and backups made before this field decode as
    /// "not stated" (nil), which never erases what is stored. New builds always write it, so an empty list clears.
    var otherNames: [String]? = []
}

struct RelationshipData: Codable, Equatable {
    var id: UUID = UUID()
    var fromID: UUID
    var toID: UUID
    var kind: RelationshipKind
    var qualifier: RelationshipQualifier = .biological
    /// Partners only: the partnership has ended (divorced, separated or widowed). Written only when true, so
    /// records made before this field existed keep exactly the same bytes.
    var ended = false

    enum CodingKeys: String, CodingKey { case id, fromID, toID, kind, qualifier, ended }

    init(id: UUID = UUID(), fromID: UUID, toID: UUID, kind: RelationshipKind,
         qualifier: RelationshipQualifier = .biological, ended: Bool = false) {
        self.id = id; self.fromID = fromID; self.toID = toID; self.kind = kind; self.qualifier = qualifier; self.ended = ended
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        fromID = try c.decode(UUID.self, forKey: .fromID)
        toID = try c.decode(UUID.self, forKey: .toID)
        kind = try c.decode(RelationshipKind.self, forKey: .kind)
        qualifier = try c.decodeIfPresent(RelationshipQualifier.self, forKey: .qualifier) ?? .biological
        ended = try c.decodeIfPresent(Bool.self, forKey: .ended) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(fromID, forKey: .fromID)
        try c.encode(toID, forKey: .toID)
        try c.encode(kind, forKey: .kind)
        try c.encode(qualifier, forKey: .qualifier)
        if ended { try c.encode(true, forKey: .ended) }
    }
}

struct ConditionData: Codable, Equatable {
    var id: UUID = UUID()
    var personID: UUID
    var name = ""
    var category: ConditionCategory = .other
    var ageAtOnset: Int?
    var outcome = ""
    var isCauseOfDeath = false
    var confidence: Confidence = .reported
    var source = ""
    var sharing: HealthSharing = .automatic
}

struct StoryData: Codable, Equatable {
    var id: UUID = UUID()
    var title = ""
    var body = ""
    var kind: StoryKind = .written
    var audioID: UUID?
    var durationSeconds: Double = 0
    var personIDs: [UUID] = []
    var author = ""
    var periodLabel = ""
    var isPrivate = false
    /// Filled in only on the wire: where relatives fetch the recording.
    var audioBlob: BlobRef?
}

struct PhotoData: Codable, Equatable {
    var id: UUID = UUID()
    var attachmentID: UUID = UUID()
    var caption = ""
    var whenLabel = ""
    var whenApproximate = true
    var place = ""
    var personIDs: [UUID] = []
    var isPrivate = false
    var sourceName = ""
    var blob: BlobRef?
}

struct DocumentData: Codable, Equatable {
    var id: UUID = UUID()
    var attachmentID: UUID = UUID()
    var title = ""
    var category: DocumentCategory = .other
    var yearLabel = ""
    var personIDs: [UUID] = []
    var pageCount = 1
    var isPrivate = false
    var blob: BlobRef?
}

struct MemberData: Codable, Equatable {
    var memberID: String
    var name: String
    var role: Role
    var scopes: [Scope]
    var personID: UUID?
}

struct SettingsData: Codable, Equatable {
    var familyName: String
    /// Read from records written before protocol 1.2, never written now (line names live in `line` records).
    var sideAName: String?
    var sideBName: String?

    init(familyName: String) { self.familyName = familyName }

    enum CodingKeys: String, CodingKey { case familyName, sideAName, sideBName }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        familyName = try c.decode(String.self, forKey: .familyName)
        sideAName = try c.decodeIfPresent(String.self, forKey: .sideAName)
        sideBName = try c.decodeIfPresent(String.self, forKey: .sideBName)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(familyName, forKey: .familyName)
    }
}

enum RecordType: String, Codable {
    case person, relationship, condition, story, photo, document, member, settings, line
}

/// `type` travels inside the ciphertext (protocol 1.1, item 11).
enum RecordPayload: Codable, Equatable {
    case person(PersonData)
    case relationship(RelationshipData)
    case condition(ConditionData)
    case story(StoryData)
    case photo(PhotoData)
    case document(DocumentData)
    case member(MemberData)
    case settings(SettingsData)
    case line(LineData)
    case deletion(type: RecordType, recordID: String)

    static let settingsRecordID = "settings"
    /// Every line's name record has this ID; the envelope's scope says which line (protocol 1.2, item 4).
    static let lineRecordID = "line"

    var recordID: String {
        switch self {
        case .person(let d): return d.id.uuidString
        case .relationship(let d): return d.id.uuidString
        case .condition(let d): return d.id.uuidString
        case .story(let d): return d.id.uuidString
        case .photo(let d): return d.id.uuidString
        case .document(let d): return d.id.uuidString
        case .member(let d): return "member-\(d.memberID)"
        case .settings: return Self.settingsRecordID
        case .line: return Self.lineRecordID
        case .deletion(_, let id): return id
        }
    }

    var type: RecordType {
        switch self {
        case .person: return .person
        case .relationship: return .relationship
        case .condition: return .condition
        case .story: return .story
        case .photo: return .photo
        case .document: return .document
        case .member: return .member
        case .settings: return .settings
        case .line: return .line
        case .deletion(let t, _): return t
        }
    }

    var isDeletion: Bool { if case .deletion = self { return true } else { return false } }

    /// Plain words for the inbox, never shown to the relay.
    var summary: String {
        switch self {
        case .person(let d): return [d.givenName, d.familyName].filter { !$0.isEmpty }.joined(separator: " ")
        case .relationship: return "A family connection"
        case .condition(let d): return d.name
        case .story(let d): return d.title.isEmpty ? "A story" : d.title
        case .photo(let d): return d.caption.isEmpty ? "A photo" : d.caption
        case .document(let d): return d.title.isEmpty ? "A document" : d.title
        case .member(let d): return d.name
        case .settings(let d): return d.familyName
        case .line(let d): return d.name
        case .deletion: return "Remove an item"
        }
    }

    var kindLabel: String {
        switch type {
        case .person: return "Person"
        case .relationship: return "Connection"
        case .condition: return "Health"
        case .story: return "Story"
        case .photo: return "Photo"
        case .document: return "Paper"
        case .member: return "Member"
        case .settings: return "Family"
        case .line: return "Family line"
        }
    }

    private enum CodingKeys: String, CodingKey { case type, data, deleted, recordID }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(RecordType.self, forKey: .type)
        let recordID = try c.decodeIfPresent(String.self, forKey: .recordID)
        // Protocol 1.2, item 4: a line record lives only at record ID "line", nothing else lives there, and a line
        // is never deleted by a record (it is retired in the manifest).
        let bad = DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "Bad line record"))
        if try c.decodeIfPresent(Bool.self, forKey: .deleted) == true {
            guard let recordID, type != .line, recordID != Self.lineRecordID else { throw bad }
            self = .deletion(type: type, recordID: recordID)
            return
        }
        if (type == .line) != (recordID == Self.lineRecordID) && recordID != nil { throw bad }
        if type == .line && recordID == nil { throw bad }
        switch type {
        case .person: self = .person(try c.decode(PersonData.self, forKey: .data))
        case .relationship: self = .relationship(try c.decode(RelationshipData.self, forKey: .data))
        case .condition: self = .condition(try c.decode(ConditionData.self, forKey: .data))
        case .story: self = .story(try c.decode(StoryData.self, forKey: .data))
        case .photo: self = .photo(try c.decode(PhotoData.self, forKey: .data))
        case .document: self = .document(try c.decode(DocumentData.self, forKey: .data))
        case .member: self = .member(try c.decode(MemberData.self, forKey: .data))
        case .settings: self = .settings(try c.decode(SettingsData.self, forKey: .data))
        case .line: self = .line(try c.decode(LineData.self, forKey: .data).cleaned)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(recordID, forKey: .recordID)
        switch self {
        case .person(let d): try c.encode(d, forKey: .data)
        case .relationship(let d): try c.encode(d, forKey: .data)
        case .condition(let d): try c.encode(d, forKey: .data)
        case .story(let d): try c.encode(d, forKey: .data)
        case .photo(let d): try c.encode(d, forKey: .data)
        case .document(let d): try c.encode(d, forKey: .data)
        case .member(let d): try c.encode(d, forKey: .data)
        case .settings(let d): try c.encode(d, forKey: .data)
        case .line(let d): try c.encode(d, forKey: .data)
        case .deletion: try c.encode(true, forKey: .deleted)
        }
    }

    /// Whether this record is the suggestion the relative sent, ignoring fields only the person who shares can set
    /// (who sees it, and the name credited as the source). Used so a relative's phone can tell an approval from a
    /// suggestion that is still waiting. It does not talk to the relay.
    func reflects(_ suggested: RecordPayload) -> Bool {
        switch (self, suggested) {
        case (.person(let current), .person(let want)):
            return current.id == want.id && current.givenName == want.givenName && current.familyName == want.familyName
                && current.birthName == want.birthName && current.birthYear == want.birthYear && current.deathYear == want.deathYear
                && current.datesApproximate == want.datesApproximate && current.isLiving == want.isLiving
                && current.birthPlace == want.birthPlace && current.notes == want.notes && current.sexAtBirth == want.sexAtBirth
                && Self.otherNamesMatch(current, want)
        case (.relationship(let current), .relationship(let want)):
            return current == want
        case (.condition(let current), .condition(let want)):
            return current.id == want.id && current.personID == want.personID && current.name == want.name
                && current.category == want.category && current.ageAtOnset == want.ageAtOnset && current.outcome == want.outcome
                && current.isCauseOfDeath == want.isCauseOfDeath && current.confidence == want.confidence
        case (.story(let current), .story(let want)):
            return current.id == want.id && current.title == want.title && current.body == want.body && current.kind == want.kind
                && current.audioID == want.audioID && current.durationSeconds == want.durationSeconds
                && current.personIDs == want.personIDs && current.periodLabel == want.periodLabel
        case (.photo(let current), .photo(let want)):
            return current.id == want.id && current.attachmentID == want.attachmentID && current.caption == want.caption
                && current.whenLabel == want.whenLabel && current.whenApproximate == want.whenApproximate
                && current.place == want.place && current.personIDs == want.personIDs
        case (.document(let current), .document(let want)):
            return current.id == want.id && current.attachmentID == want.attachmentID && current.title == want.title
                && current.category == want.category && current.yearLabel == want.yearLabel
                && current.personIDs == want.personIDs && current.pageCount == want.pageCount
        case (.line(let current), .line(let want)):
            return current == want
        case (.settings(let current), .settings(let want)):
            return current.familyName == want.familyName
        case (.member(let current), .member(let want)):
            return current == want
        default:
            return false
        }
    }

    /// A suggestion that doesn't state other last names must not look different from a record that has them.
    private static func otherNamesMatch(_ current: PersonData, _ want: PersonData) -> Bool {
        if want.otherNames == nil || current.otherNames == nil { return true }
        let birth = PersonNames.birthSurname(want)
        return PersonNames.clamp(current.otherNames ?? [], current: current.familyName, birth: birth)
            == PersonNames.clamp(want.otherNames ?? [], current: want.familyName, birth: birth)
    }
}
