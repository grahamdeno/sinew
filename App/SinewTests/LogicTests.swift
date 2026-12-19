import XCTest
@testable import Sinew

final class LogicTests: XCTestCase {
    // Graham (core), wife (core), son (core); Graham's mom and dad (side A, side B in this test), his brother
    // (core), wife's mother (side B), grandfather on mom's side (side A), an aunt (side A), a cousin (side A).
    let me = PersonData(givenName: "Graham", side: .core)
    let wife = PersonData(givenName: "Wife", side: .core)
    let son = PersonData(givenName: "Son", birthYear: 2015, side: .core)
    let mom = PersonData(givenName: "Mom", birthYear: 1955, side: .sideA)
    let dad = PersonData(givenName: "Dad", birthYear: 1953, isLiving: false, side: .sideB)
    let brother = PersonData(givenName: "Brother", side: .core)
    let halfSister = PersonData(givenName: "Half", side: .core)
    let grandpa = PersonData(givenName: "Grandpa", side: .sideA)
    let aunt = PersonData(givenName: "Aunt", side: .sideA)
    let cousin = PersonData(givenName: "Cousin", side: .sideA)
    let stepdad = PersonData(givenName: "Stepdad", side: .sideA)

    var people: [PersonData] { [me, wife, son, mom, dad, brother, halfSister, grandpa, aunt, cousin, stepdad] }

    var graph: FamilyGraph {
        func p(_ a: PersonData, _ b: PersonData, _ q: RelationshipQualifier = .biological) -> RelationshipData {
            RelationshipData(fromID: a.id, toID: b.id, kind: .parent, qualifier: q)
        }
        let rels = [
            p(mom, me), p(dad, me), p(mom, brother), p(dad, brother), p(dad, halfSister),
            p(me, son), p(wife, son), p(grandpa, mom), p(grandpa, aunt), p(aunt, cousin), p(stepdad, me, .step),
            RelationshipData(fromID: me.id, toID: wife.id, kind: .spouse),
        ]
        return FamilyGraph(people: people, relationships: rels)
    }

    func testDegrees() {
        let d = graph.bloodRelatives(of: me.id)
        XCTAssertEqual(d[mom.id], 1)
        XCTAssertEqual(d[brother.id], 1)
        XCTAssertEqual(d[son.id], 1)
        XCTAssertEqual(d[halfSister.id], 2)
        XCTAssertEqual(d[grandpa.id], 2)
        XCTAssertEqual(d[aunt.id], 2)
        XCTAssertEqual(d[cousin.id], 3)
        XCTAssertNil(d[wife.id])
        XCTAssertNil(d[stepdad.id], "Step links never count as blood relatives")
    }

    func testGenerations() {
        let g = graph.generations(from: me.id)
        XCTAssertEqual(g[me.id], 0)
        XCTAssertEqual(g[wife.id], 0)
        XCTAssertEqual(g[mom.id], -1)
        XCTAssertEqual(g[grandpa.id], -2)
        XCTAssertEqual(g[son.id], 1)
        XCTAssertEqual(g[cousin.id], 0)
        XCTAssertEqual(g[aunt.id], -1)
    }

    func testPatternsNeedTwoRelatives() {
        let one = [ConditionData(personID: dad.id, name: "Heart attack", category: .heart, ageAtOnset: 58)]
        XCTAssertTrue(HealthPatterns.find(for: me.id, graph: graph, conditions: one).isEmpty)
        let two = one + [ConditionData(personID: grandpa.id, name: "Angina", category: .heart, ageAtOnset: 62),
                         ConditionData(personID: wife.id, name: "Heart murmur", category: .heart)]
        let patterns = HealthPatterns.find(for: me.id, graph: graph, conditions: two)
        XCTAssertEqual(patterns.count, 1)
        XCTAssertEqual(patterns[0].relativeIDs.count, 2, "A spouse is not a blood relative")
        XCTAssertEqual(patterns[0].firstDegreeCount, 1)
        XCTAssertEqual(patterns[0].earliestOnset, 58)
        let sentence = HealthPatterns.sentence(patterns[0], settings: SettingsData(familyName: "D"))
        XCTAssertFalse(sentence.lowercased().contains("risk"))
        XCTAssertFalse(sentence.lowercased().contains("diagnos"))
    }

