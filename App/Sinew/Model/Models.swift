import Foundation
import SwiftData

@Model
final class FamilySettings {
    var familyName: String
    var sideAName: String
    var sideBName: String
    var keeperID: UUID?
    var createdAt: Date

    init(familyName: String, sideAName: String = "Mom's side", sideBName: String = "Dad's side", keeperID: UUID? = nil) {
        self.familyName = familyName
        self.sideAName = sideAName
        self.sideBName = sideBName
        self.keeperID = keeperID
        self.createdAt = .now
    }
}

/// A family line kept on this phone (protocol 1.2): its name and color. The keeper's phone always holds every line,
/// so names never depend on the relay.
@Model
final class FamilyLine {
    @Attribute(.unique) var id: String
    var name: String
    var colorIndex: Int
    var sortIndex: Int

    init(_ d: LineData) {
        id = d.id.rawValue; name = d.name; colorIndex = d.colorIndex; sortIndex = d.sortIndex
    }
    func apply(_ d: LineData) { name = d.name; colorIndex = d.colorIndex; sortIndex = d.sortIndex }
    var data: LineData? {
        Side(rawValue: id).map { LineData(id: $0, name: name, colorIndex: colorIndex, sortIndex: sortIndex).cleaned }
    }
}

@Model
final class Person {
    @Attribute(.unique) var id: UUID
    var givenName: String
    var familyName: String
    var birthName: String
    var birthYear: Int?
    var deathYear: Int?
    var datesApproximate: Bool
    var isLiving: Bool
    var birthPlace: String
    var notes: String
    /// Optional; used only for health patterns that depend on it. Empty means not recorded.
    var sexAtBirth: String
    var sideRaw: String
    var photoID: UUID?
    /// Keeper-only: never shared with relatives.
    var isPrivate: Bool = false
    /// Who supplied this, when it came from a relative's suggestion.
    var sourceName: String = ""
    /// Other last names (change 45). The default lets the on-device store upgrade without a migration step.
    var otherNames: [String] = []
    var createdAt: Date

    init(id: UUID = UUID(), givenName: String, familyName: String = "", birthName: String = "",
         birthYear: Int? = nil, deathYear: Int? = nil, datesApproximate: Bool = false, isLiving: Bool = true,
         birthPlace: String = "", notes: String = "", sexAtBirth: String = "", side: Side = .core) {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.birthName = birthName
        self.birthYear = birthYear
        self.deathYear = deathYear
        self.datesApproximate = datesApproximate
        self.isLiving = isLiving
        self.birthPlace = birthPlace
        self.notes = notes
        self.sexAtBirth = sexAtBirth
        self.sideRaw = side.rawValue
        self.createdAt = .now
    }

    var side: Side {
        get { Side(rawValue: sideRaw) ?? .core }
        set { sideRaw = newValue.rawValue }
    }

    var fullName: String {
        [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " ")
    }

    var initial: String { String(givenName.prefix(1)).uppercased() }

    var lifespan: String {
        let approx = datesApproximate ? "about " : ""
        switch (birthYear, deathYear, isLiving) {
        case let (b?, d?, _): return "\(approx)\(b)–\(d)"
        case let (b?, nil, true): return "b. \(approx)\(b)"
        case let (b?, nil, false): return "Born \(approx)\(b)"
        case let (nil, d?, _): return "d. \(approx)\(d)"
        default: return isLiving ? "" : "Deceased"
        }
    }

    /// Age at death, when both years are known.
    var ageAtDeath: Int? {
        guard let b = birthYear, let d = deathYear, d >= b else { return nil }
        return d - b
    }
}

@Model
final class Relationship {
    @Attribute(.unique) var id: UUID
    var fromID: UUID
    var toID: UUID
    var kindRaw: String
    var qualifierRaw: String
    /// Partners only: the partnership has ended. Added in build 1006; existing rows read as false.
    var ended: Bool = false

    init(id: UUID = UUID(), from: UUID, to: UUID, kind: RelationshipKind, qualifier: RelationshipQualifier = .biological) {
        self.id = id
        self.fromID = from
        self.toID = to
        self.kindRaw = kind.rawValue
        self.qualifierRaw = qualifier.rawValue
    }

    var kind: RelationshipKind { RelationshipKind(rawValue: kindRaw) ?? .parent }
    var qualifier: RelationshipQualifier { RelationshipQualifier(rawValue: qualifierRaw) ?? .biological }
}

@Model
final class Condition {
    @Attribute(.unique) var id: UUID
    var personID: UUID
    var name: String
    var categoryRaw: String
    var ageAtOnset: Int?
    var outcome: String
    var isCauseOfDeath: Bool
    var confidenceRaw: String
    var source: String
    /// See `HealthSharing`. Health for core people and minors is private unless the keeper chooses to share it.
    var sharingRaw: String = HealthSharing.automatic.rawValue
    var createdAt: Date

