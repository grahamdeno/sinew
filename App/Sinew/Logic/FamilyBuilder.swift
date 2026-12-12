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
        case .sibling: return "Sibling"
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
    var birthYear: Int?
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
    /// Adding a child: also the child of the person's partner.
    var childOfPartner = true
    /// Adding a partner: also a parent of the person's children who have only one parent.
    var parentOfChildren = false
    var qualifier: RelationshipQualifier = .biological
}

/// Turns "add these people as X's parents/partner/children/siblings" into person and relationship records,
/// already linked, with each person's family line chosen from where they were added. Pure logic, no storage.
struct FamilyBuilder {
    let graph: FamilyGraph
    /// The keeper's own person, the centre of the tree.
    let rootID: UUID?

    static let unknownParentName = "Unknown parent"

    // MARK: Family line

    /// Where a new relative goes: a family line, or keeper-only when no line fits without showing one family's
    /// people to the other (review: brothers must never see the partner's family).
    struct Placement: Equatable {
        var side: Side
        var isPrivate = false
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
            if isRootsPartner { return partnersFamily() }
            return Placement(side: .core, isPrivate: true)
        case .parent:
            if isRoot || isRootsSibling { return Placement(side: nextSideForRootParent()) }
            if isRootsPartner { return partnersFamily() }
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

    /// First parent goes on the first side, the second on the other side, unless one is already used.
    private func nextSideForRootParent() -> Side {
        let used = rootParentSides()
        let candidate: Side
        if used.isEmpty { candidate = .sideA }
        else if used.allSatisfy({ $0 == .sideA }) { candidate = .sideB }
        else { candidate = .sideA }
        // Never default onto the side already holding the partner's family.
        if partnersFamilySides().contains(candidate), let first = used.first { return first }
        if partnersFamilySides().contains(candidate) { return candidate == .sideA ? .sideB : .sideA }
        return candidate
    }

    /// Where the keeper's two parents go when neither is recorded yet: the two sides, skipping any side that
    /// already holds the partner's family; keeper-only when neither side is safe.
    func rootParentPlacements() -> [Placement] {
        let taken = partnersFamilySides()
        let free = [Side.sideA, .sideB].filter { !taken.contains($0) }
        switch free.count {
        case 2: return [Placement(side: .sideA), Placement(side: .sideB)]
        case 1: return [Placement(side: free[0]), Placement(side: free[0])]
        default: return [Placement(side: .sideA, isPrivate: true), Placement(side: .sideB, isPrivate: true)]
        }
    }

    /// Sides already used by the keeper's partner's parents.
    private func partnersFamilySides() -> Set<Side> {
        guard let rootID else { return [] }
        return Set(graph.partners(of: rootID).flatMap { graph.parents(of: $0) }.compactMap { graph.people[$0] }
            .filter { !$0.isPrivate && $0.side != .core }.map(\.side))
    }

    /// The partner's family goes on whichever side the keeper's own parents don't use. When the keeper's
    /// parents already use both sides, no side is safe, so it stays with the keeper until they choose.
    private func partnersFamily() -> Placement {
        let used = Set(rootParentSides())
        if used == [.sideA] { return Placement(side: .sideB) }
        if used == [.sideB] { return Placement(side: .sideA) }
        // With no parent of the keeper placed yet, no side is known to be safe.
        return Placement(side: .sideB, isPrivate: true)
    }

    func defaultOptions(for relation: AddRelation, of anchor: PersonData) -> AddOptions {
        let p = suggestedPlacement(for: relation, of: anchor)
        return AddOptions(side: p.side, isPrivate: p.isPrivate)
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
                       birthYear: q.birthYear, isLiving: q.isLiving, side: side,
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
            let existingParents = graph.parents(of: anchor.id)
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
                partners(anchor.id, p.id)
                if options.parentOfChildren {
                    for c in graph.children(of: anchor.id) where graph.parents(of: c).count == 1 {
                        parent(p.id, c, .step)
                    }
                }
            }

        case .child:
            let added = names.map { make($0, side: options.side) }
            newPeople += added
            let partner = graph.partners(of: anchor.id)
            for c in added {
                parent(anchor.id, c.id)
                if options.childOfPartner, partner.count == 1 { parent(partner[0], c.id) }
            }

        case .sibling:
            var parents = graph.parents(of: anchor.id)
            if parents.isEmpty {
                // Siblings are linked through shared parents. With none recorded, one placeholder parent
                // holds them together until the real names are added.
                let placeholder = PersonData(givenName: Self.unknownParentName, familyName: anchor.familyName,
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

        return newPeople.map(RecordPayload.person) + links.map(RecordPayload.relationship)
    }

    /// Adds up to two parents, each with their own placement, and records them as partners of each other (or of
    /// the one parent already there). Used when the two parents may belong to different sides.
    func planParents(_ rows: [(QuickPerson, AddOptions)], of anchor: PersonData) -> [RecordPayload] {
        var people = Array(graph.people.values), rels = graph.relationships
        var out: [RecordPayload] = [], added: [UUID] = []
        let before = graph.parents(of: anchor.id)
        for (q, o) in rows where !q.isEmpty {
            var options = o
            options.partnerOfOtherParent = false
            let step = FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: rootID)
                .plan(adding: [q], as: .parent, of: anchor, options: options)
            for p in step {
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
