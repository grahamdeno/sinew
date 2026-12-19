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
    /// Family lines in display order, cleaned (names capped, colors clamped).
    func lines() -> [LineData] {
        ((try? context.fetch(FetchDescriptor<FamilyLine>())) ?? []).compactMap(\.data)
            .sorted { ($0.sortIndex, $0.name) < ($1.sortIndex, $1.name) }
    }
    func line(_ side: Side) -> FamilyLine? {
        let id = side.rawValue
        return try? context.fetch(FetchDescriptor<FamilyLine>(predicate: #Predicate { $0.id == id })).first
    }

    /// Moves a family made before protocol 1.2 onto line records: the two sides become the lines `sideA` and `sideB`
    /// with their old names, and any person on a line with no record gets a plain "Family line". Safe to run often.
    /// Returns true when an existing family was moved onto lines for the first time.
    @discardableResult
    func ensureLines() -> Bool {
        guard let s = settings() else { return false }
        let retired = Set(UserDefaults.standard.stringArray(forKey: "retiredLines") ?? [])
        var known = Set(lines().map(\.id))
        func add(_ d: LineData) { context.insert(FamilyLine(d.cleaned)); known.insert(d.id) }
        let migrating = known.isEmpty && retired.isEmpty
        if migrating {
            add(LineData(id: .sideA, name: s.sideAName.isEmpty ? "Mom's side" : s.sideAName, colorIndex: 0, sortIndex: 0))
            add(LineData(id: .sideB, name: s.sideBName.isEmpty ? "Dad's side" : s.sideBName, colorIndex: 1, sortIndex: 1))
        }
        for p in people() where p.side.isLine && !known.contains(p.side) && !retired.contains(p.side.rawValue) {
            add(LineData(id: p.side, name: "Family line", colorIndex: known.count, sortIndex: known.count))
        }
        try? context.save()
        return migrating
    }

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
        out += lines().map { .line($0) }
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
        case .line(let d):
            let d = d.cleaned
            if let l = line(d.id) { l.apply(d) } else { context.insert(FamilyLine(d)) }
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
        case .settings, .line:
            break // lines are retired with retireLine, never by a deletion record
        }
        try? context.save()
    }

    /// Removes an empty line from this phone. Refused while anyone or anything is still on it (protocol 1.2, item 6).
    @discardableResult
    func retireLine(_ side: Side) -> Bool {
        guard side.isLine, !people().contains(where: { $0.side == side }), let l = line(side) else { return false }
        context.delete(l)
        try? context.save()
        // Remembered so the line never comes back; the manifest's `retired` list takes it when sharing arrives.
        var retired = UserDefaults.standard.stringArray(forKey: "retiredLines") ?? []
        retired.append(side.rawValue)
        UserDefaults.standard.set(retired, forKey: "retiredLines")
        return true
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
        try? context.delete(model: FamilyLine.self)
        try? context.save()
    }
}
