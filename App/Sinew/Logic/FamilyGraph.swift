import Foundation

/// Read-only views over people and relationships: parents, children, generations and blood relatives.
struct FamilyGraph {
    let people: [UUID: PersonData]
    let relationships: [RelationshipData]

    init(people: [PersonData], relationships: [RelationshipData]) {
        self.people = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.relationships = relationships
    }

    func parents(of id: UUID, biologicalOnly: Bool = false) -> [UUID] {
        relationships.filter { $0.kind == .parent && $0.toID == id && (!biologicalOnly || $0.qualifier.countsForHealth) }
            .map(\.fromID).filter { people[$0] != nil }
    }

    func children(of id: UUID, biologicalOnly: Bool = false) -> [UUID] {
        relationships.filter { $0.kind == .parent && $0.fromID == id && (!biologicalOnly || $0.qualifier.countsForHealth) }
            .map(\.toID).filter { people[$0] != nil }
    }

    func partners(of id: UUID) -> [UUID] {
        relationships.filter { $0.kind == .spouse && ($0.fromID == id || $0.toID == id) }
            .map { $0.fromID == id ? $0.toID : $0.fromID }.filter { people[$0] != nil }
    }

    /// Brothers and sisters: people who share a parent who isn't a step-parent. Step-siblings are not included.
    func siblings(of id: UUID) -> [UUID] {
        let ps = Set(familyParents(of: id))
        guard !ps.isEmpty else { return [] }
        return Array(Set(ps.flatMap { familyChildren(of: $0) }).subtracting([id]))
    }

    /// Parents other than step-parents (biological, adoptive and foster).
    func familyParents(of id: UUID) -> [UUID] {
        relationships.filter { $0.kind == .parent && $0.toID == id && $0.qualifier != .step }
            .map(\.fromID).filter { people[$0] != nil }
    }

    private func familyChildren(of id: UUID) -> [UUID] {
        relationships.filter { $0.kind == .parent && $0.fromID == id && $0.qualifier != .step }
            .map(\.toID).filter { people[$0] != nil }
    }

    /// Siblings who share only one of two recorded parents.
    func isHalfSibling(_ a: UUID, _ b: UUID) -> Bool {
        let pa = Set(familyParents(of: a)), pb = Set(familyParents(of: b))
        // Both need two recorded parents; a missing second parent isn't evidence of a half-sibling.
        return !pa.isDisjoint(with: pb) && pa != pb && pa.count >= 2 && pb.count >= 2
    }

    /// Whether a partnership between two people has ended.
    func partnershipEnded(_ a: UUID, _ b: UUID) -> Bool {
        relationships.contains { $0.kind == .spouse && $0.ended && Set([$0.fromID, $0.toID]) == Set([a, b]) }
    }

    func currentPartners(of id: UUID) -> [UUID] { partners(of: id).filter { !partnershipEnded(id, $0) } }

    /// The other non-step parent of a child, besides `parent`, if recorded.
    func otherParent(of child: UUID, besides parent: UUID) -> UUID? {
        familyParents(of: child).first { $0 != parent }
    }

    /// Generation of every connected person relative to `root`: parents -1, children +1, partners the same.
    func generations(from root: UUID) -> [UUID: Int] {
        var result: [UUID: Int] = [root: 0]
        var queue = [root]
        while !queue.isEmpty {
            let id = queue.removeFirst()
            let g = result[id]!
            let next = parents(of: id).map { ($0, g - 1) } + children(of: id).map { ($0, g + 1) } + partners(of: id).map { ($0, g) }
            for (other, gen) in next where result[other] == nil {
                result[other] = gen
                queue.append(other)
            }
        }
        // People not connected yet go on their own row below the root, so they still show.
        for id in people.keys where result[id] == nil { result[id] = 99 }
        return result
    }

