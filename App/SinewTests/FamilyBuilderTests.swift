import XCTest
@testable import Sinew

/// Adding relatives from a person creates them already linked, on the right family line.
final class FamilyBuilderTests: XCTestCase {
    let me = PersonData(givenName: "Graham", familyName: "Harper", side: .core)

    private func apply(_ payloads: [RecordPayload], to people: inout [PersonData], _ rels: inout [RelationshipData]) {
        for p in payloads {
            switch p {
            case .person(let d): people.append(d)
            case .relationship(let r): rels.append(r)
            default: XCTFail("unexpected record")
            }
        }
    }

    private func builder(_ people: [PersonData], _ rels: [RelationshipData]) -> FamilyBuilder {
        FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: me.id)
    }

    private func person(_ name: String, in people: [PersonData]) -> PersonData {
        people.first { $0.givenName == name }!
    }

    func testParentsOfRootSplitAcrossSidesAndBecomePartners() {
        var people = [me], rels: [RelationshipData] = []
        let b = builder(people, rels)
        XCTAssertEqual(b.suggestedSide(for: .parent, of: me), .sideA)
        apply(b.plan(adding: [QuickPerson(givenName: "Linda")], as: .parent, of: me,
                     options: b.defaultOptions(for: .parent, of: me)), to: &people, &rels)
        let b2 = builder(people, rels)
        XCTAssertEqual(b2.suggestedSide(for: .parent, of: me), .sideB)
        apply(b2.plan(adding: [QuickPerson(givenName: "Robert")], as: .parent, of: me,
                      options: b2.defaultOptions(for: .parent, of: me)), to: &people, &rels)
        let g = FamilyGraph(people: people, relationships: rels)
        XCTAssertEqual(Set(g.parents(of: me.id)), [person("Linda", in: people).id, person("Robert", in: people).id])
        XCTAssertEqual(g.partners(of: person("Linda", in: people).id), [person("Robert", in: people).id])
        XCTAssertEqual(person("Linda", in: people).side, .sideA)
        XCTAssertEqual(person("Robert", in: people).side, .sideB)
    }

    func testSiblingSharesParentsAndStaysCore() {
        var people = [me], rels: [RelationshipData] = []
        var b = builder(people, rels)
        apply(b.plan(adding: [QuickPerson(givenName: "Linda"), QuickPerson(givenName: "Robert")], as: .parent, of: me,
                     options: b.defaultOptions(for: .parent, of: me)), to: &people, &rels)
        b = builder(people, rels)
        XCTAssertEqual(b.suggestedSide(for: .sibling, of: me), .core)
        apply(b.plan(adding: [QuickPerson(givenName: "Sam")], as: .sibling, of: me,
                     options: b.defaultOptions(for: .sibling, of: me)), to: &people, &rels)
        let g = FamilyGraph(people: people, relationships: rels)
        let sam = person("Sam", in: people)
        XCTAssertEqual(Set(g.parents(of: sam.id)), Set(g.parents(of: me.id)))
        XCTAssertEqual(g.siblings(of: me.id), [sam.id])
        XCTAssertEqual(sam.side, .core)
    }

    func testSiblingWithoutParentsUsesOnePlaceholder() {
        var people = [me], rels: [RelationshipData] = []
        let b = builder(people, rels)
        apply(b.plan(adding: [QuickPerson(givenName: "Sam"), QuickPerson(givenName: "Will")], as: .sibling, of: me,
                     options: b.defaultOptions(for: .sibling, of: me)), to: &people, &rels)
        let placeholders = people.filter { $0.givenName == FamilyBuilder.unknownParentName }
        XCTAssertEqual(placeholders.count, 1)
        let g = FamilyGraph(people: people, relationships: rels)
        XCTAssertEqual(Set(g.siblings(of: me.id)), [person("Sam", in: people).id, person("Will", in: people).id])
    }

    func testChildLinksToBothPartners() {
        let wife = PersonData(givenName: "Claire", side: .core)
        var people = [me, wife], rels = [RelationshipData(fromID: me.id, toID: wife.id, kind: .spouse)]
        let b = builder(people, rels)
        apply(b.plan(adding: [QuickPerson(givenName: "Nora", birthYear: 2015)], as: .child, of: me,
                     options: b.defaultOptions(for: .child, of: me)), to: &people, &rels)
        let g = FamilyGraph(people: people, relationships: rels)
        let nora = person("Nora", in: people)
        XCTAssertEqual(Set(g.parents(of: nora.id)), [me.id, wife.id])
        XCTAssertEqual(nora.side, .core)
        XCTAssertEqual(nora.birthYear, 2015)
    }

    func testRelativesOfASideStayOnThatSide() {
        let mom = PersonData(givenName: "Linda", side: .sideA)
        var people = [me, mom], rels = [RelationshipData(fromID: mom.id, toID: me.id, kind: .parent)]
        let b = builder(people, rels)
        for r in AddRelation.allCases { XCTAssertEqual(b.suggestedSide(for: r, of: mom), .sideA) }
        apply(b.plan(adding: [QuickPerson(givenName: "Walter"), QuickPerson(givenName: "Dorothy")], as: .parent, of: mom,
                     options: b.defaultOptions(for: .parent, of: mom)), to: &people, &rels)
        let g = FamilyGraph(people: people, relationships: rels)
        XCTAssertEqual(g.parents(of: mom.id).count, 2)
        XCTAssertEqual(g.generations(from: me.id)[person("Walter", in: people).id], -2)
        // Adding grandparents to Mom does not make them Graham's parents.
        XCTAssertEqual(g.parents(of: me.id), [mom.id])
    }

    func testPartnersParentsGoOnTheOtherSide() {
        let mom = PersonData(givenName: "Linda", side: .sideB)
        let wife = PersonData(givenName: "Claire", side: .core)
        let people = [me, mom, wife]
        let rels = [RelationshipData(fromID: mom.id, toID: me.id, kind: .parent),
                    RelationshipData(fromID: me.id, toID: wife.id, kind: .spouse)]
        XCTAssertEqual(builder(people, rels).suggestedSide(for: .parent, of: wife), .sideA)
    }

    func testBlankNamesAreIgnored() {
        let b = builder([me], [])
        XCTAssertTrue(b.plan(adding: [QuickPerson(givenName: "  ")], as: .child, of: me,
                             options: b.defaultOptions(for: .child, of: me)).isEmpty)
    }

    func testRelativesOfAPrivatePersonStayPrivate() {
        let secret = PersonData(givenName: "Secret", side: .sideA, isPrivate: true)
        let b = builder([me, secret], [])
        let out = b.plan(adding: [QuickPerson(givenName: "Kid")], as: .child, of: secret,
                         options: b.defaultOptions(for: .child, of: secret))
        guard case .person(let kid) = out.first else { return XCTFail("no person") }
        XCTAssertTrue(kid.isPrivate)
    }
}

