import Foundation

/// Decides which scope (and so which key) a record is sealed under. Sharing protocol 1.1: items touching both sides
/// are private; health for core people and minors is private unless the keeper shares it.
struct ScopePolicy {
    let people: [UUID: PersonData]
    var currentYear: Int = Calendar(identifier: .gregorian).component(.year, from: .now)

    init(people: [PersonData], currentYear: Int? = nil) {
        self.people = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let currentYear { self.currentYear = currentYear }
    }

    static func combine(_ scopes: [Scope]) -> Scope {
        let set = Set(scopes)
        if set.contains(.private) { return .private }
        if set.contains(.sideA) && set.contains(.sideB) { return .private }
        if set.contains(.sideA) { return .sideA }
        if set.contains(.sideB) { return .sideB }
        return .core
    }

    func scope(ofPerson id: UUID) -> Scope {
        guard let p = people[id] else { return .private }
        return scope(of: p)
    }

    func scope(of person: PersonData) -> Scope {
        if person.isPrivate { return .private }
        switch person.side {
        case .core: return .core
        case .sideA: return .sideA
        case .sideB: return .sideB
        }
    }

    func isMinor(_ person: PersonData) -> Bool {
        guard person.isLiving, let year = person.birthYear else { return false }
        return currentYear - year < 18
    }

    func scope(for payload: RecordPayload) -> Scope {
        switch payload {
        case .person(let d):
            return scope(of: d)
        case .relationship(let d):
            return Self.combine([scope(ofPerson: d.fromID), scope(ofPerson: d.toID)])
        case .condition(let d):
            guard let person = people[d.personID] else { return .private }
            switch d.sharing {
            case .keeperOnly: return .private
            case .shared: return scope(of: person)
            case .automatic:
                if person.side == .core || isMinor(person) { return .private }
                return scope(of: person)
            }
        case .story(let d):
            if d.isPrivate { return .private }
            return Self.combine(d.personIDs.map(scope(ofPerson:)))
        case .photo(let d):
            if d.isPrivate { return .private }
            return Self.combine(d.personIDs.map(scope(ofPerson:)))
        case .document(let d):
            // Medical documents stay with the keeper unless marked otherwise in a later build.
            if d.isPrivate || d.category == .medical { return .private }
            return Self.combine(d.personIDs.map(scope(ofPerson:)))
        case .member, .settings:
            return .core
        case .deletion:
            return .private
        }
    }

    /// The scopes a member with these grants can read.
    static func readable(by scopes: [Scope], role: Role) -> Set<Scope> {
        role == .keeper ? Set(Scope.allCases) : Set(scopes).subtracting([.private])
    }

    /// Plain words for "who can see this", shown on each item.
    static func audience(_ scope: Scope, settings: SettingsData) -> String {
        switch scope {
        case .core: return "Everyone in the family"
        case .sideA: return "Family on \(settings.sideAName)"
        case .sideB: return "Family on \(settings.sideBName)"
        case .private: return "Only you"
        }
    }
}