    init(id: UUID = UUID(), personID: UUID, name: String, category: ConditionCategory = .other, ageAtOnset: Int? = nil,
         outcome: String = "", isCauseOfDeath: Bool = false, confidence: Confidence = .reported, source: String = "") {
        self.id = id
        self.personID = personID
        self.name = name
        self.categoryRaw = category.rawValue
        self.ageAtOnset = ageAtOnset
        self.outcome = outcome
        self.isCauseOfDeath = isCauseOfDeath
        self.confidenceRaw = confidence.rawValue
        self.source = source
        self.createdAt = .now
    }

    var category: ConditionCategory {
        get { ConditionCategory(rawValue: categoryRaw) ?? .other }
        set { categoryRaw = newValue.rawValue }
    }
    var confidence: Confidence {
        get { Confidence(rawValue: confidenceRaw) ?? .reported }
        set { confidenceRaw = newValue.rawValue }
    }
    var sharing: HealthSharing {
        get { HealthSharing(rawValue: sharingRaw) ?? .automatic }
        set { sharingRaw = newValue.rawValue }
    }
}


@Model
final class Story {
    @Attribute(.unique) var id: UUID
    var title: String
    var body: String
    var kindRaw: String
    var audioID: UUID?
    var durationSeconds: Double
    /// Comma-separated person IDs this story is about.
    var personIDsRaw: String
    var author: String
    var periodLabel: String
    var isPrivate: Bool = false
    var createdAt: Date

    init(id: UUID = UUID(), title: String, body: String = "", kind: StoryKind = .written, audioID: UUID? = nil,
         durationSeconds: Double = 0, personIDs: [UUID] = [], author: String = "", periodLabel: String = "") {
        self.id = id
        self.title = title
        self.body = body
        self.kindRaw = kind.rawValue
        self.audioID = audioID
        self.durationSeconds = durationSeconds
        self.personIDsRaw = IDList.encode(personIDs)
        self.author = author
        self.periodLabel = periodLabel
        self.createdAt = .now
    }

    var kind: StoryKind { StoryKind(rawValue: kindRaw) ?? .written }
    var personIDs: [UUID] {
        get { IDList.decode(personIDsRaw) }
        set { personIDsRaw = IDList.encode(newValue) }
    }
}

@Model
final class PhotoItem {
    @Attribute(.unique) var id: UUID
    var attachmentID: UUID
    var caption: String
    var whenLabel: String
    var whenApproximate: Bool
    var place: String
    var personIDsRaw: String
    var isPrivate: Bool = false
    var sourceName: String = ""
    var createdAt: Date

    init(id: UUID = UUID(), attachmentID: UUID, caption: String = "", whenLabel: String = "", whenApproximate: Bool = true,
         place: String = "", personIDs: [UUID] = []) {
        self.id = id
        self.attachmentID = attachmentID
        self.caption = caption
        self.whenLabel = whenLabel
        self.whenApproximate = whenApproximate
        self.place = place
        self.personIDsRaw = IDList.encode(personIDs)
        self.createdAt = .now
    }

    var personIDs: [UUID] {
        get { IDList.decode(personIDsRaw) }
        set { personIDsRaw = IDList.encode(newValue) }
    }
}

enum IDList {
    static func encode(_ ids: [UUID]) -> String { ids.map(\.uuidString).joined(separator: ",") }
    static func decode(_ raw: String) -> [UUID] {
        raw.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
    }
}

/// A scanned or imported document in the vault. Stored sealed, like photos.
@Model
final class DocumentItem {
    @Attribute(.unique) var id: UUID
    var attachmentID: UUID
    var title: String
    var categoryRaw: String
    var yearLabel: String
    var personIDsRaw: String
    var pageCount: Int
    var isPrivate: Bool = false
    var createdAt: Date

    init(id: UUID = UUID(), attachmentID: UUID, title: String, category: DocumentCategory = .other) {
        self.id = id
        self.attachmentID = attachmentID
        self.title = title
        self.categoryRaw = category.rawValue
        self.yearLabel = ""
        self.personIDsRaw = ""
        self.pageCount = 1
        self.createdAt = .now
    }

    var category: DocumentCategory {
        get { DocumentCategory(rawValue: categoryRaw) ?? .other }
        set { categoryRaw = newValue.rawValue }
    }
    var personIDs: [UUID] {
        get { IDList.decode(personIDsRaw) }
        set { personIDsRaw = IDList.encode(newValue) }
    }
}

// MARK: Sharing state (local only)

