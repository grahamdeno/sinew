import XCTest
@testable import Sinew

/// Last names at birth and other last names (changes 41 to 45).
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

    // MARK: Change 45, data-safety rules

    func testRecordWithoutFieldDecodesAsNotStated() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","givenName":"Linda","familyName":"Harper","birthName":"Jones","datesApproximate":false,"isLiving":true,"birthPlace":"","notes":"","sexAtBirth":"","side":"core","isPrivate":false,"sourceName":""}"#
        let d = try WireJSON.decode(PersonData.self, Data(old.utf8))
        XCTAssertNil(d.otherNames)
        XCTAssertEqual(d.givenName, "Linda")
    }

    func testNewRecordsAlwaysWriteTheList() throws {
        let json = String(decoding: try WireJSON.encode(PersonData(givenName: "Sam")), as: UTF8.self)
        XCTAssertTrue(json.contains(#""otherNames":[]"#), json)
    }

    func testMissingKeepsStoredAndEmptyClears() {
        XCTAssertEqual(PersonNames.merged(stored: ["Carter"], incoming: nil), ["Carter"])
        XCTAssertEqual(PersonNames.merged(stored: ["Carter"], incoming: []), [])
        XCTAssertEqual(PersonNames.merged(stored: ["Carter"], incoming: ["Ross"]), ["Ross"])
    }

    func testApprovingOldBuildSuggestionKeepsOtherNames() {
        var old = linda; old.otherNames = ["Carter"]
        var fix = linda; fix.givenName = "Lynda"; fix.otherNames = nil
        guard case .person(let merged) = SuggestionMerge.merge(.person(fix), over: .person(old)) else { return XCTFail() }
        XCTAssertEqual(merged.otherNames, ["Carter"])
        XCTAssertEqual(merged.givenName, "Lynda")
        var clear = linda; clear.otherNames = []
        guard case .person(let cleared) = SuggestionMerge.merge(.person(clear), over: .person(old)) else { return XCTFail() }
        XCTAssertEqual(cleared.otherNames, [])
    }

    func testLimitsEnforcedOnRead() {
        var p = linda
        p.otherNames = ["  Carter ", "carter", "Harper", "JONES", "", String(repeating: "x", count: 200)]
            + (1...20).map { "Name\($0)" }
        let names = PersonNames.otherNames(p)
        XCTAssertEqual(names.count, PersonNames.maxOtherNames)
        XCTAssertEqual(names.first, "Carter")
        XCTAssertEqual(names[1].count, PersonNames.maxNameLength)
        XCTAssertFalse(names.contains { PersonNames.same($0, "Harper") || PersonNames.same($0, "Jones") })
    }

    func testOtherNamesShownSearchedAndMatched() {
        var p = linda; p.otherNames = ["Carter"]
        XCTAssertEqual(PersonNames.described(p), "Linda Harper, born Jones, also Carter")
        XCTAssertTrue(PersonNames.matches(p, search: "cart"))
        XCTAssertTrue(PersonNames.surnameStarts(p, with: "Car"))
    }

    /// Fable D1: a relative who updated late holds an empty list for Linda. An unrelated edit must not erase the
    /// keeper's "Carter"; a real change on that phone is still sent.
    func testLateUpdaterSuggestionDoesNotEraseOtherNames() {
        var keeperCopy = linda; keeperCopy.otherNames = ["Carter"]
        var draft = linda; draft.otherNames = []; draft.birthPlace = "Leeds"   // from person.data on the late phone
        guard case .person(let sent) = SuggestionMerge.stating(.person(draft), storedOtherNames: []) else { return XCTFail() }
        XCTAssertNil(sent.otherNames)
        guard case .person(let approved) = SuggestionMerge.merge(.person(sent), over: .person(keeperCopy)) else { return XCTFail() }
        XCTAssertEqual(approved.otherNames, ["Carter"])
        XCTAssertEqual(approved.birthPlace, "Leeds")

        // The relative did change the list: it is stated, so clearing or adding still works.
        guard case .person(let cleared) = SuggestionMerge.stating(.person(draft), storedOtherNames: ["Carter"]) else { return XCTFail() }
        XCTAssertEqual(cleared.otherNames, [])
        var added = draft; added.otherNames = ["Ross"]
        guard case .person(let addedSent) = SuggestionMerge.stating(.person(added), storedOtherNames: []) else { return XCTFail() }
        XCTAssertEqual(addedSent.otherNames, ["Ross"])
        // A person new on this phone is sent as it is.
        guard case .person(let fresh) = SuggestionMerge.stating(.person(added), storedOtherNames: nil) else { return XCTFail() }
        XCTAssertEqual(fresh.otherNames, ["Ross"])
    }
}
