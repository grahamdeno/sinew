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

    /// The family line a new relative most likely belongs on. Shown in the form so it can be changed.
    func suggestedSide(for relation: AddRelation, of anchor: PersonData) -> Side {
        if anchor.side != .core { return anchor.side }
        switch relation {
        case .partner, .child, .sibling:
            return .core
        case .parent:
            if anchor.id == rootID || isSiblingOfRoot(anchor.id) { return nextSideForRootParent() }
            if let rootID, graph.partners(of: rootID).contains(anchor.id) { return sideForPartnersParents() }
            // A parent of the keeper's child is the keeper's partner or another core parent.
            if let rootID, graph.children(of: rootID).contains(anchor.id) { return .core }
            return .sideA
        }
    }

    private func isSiblingOfRoot(_ id: UUID) -> Bool {
        guard let rootID else { return false }
        return graph.siblings(of: rootID).contains(id)
    }

    private func rootParentSides() -> [Side] {
        guard let rootID else { return [] }
        return graph.parents(of: rootID).compactMap { graph.people[$0]?.side }.filter { $0 != .core }
    }

    /// First parent goes on the first side, the second on the other side, unless one is already used.
    private func nextSideForRootParent() -> Side {
        let used = rootParentSides()
        if used.isEmpty { return .sideA }
        if used.allSatisfy({ $0 == .sideA }) { return .sideB }
        if used.allSatisfy({ $0 == .sideB }) { return .sideA }
        return .sideA
    }

    /// A partner's parents go on whichever side the keeper's own parents don't use.
    private func sideForPartnersParents() -> Side {
        let used = Set(rootParentSides())
        if used == [.sideA] { return .sideB }
        if used == [.sideB] { return .sideA }
        return .sideB
    }

    func defaultOptions(for relation: AddRelation, of anchor: PersonData) -> AddOptions {
        AddOptions(side: suggestedSide(for: relation, of: anchor))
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
                       isPrivate: anchor.isPrivate)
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
            let siblings = options.parentOfSiblings ? graph.siblings(of: anchor.id) : []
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
                                             side: suggestedSide(for: .parent, of: anchor), isPrivate: anchor.isPrivate)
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
}
