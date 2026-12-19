import SwiftData
import XCTest
@testable import Sinew

/// The backup is the only copy that leaves the phone, so it must round-trip exactly (Fable review CR-04).
@MainActor
final class BackupTests: XCTestCase {
    private func makeStore() throws -> FamilyStore {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: Schema(SinewSchema.models), configurations: config)
        return FamilyStore(context: ModelContext(container))
    }

    func testBackupRoundTripKeepsKeeperDatesAndAttachments() throws {
        let vault = VaultKeys(seed: VaultKeys.generateSeed())
        AttachmentStore.shared.vault = vault
        let source = try makeStore()
        let me = Person(givenName: "Graham", side: .core)
        let mom = Person(givenName: "Linda", side: .sideA)
        me.createdAt = Date(timeIntervalSince1970: 1_000_000)
        source.context.insert(Person(givenName: "Aaron", side: .core)) // sorts first; must not become the keeper
        source.context.insert(me)
        source.context.insert(mom)
        source.context.insert(FamilySettings(familyName: "Test family", keeperID: me.id))
        source.context.insert(Relationship(from: mom.id, to: me.id, kind: .parent))
        source.context.insert(Condition(personID: mom.id, name: "Heart attack", category: .heart, ageAtOnset: 60))
        let photoBytes = Data("not really a jpeg".utf8)
        let attachment = try AttachmentStore.shared.save(photoBytes)
        source.context.insert(PhotoItem(attachmentID: attachment, caption: "Porch", personIDs: [mom.id]))
        try source.context.save()

        let file = try BackupService.make(store: source, vault: vault)
        XCTAssertThrowsError(try BackupService.open(file, vault: VaultKeys(seed: VaultKeys.generateSeed())))

        AttachmentStore.shared.remove(attachment)
        let target = try makeStore()
        try BackupService.restore(try BackupService.open(file, vault: vault), into: target)

        XCTAssertEqual(target.people().count, 3)
        XCTAssertEqual(target.settings()?.keeperID, me.id)
        XCTAssertEqual(target.person(me.id)?.createdAt, me.createdAt)
        XCTAssertEqual(target.relationships().count, 1)
        XCTAssertEqual(target.conditions().first?.ageAtOnset, 60)
        XCTAssertEqual(target.photos().first?.caption, "Porch")
        XCTAssertEqual(try AttachmentStore.shared.load(attachment), photoBytes)
        AttachmentStore.shared.remove(attachment)
    }

    /// Change 45: a missing list keeps what is stored, an empty list clears, and a backup made before the field
    /// existed still restores.
    func testOtherNamesSurviveOldRecordsAndOldBackups() throws {
        let store = try makeStore()
        var linda = PersonData(givenName: "Linda", familyName: "Harper", birthName: "Jones")
        linda.otherNames = ["Carter", "carter", "Harper"]
        store.apply(.person(linda))
        XCTAssertEqual(store.person(linda.id)?.otherNames, ["Carter"])

        var fromOldBuild = linda; fromOldBuild.givenName = "Lynda"; fromOldBuild.otherNames = nil
        store.apply(.person(fromOldBuild))
        XCTAssertEqual(store.person(linda.id)?.givenName, "Lynda")
        XCTAssertEqual(store.person(linda.id)?.otherNames, ["Carter"])

        var cleared = fromOldBuild; cleared.otherNames = []
        store.apply(.person(cleared))
        XCTAssertEqual(store.person(linda.id)?.otherNames, [])

        // A backup as an older build wrote it: no otherNames key anywhere.
        let vault = VaultKeys(seed: VaultKeys.generateSeed())
        AttachmentStore.shared.vault = vault
        store.context.insert(FamilySettings(familyName: "Test family", keeperID: linda.id))
        try store.context.save()
        let contents = try BackupService.open(try BackupService.make(store: store, vault: vault), vault: vault)
        let json = String(decoding: try WireJSON.encode(contents), as: UTF8.self)
        XCTAssertTrue(json.contains("otherNames"))
        let stripped = json.replacingOccurrences(of: #""otherNames":\[[^\]]*\],?"#, with: "", options: .regularExpression)
        XCTAssertFalse(stripped.contains("otherNames"))
        let old = try WireJSON.decode(BackupService.Contents.self, Data(stripped.utf8))
        let target = try makeStore()
        try BackupService.restore(old, into: target)
        XCTAssertEqual(target.person(linda.id)?.givenName, "Lynda")
        XCTAssertEqual(target.person(linda.id)?.otherNames, [])
    }
}