/// This device's link to a shared family. One per device in build 1.
@Model
final class FamilyLink {
    var familyID: String
    /// SHA-256 hex of the founding keeper's signing key, pinned from the invite or this device.
    var pin: String
    var roleRaw: String
    var scopesRaw: String
    var manifestVersion: Int
    /// The verified manifest chain as stored on the relay, JSON array of signed objects.
    var chainData: Data
    var lastSync: Date?
    var lastError: String
    /// Everything else sharing remembers (SharingState as JSON), kept here rather than in UserDefaults (CR-21).
    /// Added in build 0.1 (1009); a new column with a default, so existing stores migrate on their own.
    var stateData: Data = Data()

    init(familyID: String, pin: String, role: Role, scopes: [Scope]) {
        self.familyID = familyID
        self.pin = pin
        self.roleRaw = role.rawValue
        self.scopesRaw = scopes.map(\.rawValue).joined(separator: ",")
        self.manifestVersion = 0
        self.chainData = Data("[]".utf8)
        self.lastError = ""
    }

    var role: Role {
        get { Role(rawValue: roleRaw) ?? .viewer }
        set { roleRaw = newValue.rawValue }
    }
    var scopes: [Scope] {
        get { scopesRaw.split(separator: ",").compactMap { Scope(rawValue: String($0)) } }
        set { scopesRaw = newValue.map(\.rawValue).joined(separator: ",") }
    }
}

/// A family member's display name, kept as a record (never in the manifest).
@Model
final class MemberProfile {
    @Attribute(.unique) var memberID: String
    var name: String
    var roleRaw: String
    var scopesRaw: String
    var personID: UUID?
    var joinedAt: Date

    init(memberID: String, name: String, role: Role, scopes: [Scope], personID: UUID? = nil) {
        self.memberID = memberID
        self.name = name
        self.roleRaw = role.rawValue
        self.scopesRaw = scopes.map(\.rawValue).joined(separator: ",")
        self.personID = personID
        self.joinedAt = .now
    }

    var role: Role { Role(rawValue: roleRaw) ?? .viewer }
    var scopes: [Scope] { scopesRaw.split(separator: ",").compactMap { Scope(rawValue: String($0)) } }
}

/// What this device last sent or received for one record.
@Model
final class SyncRecord {
    @Attribute(.unique) var key: String
    var recordID: String
    var scopeRaw: String
    var rev: Int
    var payloadHash: String

    init(recordID: String, scope: Scope, rev: Int, payloadHash: String) {
        self.key = "\(scope.rawValue)/\(recordID)"
        self.recordID = recordID
        self.scopeRaw = scope.rawValue
        self.rev = rev
        self.payloadHash = payloadHash
    }

    var scope: Scope { Scope(rawValue: scopeRaw) ?? .private }
}

/// The relay blob that carries a local attachment.
@Model
final class SyncedBlob {
    @Attribute(.unique) var attachmentID: UUID
    var blobID: String
    var fileKey: Data
    var size: Int

    init(attachmentID: UUID, ref: BlobRef) {
        self.attachmentID = attachmentID
        self.blobID = ref.blobID
        self.fileKey = ref.fileKey
        self.size = ref.size
    }

    var ref: BlobRef { BlobRef(blobID: blobID, fileKey: fileKey, size: size) }
}

/// A suggestion: incoming (on the keeper's phone) or sent (on a relative's phone).
@Model
final class SuggestionItem {
    @Attribute(.unique) var suggestionID: String
    var isIncoming: Bool
    var authorMemberID: String
    var authorName: String
    var payloadData: Data
    var note: String
    var statusRaw: String
    var createdAt: Date

    init(suggestionID: String, isIncoming: Bool, authorMemberID: String, authorName: String, payload: RecordPayload,
         note: String, createdAt: Date = .now) {
        self.suggestionID = suggestionID
        self.isIncoming = isIncoming
        self.authorMemberID = authorMemberID
        self.authorName = authorName
        self.payloadData = (try? WireJSON.encode(payload)) ?? Data()
        self.note = note
        self.statusRaw = SuggestionStatus.waiting.rawValue
        self.createdAt = createdAt
    }

    var payload: RecordPayload? { try? WireJSON.decode(RecordPayload.self, payloadData) }
    var status: SuggestionStatus {
        get { SuggestionStatus(rawValue: statusRaw) ?? .waiting }
        set { statusRaw = newValue.rawValue }
    }
}

enum SuggestionStatus: String, Codable { case waiting, sent, approved, declined, failed }

enum SinewSchema {
    static let models: [any PersistentModel.Type] = [
        FamilySettings.self, FamilyLine.self, Person.self, Relationship.self, Condition.self, Story.self, PhotoItem.self, DocumentItem.self,
        FamilyLink.self, MemberProfile.self, SyncRecord.self, SyncedBlob.self, SuggestionItem.self,
    ]
}