    /// Biological ancestors with their distance (parent 1, grandparent 2...).
    func ancestors(of id: UUID) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        var frontier = [(id, 0)]
        while !frontier.isEmpty {
            let (current, depth) = frontier.removeFirst()
            for parent in parents(of: current, biologicalOnly: true) where result[parent] == nil {
                result[parent] = depth + 1
                frontier.append((parent, depth + 1))
            }
        }
        return result
    }

    /// Biological descendants with their distance.
    func descendants(of id: UUID) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        var frontier = [(id, 0)]
        while !frontier.isEmpty {
            let (current, depth) = frontier.removeFirst()
            for child in children(of: current, biologicalOnly: true) where result[child] == nil {
                result[child] = depth + 1
                frontier.append((child, depth + 1))
            }
        }
        return result
    }

    /// Blood relatives of `root` and the degree of each (1: parent, sibling, child; 2: grandparent, aunt or uncle,
    /// half-sibling, grandchild; 3: cousin, great-grandparent...). Uses biological links only.
    func bloodRelatives(of root: UUID) -> [UUID: Int] {
        var degree: [UUID: Int] = [:]
        func note(_ id: UUID, _ d: Int) {
            guard id != root else { return }
            if let existing = degree[id] { degree[id] = min(existing, d) } else { degree[id] = d }
        }
        for (child, depth) in descendants(of: root) { note(child, depth) }
        let ancestors = ancestors(of: root)
        for (ancestor, up) in ancestors {
            note(ancestor, up)
            for (relative, down) in descendants(of: ancestor) where ancestors[relative] == nil && relative != root {
                // Collateral relatives (siblings, aunts, cousins) are counted as through a shared couple:
                // sibling 1, aunt or uncle 2, cousin 3.
                note(relative, up + down - 1)
            }
        }
        // Half-siblings (one biological parent shared, when both of mine are known) are second degree.
        let myParents = Set(parents(of: root, biologicalOnly: true))
        if myParents.count >= 2 {
            for sib in Set(myParents.flatMap { children(of: $0, biologicalOnly: true) }) where sib != root {
                if !Set(parents(of: sib, biologicalOnly: true)).isSuperset(of: myParents) { degree[sib] = 2 }
            }
        }
        return degree
    }

    /// Which line a blood relative is on, from the root's point of view.
    func line(of id: UUID) -> Side { people[id]?.side ?? .core }
}

/// A health pattern: at least two blood relatives with conditions in the same category.
struct HealthPattern: Equatable, Identifiable {
    var category: ConditionCategory
    var relativeIDs: [UUID]
    var firstDegreeCount: Int
    var earliestOnset: Int?
    var sides: Set<Side>
    var id: String { category.rawValue }
}

enum HealthPatterns {
    static let minimumRelatives = 2

    static func find(for root: UUID, graph: FamilyGraph, conditions: [ConditionData]) -> [HealthPattern] {
        let relatives = graph.bloodRelatives(of: root)
        var byCategory: [ConditionCategory: [ConditionData]] = [:]
        for c in conditions where relatives[c.personID] != nil && c.category != .other {
            byCategory[c.category, default: []].append(c)
        }
        return byCategory.compactMap { category, list -> HealthPattern? in
            let ids = Array(Set(list.map(\.personID)))
            guard ids.count >= minimumRelatives else { return nil }
            return HealthPattern(category: category,
                                 relativeIDs: ids.sorted { $0.uuidString < $1.uuidString },
                                 firstDegreeCount: ids.filter { relatives[$0] == 1 }.count,
                                 earliestOnset: list.compactMap(\.ageAtOnset).min(),
                                 sides: Set(ids.map { graph.line(of: $0) }))
        }
        .sorted { ($0.firstDegreeCount, $0.relativeIDs.count) > ($1.firstDegreeCount, $1.relativeIDs.count) }
    }

    /// Wording avoids diagnosis or risk claims (App Store guideline 1.4.1).
    static func sentence(_ p: HealthPattern, settings: SettingsData) -> String {
        let n = p.relativeIDs.count
        var s = "\(n) relatives recorded \(p.category.label.lowercased()) conditions"
        if p.firstDegreeCount > 0 { s += ", \(p.firstDegreeCount) of them close family" }
        if let onset = p.earliestOnset { s += ". Earliest noted age: \(onset)" }
        return s + ". Worth mentioning to your doctor."
    }
}
