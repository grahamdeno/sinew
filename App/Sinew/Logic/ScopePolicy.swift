import Foundation

/// Decides which scope (and so which key) a record is sealed under. Sharing protocol 1.2: items touching more than
/// one family line are private; health for core people and minors is private unless the keeper shares it.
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
        let lines = set.subtracting([.core])
        if lines.count > 1 { return .private }
        return lines.first ?? .core
    }

    func scope(ofPerson id: UUID) -> Scope {
        guard let p = people[id] else { return .private }
        return scope(of: p)
    }

    func scope(of person: PersonData) -> Scope {
        if person.isPrivate { return .private }
        return Scope(side: person.side)
    }

    /// A living person with no birth year, or born fewer than 19 years ago, counts as a minor, so nobody is treated
    /// as an adult early (CR-07). Turning adult never widens anything by itself: a move to a wider audience waits for
    /// the keeper (protocol 1.2, item 3).
    func isMinor(_ person: PersonData) -> Bool {
        guard person.isLiving else { return false }
        guard let year = person.birthYear else { return true }
        return currentYear - year < 19
    }

    /// Untagged items stay with the keeper until someone is tagged (CR-06).
    static func combineTagged(_ scopes: [Scope]) -> Scope { scopes.isEmpty ? .private : combine(scopes) }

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
            return Self.combineTagged(d.personIDs.map(scope(ofPerson:)))
        case .photo(let d):
            if d.isPrivate { return .private }
            return Self.combineTagged(d.personIDs.map(scope(ofPerson:)))
        case .document(let d):
            // Medical documents stay with the keeper unless marked otherwise in a later build.
            if d.isPrivate || d.category == .medical { return .private }
            return Self.combineTagged(d.personIDs.map(scope(ofPerson:)))
        case .member, .settings:
            return .core
        case .line(let d):
            return Scope(side: d.id)
        case .deletion:
            return .private
        }
    }

    /// The scopes a member with these grants can read. The keeper reads every line the family has.
    static func readable(by scopes: [Scope], role: Role, lines: [LineData] = []) -> Set<Scope> {
        role == .keeper ? Set(Scope.initial + lines.map { Scope(side: $0.id) })
                        : Set(scopes).subtracting([.private])
    }

    /// Why an item about these people is "Only you" when it is (protocol 1.2, item 3), or nil.
    func privateReason(for personIDs: [UUID]) -> String? {
        let lines = Set(personIDs.compactMap { people[$0] }.filter { !$0.isPrivate && $0.side.isLine }.map(\.side))
        return lines.count > 1 ? "It includes people from more than one family line, so only you can see it." : nil
    }

    /// Plain words for "who can see this", shown on each item.
    static func audience(_ scope: Scope, lines: [LineData]) -> String {
        if scope == .core { return "Everyone in the family" }
        if scope == .private { return "Only you" }
        let name = lines.first { Scope(side: $0.id) == scope }?.name ?? "Family line"
        return "Family on \(name)"
    }
}
