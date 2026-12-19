import Foundation

/// How a new person relates to the person they are added from.
enum AddRelation: String, CaseIterable, Identifiable {
    case parent, partner, child, sibling
    var id: String { rawValue }
    var label: String {
        switch self {
        case .parent: return "Parent"
        case .partner: return "Partner"
        case .child: return "Child"
        case .sibling: return "Brother or sister"
        }
    }
    var symbol: String {
        switch self {
        case .parent: return "arrow.up.circle"
        case .partner: return "heart.circle"
        case .child: return "arrow.down.circle"
        case .sibling: return "arrow.left.and.right.circle"
        }
    }
}

/// A name typed in quickly. Only the first name is required.
struct QuickPerson: Equatable {
    var givenName = ""
    var familyName = ""
    /// Last name at birth, asked when adding a partner or parent (change 41). Empty means the same as now.
    var birthName = ""
    var birthYear: Int?
    var deathYear: Int?
    var isLiving = true

    var isEmpty: Bool { givenName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Extra links made in the same step, so nobody has to connect people afterwards.
struct AddOptions: Equatable {
    var side: Side
    /// Keeper only, shared with no one.
    var isPrivate = false
    /// Adding a second parent: record them as the partner of the parent already there.
    var partnerOfOtherParent = true
    /// Adding a parent: also a parent of the person's recorded siblings.
    var parentOfSiblings = true
    /// Adding a child: their other parent (one of the person's partners), or nil when not recorded.
    var otherParentID: UUID?
    /// Adding a partner: also a parent of the person's children who have only one parent recorded.
    var parentOfChildren = false
    /// Adding a partner: a step-parent of the person's children who already have two parents.
    var stepParentOfChildren = true
    /// Adding a partner: the partnership has ended.
    var ended = false
    /// Adding a child: the person's other current partners become the child's step-parents.
    var stepParentsFromPartners = true
    var qualifier: RelationshipQualifier = .biological
    /// A family line to make in the same step (for example "Claire's family"), used when `side` is its ID.
    var newLine: LineData? = nil
}

/// Turns "add these people as X's parents/partner/children/siblings" into person and relationship records,
/// already linked, with each person's family line chosen from where they were added. Pure logic, no storage.
struct FamilyBuilder {
    let graph: FamilyGraph
    /// The keeper's own person, the centre of the tree.
    let rootID: UUID?
    /// The family's lines. Empty means the two starting lines only.
    var lines: [LineData] = []

    init(graph: FamilyGraph, rootID: UUID?, lines: [LineData] = []) {
        self.graph = graph; self.rootID = rootID; self.lines = lines
    }

    /// Line IDs in display order; the two starting lines when none are known.
    private var lineIDs: [Side] { lines.isEmpty ? [.sideA, .sideB] : lines.map(\.id) }
    private var canAddLine: Bool { max(lines.count, 2) < LineData.maxLines }

    static let unknownParentName = "Unknown parent"
    /// Stand-ins for the two starting lines when the caller passes none.
    static let startingLines = [LineData(id: .sideA, name: "Mom's side", colorIndex: 0, sortIndex: 0),
                                LineData(id: .sideB, name: "Dad's side", colorIndex: 1, sortIndex: 1)]

    // MARK: Family line

    /// Where a new relative goes: a family line, or keeper-only when no line fits without showing one family's
    /// people to the other (review: brothers must never see the partner's family).
    struct Placement: Equatable {
        var side: Side
        var isPrivate = false
        /// Set when the placement is a line that doesn't exist yet.
        var newLine: LineData? = nil
    }

    /// The most likely placement for a new relative. Shown in the form so it can be changed.
    func suggestedPlacement(for relation: AddRelation, of anchor: PersonData) -> Placement {
        if anchor.isPrivate { return Placement(side: anchor.side, isPrivate: true) }
        if anchor.side != .core { return Placement(side: anchor.side) }
        let isRoot = anchor.id == rootID
        let isRootsPartner = rootID.map { graph.partners(of: $0).contains(anchor.id) } ?? false
        let isRootsSibling = isSiblingOfRoot(anchor.id)
        let isRootsChild = rootID.map { graph.children(of: $0).contains(anchor.id) } ?? false
        switch relation {
        case .partner, .child:
            // Partners and children of the keeper's immediate family are immediate family.
            if isRoot || isRootsPartner || isRootsSibling || isRootsChild { return Placement(side: .core) }
            return Placement(side: .core, isPrivate: true)
        case .sibling:
            if isRoot || isRootsSibling || isRootsChild { return Placement(side: .core) }
            // The partner's brothers and sisters belong with the partner's parents.
            if isRootsPartner { return partnersFamily(of: anchor.id) }
            return Placement(side: .core, isPrivate: true)
        case .parent:
            if isRoot || isRootsSibling { return nextSideForRootParent() }
            if isRootsPartner { return partnersFamily(of: anchor.id) }
            // A parent of the keeper's child is the keeper's partner or another immediate-family parent.
            if isRootsChild { return Placement(side: .core) }
            return Placement(side: .core, isPrivate: true)
        }
    }

    /// Kept for callers that only need the line.
    func suggestedSide(for relation: AddRelation, of anchor: PersonData) -> Side {
        suggestedPlacement(for: relation, of: anchor).side
    }

    private func isSiblingOfRoot(_ id: UUID) -> Bool {
        guard let rootID else { return false }
        return graph.siblings(of: rootID).contains(id)
    }

    private func rootParentSides() -> [Side] {
        guard let rootID else { return [] }
        return graph.parents(of: rootID).compactMap { graph.people[$0] }
            .filter { !$0.isPrivate && $0.side != .core }.map(\.side)
    }

    /// The keeper's own parents' lines: the first two lines not holding a partner's family.
    private var rootLines: [Side] {
        let taken = partnersFamilySides()
        return Array(lineIDs.filter { !taken.contains($0) }.prefix(2))
    }

    /// First parent goes on the first line, the second on the next, unless one is already used.
    private func nextSideForRootParent() -> Placement {
        let used = rootParentSides(), free = rootLines
        if let next = free.first(where: { !used.contains($0) }) { return Placement(side: next) }
        if let first = used.first { return Placement(side: first) }
        return Placement(side: .sideA, isPrivate: true)
    }

    /// Where the interview puts the parents still to add: both placements when neither is recorded, otherwise the line
    /// the recorded parent is not on (never the same line by default when another is free).
    func interviewParentPlacements() -> [Placement] {
        rootParentSides().isEmpty ? rootParentPlacements() : [nextSideForRootParent()]
    }

    /// Where the keeper's two parents go when neither is recorded yet: the first two lines not holding a partner's
    /// family; keeper-only when no line is free.
    func rootParentPlacements() -> [Placement] {
        let free = rootLines
        switch free.count {
        case 2...: return [Placement(side: free[0]), Placement(side: free[1])]
        case 1: return [Placement(side: free[0]), Placement(side: free[0])]
        default: return [Placement(side: .sideA, isPrivate: true), Placement(side: .sideB, isPrivate: true)]
        }
    }

    private func otherPartnersFamilySides(besides partner: UUID) -> [Side] {
        guard let rootID else { return [] }
        var ids: [UUID] = []
        for other in graph.partners(of: rootID) where other != partner {
            ids += graph.parents(of: other)
            ids += graph.siblings(of: other)
        }
        let relatives: [PersonData] = ids.compactMap { graph.people[$0] }
        return relatives.filter { !$0.isPrivate && $0.side != .core }.map { $0.side }
    }

    /// Sides already used by the keeper's partner's parents.
    private func partnersFamilySides() -> Set<Side> {
        guard let rootID else { return [] }
        return Set(graph.partners(of: rootID).flatMap { graph.parents(of: $0) }.compactMap { graph.people[$0] }
            .filter { !$0.isPrivate && $0.side != .core }.map(\.side))
    }

    /// Each partner's family gets its own line (protocol 1.2), so one marriage's children never see the other
    /// partner's family by default, and the keeper's brothers never see a partner's family. An existing line for
    /// that partner's relatives is reused; otherwise a new line "<Name>'s family" is made with the first relative.
    private func partnersFamily(of partner: UUID) -> Placement {
        let relatives = (graph.parents(of: partner) + graph.siblings(of: partner)).compactMap { graph.people[$0] }
        let own = relatives.filter { !$0.isPrivate && $0.side.isLine }.map(\.side)
        let blocked = Set(rootParentSides()).union(otherPartnersFamilySides(besides: partner))
        if let line = own.first(where: { !blocked.contains($0) }) { return Placement(side: line) }
        guard canAddLine else { return Placement(side: .core, isPrivate: true) }
        let name = graph.people[partner].map { "\($0.givenName)'s family" } ?? "Partner's family"
        let used = Dictionary(grouping: lines, by: \.colorIndex).mapValues(\.count)
        let color = (0..<LineData.colorCount).min { (used[$0] ?? 0, $0) < (used[$1] ?? 0, $1) } ?? 0
        let line = LineData(id: .newLine(), name: name, colorIndex: color,
                            sortIndex: (lines.map(\.sortIndex).max() ?? 1) + 1).cleaned
        return Placement(side: line.id, newLine: line)
    }

    func defaultOptions(for relation: AddRelation, of anchor: PersonData) -> AddOptions {
        let p = suggestedPlacement(for: relation, of: anchor)
        var o = AddOptions(side: p.side, isPrivate: p.isPrivate, newLine: p.newLine)
        if relation == .child {
            // The other parent is assumed only when there is exactly one current partner (or one partner at all).
            let current = graph.currentPartners(of: anchor.id), all = graph.partners(of: anchor.id)
            o.otherParentID = current.count == 1 ? current[0] : (all.count == 1 ? all[0] : nil)
        }
        return o
    }

    // MARK: Records

    /// The records to save, people first, then the links between them.
    func plan(adding people: [QuickPerson], as relation: AddRelation, of anchor: PersonData,
              options: AddOptions) -> [RecordPayload] {
        let names = people.filter { !$0.isEmpty }
        guard !names.isEmpty else { return [] }
        var newPeople: [PersonData] = []
        var links: [RelationshipData] = []

        func make(_ q: QuickPerson, side: Side) -> PersonData {
            PersonData(givenName: q.givenName.trimmingCharacters(in: .whitespacesAndNewlines),
                       familyName: q.familyName.trimmingCharacters(in: .whitespacesAndNewlines),
                       birthName: PersonNames.storedBirthName(q.birthName, current: q.familyName),
                       birthYear: q.birthYear, deathYear: q.isLiving ? nil : q.deathYear, isLiving: q.isLiving, side: side,
                       isPrivate: anchor.isPrivate || options.isPrivate)
        }
        func parent(_ from: UUID, _ to: UUID, _ q: RelationshipQualifier = options.qualifier) {
            links.append(RelationshipData(fromID: from, toID: to, kind: .parent, qualifier: q))
        }
        func partners(_ a: UUID, _ b: UUID) {
            links.append(RelationshipData(fromID: a, toID: b, kind: .spouse))
        }

        switch relation {
        case .parent:
            let existingParents = graph.familyParents(of: anchor.id)
            // Only siblings still missing a parent; a half-sibling with two parents keeps them.
            let siblings = options.parentOfSiblings
                ? graph.siblings(of: anchor.id).filter { graph.parents(of: $0).count < 2 } : []
            let added = names.map { make($0, side: options.side) }
            newPeople += added
            for p in added {
                parent(p.id, anchor.id)
                for s in siblings { parent(p.id, s) }
            }
            // Two parents added together, or one added beside an existing parent who has no partner yet.
            if options.partnerOfOtherParent {
                if added.count == 2 {
                    partners(added[0].id, added[1].id)
                } else if added.count == 1, existingParents.count == 1,
                          graph.partners(of: existingParents[0]).isEmpty {
                    partners(existingParents[0], added[0].id)
                }
            }

        case .partner:
            let added = names.map { make($0, side: options.side) }
            newPeople += added
            for p in added {
                links.append(RelationshipData(fromID: anchor.id, toID: p.id, kind: .spouse, ended: options.ended))
                for c in graph.children(of: anchor.id) {
                    let others = graph.familyParents(of: c).filter { $0 != anchor.id }
                    if others.isEmpty {
                        if options.parentOfChildren { parent(p.id, c, .biological) }
                    } else if options.stepParentOfChildren && !options.ended {
                        parent(p.id, c, .step)
                    }
                }
            }

        case .child:
            let added = names.map { make($0, side: options.side) }
            newPeople += added
            for c in added {
                parent(anchor.id, c.id)
                if let other = options.otherParentID, other != anchor.id { parent(other, c.id) }
                if options.stepParentsFromPartners {
                    for sp in graph.currentPartners(of: anchor.id) where sp != options.otherParentID {
                        parent(sp, c.id, .step)
                    }
                }
            }

        case .sibling:
            // Only real parents: a step-parent is not the new sibling's parent.
            var parents = graph.familyParents(of: anchor.id)
            if parents.isEmpty {
                // Siblings are linked through shared parents. With none recorded, one placeholder parent
                // holds them together until the real names are added.
                let placeholder = PersonData(givenName: Self.unknownParentName,
                                             familyName: PersonNames.suggestedSurname(for: .parent, anchor: anchor),
                                             isLiving: false,
                                             notes: "Added to link brothers and sisters. Edit this when you know their name.",
                                             side: options.side, isPrivate: anchor.isPrivate || options.isPrivate)
                newPeople.append(placeholder)
                parent(placeholder.id, anchor.id, .biological)
                parents = [placeholder.id]
            }
            let added = names.map { make($0, side: options.side) }
            newPeople += added
            for s in added { for p in parents { parent(p, s.id) } }
        }

        // A new line's name record goes first (protocol 1.2, item 4), once.
        var lineRecord: [RecordPayload] = []
        if let line = options.newLine, line.id == options.side, !options.isPrivate, !anchor.isPrivate,
           !lines.contains(where: { $0.id == line.id }) {
            lineRecord = [.line(line)]
        }
        return lineRecord + newPeople.map(RecordPayload.person) + links.map(RecordPayload.relationship)
    }

    /// Adds up to two parents, each with their own placement, and records them as partners of each other (or of
    /// the one parent already there). Used when the two parents may belong to different sides.
    func planParents(_ rows: [(QuickPerson, AddOptions)], of anchor: PersonData) -> [RecordPayload] {
        var people = Array(graph.people.values), rels = graph.relationships
        var out: [RecordPayload] = [], added: [UUID] = [], known = lines.isEmpty ? Self.startingLines : lines
        let before = graph.parents(of: anchor.id)
        for (q, o) in rows where !q.isEmpty {
            var options = o
            options.partnerOfOtherParent = false
            // A second "new line" with the same name as one just made in this call joins that line.
            if let n = options.newLine, n.id == options.side, !known.contains(where: { $0.id == n.id }),
               let made = known.first(where: { $0.name == n.name && !lines.contains($0) }) {
                options.side = made.id; options.newLine = made
            }
            let step = FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: rootID, lines: known)
                .plan(adding: [q], as: .parent, of: anchor, options: options)
            for p in step {
                if case .line(let l) = p { known.append(l) }
                if case .person(let d) = p { people.append(d); added.append(d.id) }
                if case .relationship(let r) = p { rels.append(r) }
            }
            out += step
        }
        let all = before + added
        if added.count >= 1, all.count == 2, rows.first?.1.partnerOfOtherParent ?? true,
           graph.partners(of: all[0]).isEmpty {
            out.append(.relationship(RelationshipData(fromID: all[0], toID: all[1], kind: .spouse)))
        }
        return out
    }
}
