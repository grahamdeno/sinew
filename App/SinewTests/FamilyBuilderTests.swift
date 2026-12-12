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