/// Review findings at d7e53eb: the partner's family never lands where the keeper's brothers can see it.
final class FamilyBuilderPrivacyTests: XCTestCase {
    let me = PersonData(givenName: "Graham", side: .core)
    let wife = PersonData(givenName: "Claire", side: .core)
    let brother = PersonData(givenName: "Sam", side: .core)

    func testPartnersFamilyIsPrivateWhenBothSidesAreTaken() {
        let mom = PersonData(givenName: "Linda", side: .sideA), dad = PersonData(givenName: "Robert", side: .sideB)
        let rels = [RelationshipData(fromID: mom.id, toID: me.id, kind: .parent),
                    RelationshipData(fromID: dad.id, toID: me.id, kind: .parent),
                    RelationshipData(fromID: me.id, toID: wife.id, kind: .spouse)]
        let b = FamilyBuilder(graph: FamilyGraph(people: [me, wife, mom, dad], relationships: rels), rootID: me.id)
        XCTAssertTrue(b.suggestedPlacement(for: .parent, of: wife).isPrivate)
        XCTAssertTrue(b.suggestedPlacement(for: .sibling, of: wife).isPrivate)
        let out = b.plan(adding: [QuickPerson(givenName: "Joan")], as: .parent, of: wife,
                         options: b.defaultOptions(for: .parent, of: wife))
        guard case .person(let joan) = out.first else { return XCTFail("no person") }
        XCTAssertTrue(joan.isPrivate)
        XCTAssertEqual(ScopePolicy(people: [joan]).scope(of: joan), .private)
    }

    func testPartnersSiblingsAreNeverImmediateFamily() {
        let mom = PersonData(givenName: "Linda", side: .sideA)
        let rels = [RelationshipData(fromID: mom.id, toID: me.id, kind: .parent),
                    RelationshipData(fromID: me.id, toID: wife.id, kind: .spouse)]
        let b = FamilyBuilder(graph: FamilyGraph(people: [me, wife, mom], relationships: rels), rootID: me.id)
        let p = b.suggestedPlacement(for: .sibling, of: wife)
        XCTAssertEqual(p, FamilyBuilder.Placement(side: .sideB))
        // The placeholder parent that links the siblings goes on the same side.
        let out = b.plan(adding: [QuickPerson(givenName: "Kate")], as: .sibling, of: wife,
                         options: b.defaultOptions(for: .sibling, of: wife))
        for case .person(let d) in out { XCTAssertEqual(d.side, .sideB) }
    }

