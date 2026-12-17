import Foundation

/// Last names at birth and other last names (changes 41 to 45; second opinion in
/// /mnt/project-files/sinew/fable-maiden-names-opinion-2026-12-17.md).
enum PersonNames {
    static let maxOtherNames = 8
    static let maxNameLength = 60

    /// For comparing names: trimmed, case and accents ignored.
    static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func same(_ a: String, _ b: String) -> Bool { fold(a) == fold(b) }

    /// The last name at birth. The old field was free text, so "Linda Jones" for Linda gives "Jones".
    static func birthSurname(_ p: PersonData) -> String {
        let birth = p.birthName.trimmingCharacters(in: .whitespacesAndNewlines)
        let given = p.givenName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !given.isEmpty, birth.count > given.count else { return birth }
        let head = String(birth.prefix(given.count))
        let rest = birth.dropFirst(given.count)
        if same(head, given), rest.first?.isWhitespace == true {
            return rest.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return birth
    }

    /// "Jones" when it differs from the current last name, ignoring case and accents; nil otherwise (change 43).
    static func bornAs(_ p: PersonData) -> String? {
        let b = birthSurname(p)
        return b.isEmpty || same(b, p.familyName) ? nil : b
    }

    /// The other last names as they may be stored and shown: trimmed, at most 60 characters each, at most 8, no
    /// blanks, no repeats, and none equal to the current or birth last name (change 45, rule 3).
    static func clamp(_ names: [String], current: String = "", birth: String = "") -> [String] {
        var seen = Set([fold(current), fold(birth)].filter { !$0.isEmpty })
        var out: [String] = []
        for raw in names {
            let n = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty, seen.insert(fold(n)).inserted else { continue }
            out.append(n)
            if out.count == maxOtherNames { break }
        }
        return out
    }

    /// What to store when a record arrives: a missing field (an older build wrote it) keeps what is stored; an
    /// empty list clears (change 45, rule 2).
    static func merged(stored: [String], incoming: [String]?) -> [String] {
        incoming ?? stored
    }

    static func otherNames(_ p: PersonData) -> [String] {
        clamp(p.otherNames ?? [], current: p.familyName, birth: birthSurname(p))
    }

    /// Every last name the person has had (change 44).
    static func surnames(_ p: PersonData) -> [String] {
        ([p.familyName, birthSurname(p)] + otherNames(p)).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Search: the full name, or any last name the person has had, contains the text.
    static func matches(_ p: PersonData, search: String) -> Bool {
        let q = fold(search)
        guard !q.isEmpty else { return true }
        let full = fold([p.givenName, p.familyName].filter { !$0.isEmpty }.joined(separator: " "))
        return full.contains(q) || surnames(p).contains { fold($0).contains(q) }
    }

    /// The duplicate check: does any of the person's last names start with the typed one?
    static func surnameStarts(_ p: PersonData, with typed: String) -> Bool {
        let q = fold(typed)
        return q.isEmpty || surnames(p).contains { fold($0).hasPrefix(q) }
    }

    /// "Linda Harper, born Jones, also Carter": for the person page, the Family Book and VoiceOver.
    static func described(_ p: PersonData) -> String {
        var parts = [[p.givenName, p.familyName].filter { !$0.isEmpty }.joined(separator: " ")]
        if let b = bornAs(p) { parts.append("born \(b)") }
        let others = otherNames(p)
        if !others.isEmpty { parts.append("also \(others.joined(separator: ", "))") }
        return parts.joined(separator: ", ")
    }

    /// The last name to suggest when adding someone next to `anchor` (change 42). Parents and brothers or sisters
    /// were born with the anchor's birth surname; with none recorded, empty means "same as now", so the current
    /// last name is the guess. Children get the current one.
    static func suggestedSurname(for relation: AddRelation, anchor: PersonData) -> String {
        switch relation {
        case .parent, .sibling:
            let b = birthSurname(anchor)
            return b.isEmpty ? anchor.familyName : b
        case .child: return anchor.familyName
        case .partner: return ""
        }
    }

    /// What to store in the birth-name field from a quick add: nothing when it repeats the current last name.
    static func storedBirthName(_ typed: String, current: String) -> String {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || same(t, current) ? "" : t
    }
}
