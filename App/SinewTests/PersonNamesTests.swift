import XCTest
@testable import Sinew

/// Last names at birth (changes 41 to 44).
final class PersonNamesTests: XCTestCase {
    let linda = PersonData(givenName: "Linda", familyName: "Harper", birthName: "Jones")

    func testBirthSurnameDropsLeadingGivenName() {
        XCTAssertEqual(PersonNames.birthSurname(PersonData(givenName: "Linda", familyName: "Harper", birthName: "Linda Jones")), "Jones")
        XCTAssertEqual(PersonNames.birthSurname(PersonData(givenName: "Linda", familyName: "Harper", birthName: "linda  Jones ")), "Jones")
        XCTAssertEqual(PersonNames.birthSurname(linda), "Jones")
        // A last name that merely starts with the given name is kept whole.
        XCTAssertEqual(PersonNames.birthSurname(PersonData(givenName: "Ann", familyName: "X", birthName: "Annson")), "Annson")
    }

    func testBornAsOnlyWhenDifferentIgnoringCaseAndAccents() {
        XCTAssertEqual(PersonNames.bornAs(linda), "Jones")
        XCTAssertNil(PersonNames.bornAs(PersonData(givenName: "José", familyName: "Núñez", birthName: "nunez")))
        XCTAssertNil(PersonNames.bornAs(PersonData(givenName: "Sam", familyName: "Harper")))
    }

    func testSearchAndDuplicateCheckMatchBirthName() {
        XCTAssertTrue(PersonNames.matches(linda, search: "jon"))
        XCTAssertTrue(PersonNames.matches(linda, search: "linda harp"))
        XCTAssertFalse(PersonNames.matches(linda, search: "carter"))
        XCTAssertTrue(PersonNames.surnameStarts(linda, with: "Jo"))
        XCTAssertTrue(PersonNames.surnameStarts(linda, with: "harp"))
        XCTAssertFalse(PersonNames.surnameStarts(linda, with: "ones"))
    }

    func testDescribed() {
        XCTAssertEqual(PersonNames.described(linda), "Linda Harper, born Jones")
        XCTAssertEqual(PersonNames.described(PersonData(givenName: "Sam", familyName: "Harper")), "Sam Harper")
    }

    func testSuggestedSurnameUsesBirthSurnameForParentsAndSiblings() {
        XCTAssertEqual(PersonNames.suggestedSurname(for: .parent, anchor: linda), "Jones")
        XCTAssertEqual(PersonNames.suggestedSurname(for: .sibling, anchor: linda), "Jones")
        XCTAssertEqual(PersonNames.suggestedSurname(for: .child, anchor: linda), "Harper")
        XCTAssertEqual(PersonNames.suggestedSurname(for: .partner, anchor: linda), "")
        // With no birth name recorded, today's suggestion stays.
        let sam = PersonData(givenName: "Sam", familyName: "Harper")
        XCTAssertEqual(PersonNames.suggestedSurname(for: .parent, anchor: sam), "Harper")
        XCTAssertEqual(PersonNames.suggestedSurname(for: .sibling, anchor: sam), "Harper")
    }

    func testStoredBirthNameDropsRepeatOfCurrent() {
        XCTAssertEqual(PersonNames.storedBirthName(" Jones ", current: "Harper"), "Jones")
        XCTAssertEqual(PersonNames.storedBirthName("harper", current: "Harper"), "")
        XCTAssertEqual(PersonNames.storedBirthName("  ", current: "Harper"), "")
    }

    func testQuickAddKeepsBirthNameAndPlaceholderParentUsesIt() {
        let me = linda
        let b = FamilyBuilder(graph: FamilyGraph(people: [me], relationships: []), rootID: me.id)
        let payloads = b.plan(adding: [QuickPerson(givenName: "Ruth", familyName: "Jones", birthName: "Miller")],
                              as: .parent, of: me, options: b.defaultOptions(for: .parent, of: me))
        let ruth = payloads.compactMap { p -> PersonData? in if case .person(let d) = p { return d } else { return nil } }
            .first { $0.givenName == "Ruth" }
        XCTAssertEqual(ruth?.birthName, "Miller")

        let sib = b.plan(adding: [QuickPerson(givenName: "Tom")], as: .sibling, of: me,
                         options: b.defaultOptions(for: .sibling, of: me))
        let placeholder = sib.compactMap { p -> PersonData? in if case .person(let d) = p { return d } else { return nil } }
            .first { $0.givenName == FamilyBuilder.unknownParentName }
        XCTAssertEqual(placeholder?.familyName, "Jones")
    }
}