    func testUnknownCoreRelativesDefaultToPrivate() {
        // No keeper (a contributor's view): nothing is guessed onto a shared line.
        let b = FamilyBuilder(graph: FamilyGraph(people: [me], relationships: []), rootID: nil)
        XCTAssertTrue(b.suggestedPlacement(for: .parent, of: me).isPrivate)
    }

    func testNewParentSkipsHalfSiblingWhoHasTwoParents() {
        let mom = PersonData(givenName: "Linda", side: .sideA), other = PersonData(givenName: "Paul", side: .sideA)
        let half = PersonData(givenName: "Half", side: .core)
        let rels = [RelationshipData(fromID: mom.id, toID: me.id, kind: .parent),
                    RelationshipData(fromID: mom.id, toID: half.id, kind: .parent),
                    RelationshipData(fromID: other.id, toID: half.id, kind: .parent),
                    RelationshipData(fromID: mom.id, toID: brother.id, kind: .parent)]
        let people = [me, mom, other, half, brother]
        let b = FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: me.id)
        let out = b.plan(adding: [QuickPerson(givenName: "Robert")], as: .parent, of: me,
                         options: b.defaultOptions(for: .parent, of: me))
        var links: [RelationshipData] = []
        for case .relationship(let r) in out { links.append(r) }
        XCTAssertTrue(links.contains { $0.toID == brother.id })
        XCTAssertFalse(links.contains { $0.toID == half.id })
    }

    func testPlanParentsSplitsSidesAndLinksPartners() {
        let b = FamilyBuilder(graph: FamilyGraph(people: [me], relationships: []), rootID: me.id)
        let out = b.planParents([(QuickPerson(givenName: "Linda"), AddOptions(side: .sideA)),
                                 (QuickPerson(givenName: "Robert"), AddOptions(side: .sideB))], of: me)
        var people: [PersonData] = [], rels: [RelationshipData] = []
        for p in out {
            if case .person(let d) = p { people.append(d) }
            if case .relationship(let r) = p { rels.append(r) }
        }
        XCTAssertEqual(people.map(\.side), [.sideA, .sideB])
        XCTAssertEqual(rels.filter { $0.kind == .spouse }.count, 1)
        XCTAssertEqual(rels.filter { $0.kind == .parent && $0.toID == me.id }.count, 2)
    }

    func testKeepersParentBoxesAvoidThePartnersSide() {
        let inLaw = PersonData(givenName: "Joan", side: .sideB)
        let rels = [RelationshipData(fromID: me.id, toID: wife.id, kind: .spouse),
                    RelationshipData(fromID: inLaw.id, toID: wife.id, kind: .parent)]
        let b = FamilyBuilder(graph: FamilyGraph(people: [me, wife, inLaw], relationships: rels), rootID: me.id)
        XCTAssertEqual(b.rootParentPlacements(), [FamilyBuilder.Placement(side: .sideA), FamilyBuilder.Placement(side: .sideA)])
        let clean = FamilyBuilder(graph: FamilyGraph(people: [me], relationships: []), rootID: me.id)
        XCTAssertEqual(clean.rootParentPlacements().map(\.side), [.sideA, .sideB])
    }
}

/// Blended families: Graham has three sons with his first wife and two daughters with his second wife, who is
/// the sons' stepmother.
final class BlendedFamilyTests: XCTestCase {
    let me = PersonData(givenName: "Graham", familyName: "Harper", side: .core)

