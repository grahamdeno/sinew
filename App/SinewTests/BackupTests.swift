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
}