    func testScopePolicy() {
        let policy = ScopePolicy(people: people, currentYear: 2026)
        XCTAssertEqual(policy.scope(for: .person(mom)), .sideA)
        XCTAssertEqual(policy.scope(for: .person(me)), .core)
        // Both sides in one story is private.
        XCTAssertEqual(policy.scope(for: .story(StoryData(personIDs: [mom.id, dad.id]))), .private)
        XCTAssertEqual(policy.scope(for: .story(StoryData(personIDs: [me.id, mom.id]))), .sideA)
        XCTAssertEqual(policy.scope(for: .story(StoryData(personIDs: [me.id]))), .core)
        XCTAssertEqual(policy.scope(for: .story(StoryData(personIDs: [me.id], isPrivate: true))), .private)
        // Health: core people private by default; side people shared with their side; minors private.
        XCTAssertEqual(policy.scope(for: .condition(ConditionData(personID: me.id))), .private)
        XCTAssertEqual(policy.scope(for: .condition(ConditionData(personID: me.id, sharing: .shared))), .core)
        XCTAssertEqual(policy.scope(for: .condition(ConditionData(personID: mom.id))), .sideA)
        XCTAssertEqual(policy.scope(for: .condition(ConditionData(personID: mom.id, sharing: .keeperOnly))), .private)
        var niece = PersonData(givenName: "Niece", birthYear: 2015, side: .sideB)
        niece.id = UUID()
        let p2 = ScopePolicy(people: people + [niece], currentYear: 2026)
        XCTAssertEqual(p2.scope(for: .condition(ConditionData(personID: niece.id))), .private)
        // Relationships between the two sides are private.
        XCTAssertEqual(policy.scope(for: .relationship(RelationshipData(fromID: mom.id, toID: dad.id, kind: .spouse))), .private)
        XCTAssertEqual(policy.scope(for: .relationship(RelationshipData(fromID: mom.id, toID: me.id, kind: .parent))), .sideA)
    }

    /// CR-06: nobody tagged means only the keeper. CR-07: no birth year, or under 19 by year, counts as a minor.
    func testUntaggedItemsAndMinorsStayPrivate() {
        let policy = ScopePolicy(people: people, currentYear: 2026)
        XCTAssertEqual(policy.scope(for: .story(StoryData())), .private)
        XCTAssertEqual(policy.scope(for: .photo(PhotoData())), .private)
        XCTAssertEqual(policy.scope(for: .document(DocumentData())), .private)
        var cousin = PersonData(givenName: "Cousin", side: .sideA)
        cousin.id = UUID()
        var eighteen = PersonData(givenName: "Eighteen", birthYear: 2008, side: .sideA)
        eighteen.id = UUID()
        var nineteen = PersonData(givenName: "Nineteen", birthYear: 2007, side: .sideA)
        nineteen.id = UUID()
        let p = ScopePolicy(people: people + [cousin, eighteen, nineteen], currentYear: 2026)
        XCTAssertTrue(p.isMinor(cousin))
        XCTAssertEqual(p.scope(for: .condition(ConditionData(personID: cousin.id))), .private)
        XCTAssertEqual(p.scope(for: .condition(ConditionData(personID: eighteen.id))), .private)
        XCTAssertEqual(p.scope(for: .condition(ConditionData(personID: nineteen.id))), .sideA)
    }

    func testBrotherCannotReadWifeSide() {
        // Graham's requirement: his brothers don't see his wife's family. A brother given core + side A/B of
        // Graham's parents can never be given the private scope.
        let readable = ScopePolicy.readable(by: [.core, .sideA, .private], role: .contributor)
        XCTAssertFalse(readable.contains(.private))
        XCTAssertEqual(ScopePolicy.readable(by: [], role: .keeper), Set(Scope.initial))
    }
}