    private func build() -> (people: [PersonData], rels: [RelationshipData]) {
        var people = [me], rels: [RelationshipData] = []
        func run(_ payloads: [RecordPayload]) {
            for p in payloads {
                if case .person(let d) = p { people.append(d) }
                if case .relationship(let r) = p { rels.append(r) }
            }
        }
        func b() -> FamilyBuilder { FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: me.id) }
        var o = b().defaultOptions(for: .partner, of: me); o.ended = true
        run(b().plan(adding: [QuickPerson(givenName: "Jen")], as: .partner, of: me, options: o))
        let jen = people.first { $0.givenName == "Jen" }!
        o = b().defaultOptions(for: .child, of: me)
        XCTAssertEqual(o.otherParentID, jen.id, "with one partner, she is assumed")
        run(b().plan(adding: ["Sam", "Will", "Theo"].map { QuickPerson(givenName: $0) }, as: .child, of: me, options: o))
        o = b().defaultOptions(for: .partner, of: me)
        run(b().plan(adding: [QuickPerson(givenName: "Claire")], as: .partner, of: me, options: o))
        let claire = people.first { $0.givenName == "Claire" }!
        o = b().defaultOptions(for: .child, of: me)
        XCTAssertEqual(o.otherParentID, claire.id, "the one current partner is assumed, not the former one")
        run(b().plan(adding: ["Nora", "Ruby"].map { QuickPerson(givenName: $0) }, as: .child, of: me, options: o))
        return (people, rels)
    }

    func testEachChildHasTheirTwoParentsAndStepLinks() {
        let (people, rels) = build()
        let g = FamilyGraph(people: people, relationships: rels)
        let id = { (n: String) in people.first { $0.givenName == n }!.id }
        XCTAssertEqual(Set(g.familyParents(of: id("Sam"))), [me.id, id("Jen")])
        XCTAssertEqual(Set(g.familyParents(of: id("Nora"))), [me.id, id("Claire")])
        // Claire is the sons' stepmother; health patterns ignore step links.
        XCTAssertTrue(rels.contains { $0.fromID == id("Claire") && $0.toID == id("Sam") && $0.qualifier == .step })
        XCTAssertFalse(g.parents(of: id("Sam"), biologicalOnly: true).contains(id("Claire")))
        // Half-siblings across the two marriages; full siblings within one.
        XCTAssertTrue(g.siblings(of: id("Sam")).contains(id("Nora")))
        XCTAssertTrue(g.isHalfSibling(id("Sam"), id("Nora")))
        XCTAssertFalse(g.isHalfSibling(id("Sam"), id("Will")))
        // Jen is a former partner, Claire current.
        XCTAssertTrue(g.partnershipEnded(me.id, id("Jen")))
        XCTAssertEqual(g.currentPartners(of: me.id), [id("Claire")])
    }

    func testTwoPartnersFamiliesNeverShareASideByDefault() {
        var (people, rels) = build()
        let id = { (n: String) in people.first { $0.givenName == n }!.id }
        // Graham's own parents on side A.
        let mom = PersonData(givenName: "Linda", side: .sideA)
        people.append(mom); rels.append(RelationshipData(fromID: mom.id, toID: me.id, kind: .parent))
        var b = FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: me.id)
        let jensParents = b.suggestedPlacement(for: .parent, of: people.first { $0.givenName == "Jen" }!)
        XCTAssertEqual(jensParents, FamilyBuilder.Placement(side: .sideB))
        let jenMom = PersonData(givenName: "Pat", side: .sideB)
        people.append(jenMom); rels.append(RelationshipData(fromID: jenMom.id, toID: id("Jen"), kind: .parent))
        b = FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: me.id)
        // Side B now holds Jen's family, so Claire's parents stay keeper-only until Graham chooses.
        XCTAssertTrue(b.suggestedPlacement(for: .parent, of: people.first { $0.givenName == "Claire" }!).isPrivate)
    }

    func testEndedFlagKeepsOldBytes() throws {
        let r = RelationshipData(fromID: UUID(), toID: UUID(), kind: .spouse)
        let json = String(data: try JSONEncoder().encode(r), encoding: .utf8)!
        XCTAssertFalse(json.contains("ended"))
        var e = r; e.ended = true
        let back = try JSONDecoder().decode(RelationshipData.self, from: JSONEncoder().encode(e))
        XCTAssertTrue(back.ended)
        XCTAssertFalse(try JSONDecoder().decode(RelationshipData.self, from: Data(json.utf8)).ended)
    }

    func testNewSiblingOfAStepchildGetsOnlyTheRealParents() {
        let (people, rels) = build()
        let id = { (n: String) in people.first { $0.givenName == n }!.id }
        let b = FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: me.id)
        let sam = people.first { $0.givenName == "Sam" }!
        let out = b.plan(adding: [QuickPerson(givenName: "Max")], as: .sibling, of: sam,
                         options: b.defaultOptions(for: .sibling, of: sam))
        var parents: Set<UUID> = []
        for case .relationship(let r) in out where r.kind == .parent { parents.insert(r.fromID) }
        XCTAssertEqual(parents, [me.id, id("Jen")])
    }

    func testChildWithFormerPartnerGetsCurrentPartnerAsStepParent() {
        let (people, rels) = build()
        let id = { (n: String) in people.first { $0.givenName == n }!.id }
        let b = FamilyBuilder(graph: FamilyGraph(people: people, relationships: rels), rootID: me.id)
        var o = b.defaultOptions(for: .child, of: me)
        o.otherParentID = id("Jen")
        let out = b.plan(adding: [QuickPerson(givenName: "Late")], as: .child, of: me, options: o)
        var links: [RelationshipData] = []
        for case .relationship(let r) in out { links.append(r) }
        XCTAssertTrue(links.contains { $0.fromID == id("Claire") && $0.qualifier == .step })
        XCTAssertTrue(links.contains { $0.fromID == id("Jen") && $0.qualifier == .biological })
    }
}
