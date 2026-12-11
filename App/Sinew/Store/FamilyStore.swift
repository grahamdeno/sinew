import Foundation
import SwiftData

/// Reads and writes family records as value payloads. The keeper's edits land here directly; received records from
/// the relay land here on relatives' phones; approved suggestions land here on the keeper's phone.
@MainActor
struct FamilyStore {
    let context: ModelContext

    func settings() -> FamilySettings? { try? context.fetch(FetchDescriptor<FamilySettings>()).first }
    func people() -> [Person] { (try? context.fetch(FetchDescriptor<Person>())) ?? [] }
    func relationships() -> [Relationship] { (try? context.fetch(FetchDescriptor<Relationship>())) ?? [] }
    func conditions() -> [Condition] { (try? context.fetch(FetchDescriptor<Condition>())) ?? [] }
    func stories() -> [Story] { (try? context.fetch(FetchDescriptor<Story>())) ?? [] }
    func photos() -> [PhotoItem] { (try? context.fetch(FetchDescriptor<PhotoItem>())) ?? [] }
    func documents() -> [DocumentItem] { (try? context.fetch(FetchDescriptor<DocumentItem>())) ?? [] }
    func members() -> [MemberProfile] { (try? context.fetch(FetchDescriptor<MemberProfile>())) ?? [] }
    func link() -> FamilyLink? { try? context.fetch(FetchDescriptor<FamilyLink>()).first }

    func person(_ id: UUID) -> Person? {
        try? context.fetch(FetchDescriptor<Person>(predicate: #Predicate { $0.id == id })).first
    }

    var graph: FamilyGraph { FamilyGraph(people: people().map(\.data), relationships: relationships().map(\.data)) }
    var policy: ScopePolicy { ScopePolicy(people: people().map(\.data)) }

    /// Every record this phone holds, as payloads, for the keeper's sync.
    func allPayloads() -> [RecordPayload] {
        var out: [RecordPayload] = []
        if let s = settings() { out.append(.settings(s.data)) }
        out += people().map { .person($0.data) }
        out += relationships().map { .relationship($0.data) }
        out += conditions().map { .condition($0.data) }
        out += stories().map { .story($0.data) }
        out += photos().map { .photo($0.data) }
        out += documents().map { .document($0.data) }
        out += members().map { .member(MemberData(memberID: $0.memberID, name: $0.name, role: $0.role, scopes: $0.scopes,
                                                  personID: $0.personID)) }
        return out
    }

    /// Inserts or updates a record; a deletion removes it.
    func apply(_ payload: RecordPayload) {
        switch payload {
        case .person(let d):
            if let p = person(d.id) { p.apply(d) } else { context.insert(Person(d)) }
        case .relationship(let d):
            let id = d.id
            if let r = try? context.fetch(FetchDescriptor<Relationship>(predicate: #Predicate { $0.id == id })).first { r.apply(d) }
            else { context.insert(Relationship(d)) }
        case .condition(let d):
            let id = d.id
            if let c = try? context.fetch(FetchDescriptor<Condition>(predicate: #Predicate { $0.id == id })).first { c.apply(d) }
            else { context.insert(Condition(d)) }
        case .story(let d):
            let id = d.id
            if let s = try? context.fetch(FetchDescriptor<Story>(predicate: #Predicate { $0.id == id })).first { s.apply(d) }
            else { context.insert(Story(d)) }
        case .photo(let d):
            let id = d.id
            if let p = try? context.fetch(FetchDescriptor<PhotoItem>(predicate: #Predicate { $0.id == id })).first { p.apply(d) }
            else { context.insert(PhotoItem(d)) }
        case .document(let d):
            let id = d.id
            if let p = try? context.fetch(FetchDescriptor<DocumentItem>(predicate: #Predicate { $0.id == id })).first { p.apply(d) }
            else { context.insert(DocumentItem(d)) }
        case .member(let d):
            let id = d.memberID
            if let m = try? context.fetch(FetchDescriptor<MemberProfile>(predicate: #Predicate { $0.memberID == id })).first {
                m.name = d.name; m.roleRaw = d.role.rawValue; m.scopesRaw = d.scopes.map(\.rawValue).joined(separator: ",")
                m.personID = d.personID
            } else {
                context.insert(MemberProfile(memberID: d.memberID, name: d.name, role: d.role, scopes: d.scopes, personID: d.personID))
            }
        case .settings(let d):
            if let s = settings() { s.apply(d) } else {
                let s = FamilySettings(familyName: d.familyName)
                s.apply(d)
                context.insert(s)
            }
        case .deletion(let type, let recordID):
            delete(type: type, recordID: recordID)
        }
        try? context.save()
    }

    func delete(type: RecordType, recordID: String) {
        let uuid = UUID(uuidString: recordID)
        switch type {
        case .person:
            guard let id = uuid, let p = person(id) else { return }
            // Remove the person's connections and health entries with them.
            for r in relationships() where r.fromID == id || r.toID == id { context.delete(r) }
            for c in conditions() where c.personID == id { context.delete(c) }
            context.delete(p)
        case .relationship:
            relationships().filter { $0.id == uuid }.forEach { context.delete($0) }
        case .condition:
            conditions().filter { $0.id == uuid }.forEach { context.delete($0) }
        case .story:
            for s in stories() where s.id == uuid {
                if let a = s.audioID { AttachmentStore.shared.remove(a) }
                context.delete(s)
            }
        case .photo:
            for p in photos() where p.id == uuid {
                AttachmentStore.shared.remove(p.attachmentID)
                context.delete(p)
            }
        case .document:
            for d in documents() where d.id == uuid {
                AttachmentStore.shared.remove(d.attachmentID)
                context.delete(d)
            }
        case .member:
            members().filter { "member-\($0.memberID)" == recordID }.forEach { context.delete($0) }
        case .settings:
            break
        }
        try? context.save()
    }

    /// Removes everything family-related from this phone, used when a relative leaves or is removed.
    func eraseSharedCopy() {
        for p in photos() { AttachmentStore.shared.remove(p.attachmentID) }
        for d in documents() { AttachmentStore.shared.remove(d.attachmentID) }
        for s in stories() { if let a = s.audioID { AttachmentStore.shared.remove(a) } }
        try? context.delete(model: Person.self)
        try? context.delete(model: Relationship.self)
        try? context.delete(model: Condition.self)
        try? context.delete(model: Story.self)
        try? context.delete(model: PhotoItem.self)
        try? context.delete(model: DocumentItem.self)
        try? context.delete(model: MemberProfile.self)
        try? context.delete(model: SyncRecord.self)
        try? context.delete(model: SyncedBlob.self)
        try? context.delete(model: SuggestionItem.self)
        try? context.delete(model: FamilyLink.self)
        try? context.delete(model: FamilySettings.self)
        try? context.save()
    }
}
