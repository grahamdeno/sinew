import CryptoKit
import XCTest
@testable import Sinew

/// A phone's records, in memory, for the sharing tests.
@MainActor
final class MemoryLocal: SharingLocal {
    var sharing = SharingState()
    var chain: [SignedObject] = []
    var payloads: [String: RecordPayload] = [:]
    var files: [UUID: Data] = [:]
    var refs: [UUID: BlobRef] = [:]
    var retired: [Side] = []
    var saves = 0
    var failSaveAttachment = false

    func save() throws { saves += 1 }
    static func key(_ p: RecordPayload) -> String {
        if case .line(let d) = p { return "line-\(d.id.rawValue)|line" }
        return p.recordID + "|" + p.type.rawValue
    }
    func put(_ p: RecordPayload) { payloads[Self.key(p)] = p }
    func localPayloads() -> [RecordPayload] { Array(payloads.values) }
    var people: [PersonData] { payloads.values.compactMap { if case .person(let d) = $0 { return d } else { return nil } } }
    func scope(for payload: RecordPayload) -> Scope { ScopePolicy(people: people).scope(for: payload) }
    func localMembers() -> [MemberData] { payloads.values.compactMap { if case .member(let d) = $0 { return d } else { return nil } } }
    func localLines() -> [LineData] { payloads.values.compactMap { if case .line(let d) = $0 { return d } else { return nil } } }
    func retiredLines() -> [Side] { retired }
    func blobRef(for attachmentID: UUID) -> BlobRef? { refs[attachmentID] }
    func attachment(_ id: UUID) -> Data? { files[id] }
    func remember(_ ref: BlobRef, for attachmentID: UUID) { refs[attachmentID] = ref }
    func hasAttachment(_ id: UUID) -> Bool { files[id] != nil }
    func saveAttachment(_ data: Data, id: UUID) throws {
        if failSaveAttachment { throw RelayError.offline }
        files[id] = data
    }
    func apply(_ payload: RecordPayload) {
        if case .deletion(let type, let id) = payload { payloads[id + "|" + type.rawValue] = nil } else { put(payload) }
    }
    func removeLine(_ side: Side) { payloads["line-\(side.rawValue)|line"] = nil }
    func hasRecord(_ payload: RecordPayload) -> Bool { payloads[Self.key(payload)] != nil }
    func person(_ id: UUID) -> PersonData? { people.first { $0.id == id } }
}

/// One phone: identity, keys, records, and a connection to the shared relay.
@MainActor
struct Phone {
    let identity: DeviceIdentity
    let keys = MemoryKeyStore()
    let local = MemoryLocal()
    let server: MemoryRelayServer
    let familyID: String
    let pin: String

    init(server: MemoryRelayServer, familyID: String, pin: String? = nil, identity: DeviceIdentity = .generate()) {
        self.identity = identity
        self.server = server
        self.familyID = familyID
        self.pin = pin ?? identity.signPub.sha256.hex
    }

    var core: SyncCore {
        SyncCore(relay: MemoryRelay(server: server, identity: identity), local: local, keys: keys, identity: identity,
                 familyID: familyID, pin: pin)
    }
    var keeper: KeeperSync { KeeperSync(core: core) }
    var member: MemberSync { MemberSync(core: core) }
}

@MainActor
final class SyncCoreTests: XCTestCase {
    var server: MemoryRelayServer!
    let familyID = Data.random(16).hex
    let recovery = VaultKeys(seed: VaultKeys.generateSeed()).recoverySigningKey

    let me = PersonData(givenName: "Graham", side: .core)
    let mom = PersonData(givenName: "Mom", side: .sideA)
    let wifeDad = PersonData(givenName: "Wife's dad", side: .sideB)

    override func setUp() async throws { server = MemoryRelayServer() }

    /// A keeper with one person in each of core, sideA and sideB, and two lines, published.
    func startFamily() async throws -> Phone {
        let k = Phone(server: server, familyID: familyID)
        k.local.put(.settings(SettingsData(familyName: "Deno")))
        k.local.put(.line(LineData(id: .sideA, name: "Mom's family")))
        k.local.put(.line(LineData(id: .sideB, name: "Wife's family", colorIndex: 1)))
        for p in [me, mom, wifeDad] { k.local.put(.person(p)) }
        try await KeeperSync.createFamily(relay: MemoryRelay(server: server, identity: k.identity), local: k.local, keys: k.keys,
                                          identity: k.identity, familyID: familyID,
                                          recoveryPub: recovery.publicKey.x963Representation)
        try await k.keeper.sync()
        return k
    }

    /// Admits a relative with these scopes, the way the keeper's phone does after the safety code matches.
    func admit(_ keeper: Phone, scopes: [Scope], role: Role = .contributor) async throws -> Phone {
        let r = Phone(server: server, familyID: familyID, pin: keeper.pin)
        let m = ManifestMember(memberID: r.identity.memberID, signPub: r.identity.signPub, agreePub: r.identity.agreePub,
                               role: role, scopes: scopes)
        keeper.local.sharing.pendingMembers.append(m)
        keeper.local.put(.member(MemberData(memberID: m.memberID, name: "Relative", role: role, scopes: scopes)))
        try await keeper.keeper.sync()
        return r
    }

    func names(_ p: Phone) -> Set<String> { Set(p.local.people.map(\.givenName)) }

    // MARK: Publish and pull

    /// Fable D2: a phone that dropped the other last names on an older build receives them once after updating,
    /// without the keeper editing the person again; the replay happens only once.
    func testPeopleReplayedOnceAfterUpdate() async throws {
        let k = try await startFamily()
        var named = mom; named.otherNames = ["Carter"]
        k.local.put(.person(named))
        try await k.keeper.sync()
        let brother = try await admit(k, scopes: [.core, .sideA])
        _ = try await brother.member.pull()
        XCTAssertTrue(brother.local.sharing.replayedPeople)

        // As an older build left it: the field dropped, the marker not yet set.
        var dropped = named; dropped.otherNames = nil
        brother.local.put(.person(dropped))
        brother.local.sharing.replayedPeople = false
        _ = try await brother.member.pull()
        XCTAssertEqual(brother.local.person(mom.id)?.otherNames, ["Carter"])
        XCTAssertTrue(brother.local.sharing.replayedPeople)

        brother.local.put(.person(dropped))
        _ = try await brother.member.pull()
        XCTAssertNil(brother.local.person(mom.id)?.otherNames)
    }

    func testPublishThenPullShowsOnlyGrantedLines() async throws {
        let k = try await startFamily()
        let brother = try await admit(k, scopes: [.core, .sideA])
        let r1 = try await brother.member.pull()
        XCTAssertEqual(r1, .updated)
        XCTAssertEqual(names(brother), ["Graham", "Mom"])
        XCTAssertEqual(brother.local.localLines().map(\.name), ["Mom's family"])
        // Nothing new: a second pull changes nothing and still checks out.
        let r2 = try await brother.member.pull()
        XCTAssertEqual(r2, .updated)
        XCTAssertEqual(names(brother), ["Graham", "Mom"])
    }

    func testWaitingThenRemoved() async throws {
        let k = try await startFamily()
        let r = Phone(server: server, familyID: familyID, pin: k.pin)
        let r3 = try await r.member.pull()
        XCTAssertEqual(r3, .waiting)
        let brother = try await admit(k, scopes: [.core, .sideA])
        _ = try await brother.member.pull()
        k.local.payloads["member-\(brother.identity.memberID)|member"] = nil
        k.local.sharing.pendingRemovals.append(brother.identity.memberID)
        try await k.keeper.sync()
        let r4 = try await brother.member.pull()
        XCTAssertEqual(r4, .removed)
        // Every scope the brother held has a new key, and records were sealed again under it.
        let m = try XCTUnwrap(server.manifest)
        XCTAssertEqual(m.epoch(.core), 2)
        XCTAssertEqual(m.epoch(.sideA), 2)
        XCTAssertEqual(m.epoch(.sideB), 1)
        for (_, r) in server.records["sideA"]! {
            XCTAssertEqual(try WireJSON.decode(RecordEnvelope.self, r.object.body).epoch, 2)
        }
    }

    func testRemovalKeepsOtherRelativesWorking() async throws {
        let k = try await startFamily()
        let brother = try await admit(k, scopes: [.core, .sideA])
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        _ = try await daughter.member.pull()
        k.local.payloads["member-\(brother.identity.memberID)|member"] = nil
        k.local.sharing.pendingRemovals.append(brother.identity.memberID)
        try await k.keeper.sync()
        XCTAssertNil(server.manifest?.member(brother.identity.memberID))
        XCTAssertTrue(k.local.sharing.pendingRemovals.isEmpty)
        k.local.put(.person(PersonData(givenName: "Aunt", side: .sideA)))
        try await k.keeper.sync()
        let r5 = try await daughter.member.pull()
        XCTAssertEqual(r5, .updated)
        XCTAssertEqual(names(daughter), ["Graham", "Mom", "Wife's dad", "Aunt"])
    }

    // MARK: Rescoping (CR-10) and widening (protocol 1.2, item 3)

    func testNarrowingIsAutomaticAndRemovesTheItem() async throws {
        let k = try await startFamily()
        let brother = try await admit(k, scopes: [.core])
        _ = try await brother.member.pull()
        XCTAssertTrue(names(brother).contains("Graham"))
        var moved = me
        moved.side = .sideB
        k.local.put(.person(moved))
        let report = try await k.keeper.sync()
        XCTAssertTrue(report.waitingForConfirmation.isEmpty)
        _ = try await brother.member.pull()
        XCTAssertFalse(names(brother).contains("Graham"))
    }

    func testWideningWaitsForTheKeeperAndNeverVanishesForReadersOfBoth() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        let brother = try await admit(k, scopes: [.core])
        _ = try await daughter.member.pull()
        _ = try await brother.member.pull()
        var moved = mom
        moved.side = .core
        k.local.put(.person(moved))
        let report = try await k.keeper.sync()
        XCTAssertEqual(report.waitingForConfirmation.count, 1)
        XCTAssertEqual(report.waitingForConfirmation.first?.newReaders, 1)
        _ = try await brother.member.pull()
        XCTAssertFalse(names(brother).contains("Mom"), "Not shown wider before the keeper confirms")
        k.local.sharing.confirmedWidening[report.waitingForConfirmation[0].key] = Scope.core.rawValue
        let after = try await k.keeper.sync()
        XCTAssertTrue(after.waitingForConfirmation.isEmpty)
        _ = try await brother.member.pull()
        XCTAssertTrue(names(brother).contains("Mom"))
        // The daughter reads both scopes: the deletion in sideA must not remove the record now in core.
        _ = try await daughter.member.pull()
        XCTAssertTrue(names(daughter).contains("Mom"))
    }

    // MARK: Lines (protocol 1.2)

    func testNewLineSharedThenTakenAwayThenRetired() async throws {
        let k = try await startFamily()
        let son = try await admit(k, scopes: [.core])
        let line = Side.newLine()
        k.local.put(.line(LineData(id: line, name: "Former wife's family", colorIndex: 2)))
        let grandma = PersonData(givenName: "Grandma B", side: line)
        k.local.put(.person(grandma))
        k.local.put(.member(MemberData(memberID: son.identity.memberID, name: "Son", role: .viewer,
                                       scopes: [.core, Scope(side: line)])))
        try await k.keeper.sync()
        XCTAssertEqual(server.manifest?.epoch(Scope(side: line)), 1)
        _ = try await son.member.pull()
        XCTAssertTrue(names(son).contains("Grandma B"))
        XCTAssertTrue(son.local.localLines().contains { $0.name == "Former wife's family" }, "\(son.local.payloads.keys.sorted())")
        // Taking the line away raises its epoch in the same manifest.
        k.local.put(.member(MemberData(memberID: son.identity.memberID, name: "Son", role: .viewer, scopes: [.core])))
        try await k.keeper.sync()
        XCTAssertEqual(server.manifest?.epoch(Scope(side: line)), 2)
        _ = try await son.member.pull()
        XCTAssertFalse(names(son).contains("Grandma B"))
        // Retire it once it's empty.
        k.local.payloads[grandma.id.uuidString + "|person"] = nil
        k.local.payloads["line-\(line.rawValue)|line"] = nil
        k.local.retired = [line]
        try await k.keeper.sync()
        XCTAssertEqual(server.manifest?.retired, [line.rawValue])
        XCTAssertNil(server.records[line.rawValue])
        let r6 = try await son.member.pull()
        XCTAssertEqual(r6, .updated)
    }

    func testThirteenthLineIsRefusedOnThisPhone() async throws {
        let k = try await startFamily()
        for i in 0..<11 { k.local.put(.line(LineData(id: .newLine(), name: "Line \(i)"))) }
        do { try await k.keeper.sync(); XCTFail() } catch { XCTAssertEqual(error as? SyncFailure, .tooManyLines) }
    }

    // MARK: Failures part-way (CR-13, CR-15, CR-16, CR-11)

    func testPublishStoppedPartWayFinishesNextTime() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        for i in 0..<3 { k.local.put(.person(PersonData(givenName: "B\(i)", side: .sideB))) }
        k.local.put(.person(PersonData(givenName: "A0", side: .sideA)))
        var batches = 0
        server.failBefore = { name in
            if name == "batch" { batches += 1; return batches == 2 }
            return false
        }
        do { try await k.keeper.sync(); XCTFail() } catch {}
        server.failBefore = { _ in false }
        try await k.keeper.sync()
        let r7 = try await daughter.member.pull()
        XCTAssertEqual(r7, .updated)
        XCTAssertTrue(names(daughter).isSuperset(of: ["B0", "B1", "B2", "A0"]))
    }

    func testLostRepliesAreCaughtUp() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        k.local.put(.person(PersonData(givenName: "New", side: .sideA)))
        server.loseReply = { $0 == "batch" || $0 == "putHead" }
        do { try await k.keeper.sync(); XCTFail() } catch {}
        server.loseReply = { _ in false }
        k.local.put(.person(PersonData(givenName: "Newer", side: .sideA)))
        try await k.keeper.sync()
        let r8 = try await daughter.member.pull()
        XCTAssertEqual(r8, .updated)
        XCTAssertTrue(names(daughter).isSuperset(of: ["New", "Newer"]))
    }

    func testLostManifestReplyIsCaughtUp() async throws {
        let k = try await startFamily()
        server.loseReply = { $0 == "manifest" }
        let r = Phone(server: server, familyID: familyID, pin: k.pin)
        let m = ManifestMember(memberID: r.identity.memberID, signPub: r.identity.signPub, agreePub: r.identity.agreePub,
                               role: .viewer, scopes: [.core])
        k.local.sharing.pendingMembers.append(m)
        k.local.put(.member(MemberData(memberID: m.memberID, name: "R", role: .viewer, scopes: [.core])))
        do { try await k.keeper.sync(); XCTFail() } catch {}
        server.loseReply = { _ in false }
        try await k.keeper.sync()
        XCTAssertEqual(server.chain.count, 2, "No second manifest for the same change")
        let r9 = try await r.member.pull()
        XCTAssertEqual(r9, .updated)
    }

    func testFailedDownloadIsRetriedNotSkipped() async throws {
        let k = try await startFamily()
        let photoFile = UUID()
        k.local.files[photoFile] = Data("jpeg".utf8)
        k.local.put(.photo(PhotoData(attachmentID: photoFile, caption: "Mom at 20", personIDs: [mom.id])))
        try await k.keeper.sync()
        let brother = try await admit(k, scopes: [.core, .sideA])
        brother.local.failSaveAttachment = true
        do { _ = try await brother.member.pull(); XCTFail() } catch {}
        brother.local.failSaveAttachment = false
        _ = try await brother.member.pull()
        XCTAssertEqual(brother.local.files[photoFile], Data("jpeg".utf8))
    }

    // MARK: Heads (CR-12)

    func testOldHeadIsRefusedAndNothingApplied() async throws {
        let k = try await startFamily()
        let brother = try await admit(k, scopes: [.core, .sideA])
        _ = try await brother.member.pull()
        let oldHead = server.heads["sideA"]!
        let oldRecords = server.records["sideA"]!
        k.local.put(.person(PersonData(givenName: "Uncle", side: .sideA)))
        try await k.keeper.sync()
        _ = try await brother.member.pull()
        // The relay rolls the scope back to the older state.
        server.heads["sideA"] = oldHead
        server.records["sideA"] = oldRecords
        do { _ = try await brother.member.pull(); XCTFail() } catch { XCTAssertEqual(error as? SyncFailure, .incomplete(1)) }
        // A missing head after one was seen is a failure too.
        server.heads["sideA"] = nil
        do { _ = try await brother.member.pull(); XCTFail() } catch { XCTAssertEqual(error as? SyncFailure, .incomplete(1)) }
    }

    func testHiddenRecordIsCaughtByTheDigest() async throws {
        let k = try await startFamily()
        let brother = try await admit(k, scopes: [.core, .sideA])
        k.local.put(.person(PersonData(givenName: "Uncle", side: .sideA)))
        try await k.keeper.sync()
        let uncleKey = server.records["sideA"]!.first { (try? WireJSON.decode(RecordEnvelope.self, $0.value.object.body).rev) == 1
            && $0.key != "line" && $0.key != mom.id.uuidString }!.key
        server.records["sideA"]![uncleKey] = nil
        do { _ = try await brother.member.pull(); XCTFail() } catch {}
        XCTAssertFalse(names(brother).contains("Uncle"))
        XCTAssertFalse(names(brother).contains("Mom"), "Nothing from a scope that fails the check")
    }

    // MARK: Recovery (CR-17, CR-18)

    func testRestoreFromOlderBackupMergesAndReclaims() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        // The backup is taken now.
        let backupPayloads = k.local.payloads
        let backupKeys = k.keys.keys
        // Then more is added and published, and the phone is lost.
        k.local.put(.person(PersonData(givenName: "Added later", side: .sideA)))
        try await k.keeper.sync()
        // New phone: restored records and keys, new device identity, same pin.
        let n = Phone(server: server, familyID: familyID, pin: k.pin)
        n.local.payloads = backupPayloads
        n.keys.keys = backupKeys
        n.local.chain = k.local.chain
        // The recovery key makes this phone the keeper, then it reads what the relay holds with the restored keys
        // before publishing anything.
        try await n.keeper.reclaim(recovery: recovery)
        let merged = try await n.keeper.mergeFromRelay(try n.core.manifest())
        XCTAssertEqual(merged.added, 1)
        XCTAssertTrue(names(n).contains("Added later"))
        try await n.keeper.sync()
        XCTAssertEqual(server.manifest?.keepers.first?.memberID, n.identity.memberID)
        let r10 = try await daughter.member.pull()
        XCTAssertEqual(r10, .updated)
        XCTAssertTrue(names(daughter).contains("Added later"), "Nothing added after the backup is deleted")
        // The old phone is out.
        do { try await k.keeper.sync(); XCTFail() } catch {}
    }

    // MARK: Fable's sharing review (SR-01 to SR-06)

    /// What a backup holds of a keeper's phone right now.
    struct Backup { var payloads: [String: RecordPayload]; var keys: [String: SymmetricKey]; var chain: [SignedObject]; var refs: [UUID: BlobRef] }
    func backup(_ p: Phone) -> Backup { Backup(payloads: p.local.payloads, keys: p.keys.keys, chain: p.local.chain, refs: [:]) }
    func restore(_ b: Backup, into p: Phone) {
        p.local.payloads = b.payloads
        p.keys.keys = b.keys
        p.local.chain = b.chain
        p.local.refs = b.refs
        var state = SharingState()
        state.restoredNeedsMerge = true
        p.local.sharing = state
    }

    func testSamePhoneRestoreFromOlderBackupLosesNothing() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        let b = backup(k)
        k.local.put(.person(PersonData(givenName: "Added later", side: .sideA)))
        try await k.keeper.sync()
        let son = try await admit(k, scopes: [.core])
        restore(b, into: k)   // same device keys: no take-over
        try await k.keeper.sync()
        XCTAssertNotNil(server.manifest?.member(son.identity.memberID), "A relative added after the backup stays")
        XCTAssertTrue(names(k).contains("Added later"))
        let r = try await daughter.member.pull()
        XCTAssertEqual(r, .updated)
        XCTAssertTrue(names(daughter).contains("Added later"))
    }

    func testTakeOverThenPlainSyncStillMergesFirst() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        let b = backup(k)
        k.local.put(.person(PersonData(givenName: "Added later", side: .sideB)))
        try await k.keeper.sync()
        let n = Phone(server: server, familyID: familyID, pin: k.pin)
        restore(b, into: n)
        try await n.keeper.reclaim(recovery: recovery)
        try await n.keeper.sync()   // no explicit merge: sync does it before writing
        XCTAssertTrue(names(n).contains("Added later"))
        _ = try await daughter.member.pull()
        XCTAssertTrue(names(daughter).contains("Added later"))
    }

    func testRestoreTakesTheServersNewerEditsAndRemovalsAndUploadsNothingAgain() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        let file = UUID()
        k.local.files[file] = Data("jpeg".utf8)
        k.local.put(.photo(PhotoData(attachmentID: file, caption: "Wedding", personIDs: [mom.id])))
        try await k.keeper.sync()
        let b = backup(k)
        var renamed = mom
        renamed.givenName = "Mother"
        k.local.put(.person(renamed))
        k.local.payloads[wifeDad.id.uuidString + "|person"] = nil
        try await k.keeper.sync()
        let n = Phone(server: server, familyID: familyID, pin: k.pin)
        restore(b, into: n)
        n.local.files[file] = Data("jpeg".utf8)   // the backup carries the file itself
        let uploads = server.requests.filter { $0 == "putBlob" }.count
        try await n.keeper.reclaim(recovery: recovery)
        try await n.keeper.sync()
        XCTAssertEqual(server.requests.filter { $0 == "putBlob" }.count, uploads, "No file uploaded again (SR-04)")
        XCTAssertTrue(names(n).contains("Mother"))
        XCTAssertFalse(names(n).contains("Wife's dad"), "A removal since the backup stays removed (SR-03)")
        _ = try await daughter.member.pull()
        XCTAssertEqual(names(daughter), ["Graham", "Mother"])
    }

    func testOlderBackupThanAKeyChangeCanBeCleared() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        let brother = try await admit(k, scopes: [.core, .sideA])
        let b = backup(k)
        k.local.payloads["member-\(brother.identity.memberID)|member"] = nil
        k.local.sharing.pendingRemovals.append(brother.identity.memberID)
        try await k.keeper.sync()   // sideA and core get new keys the backup lacks
        k.local.put(.person(PersonData(givenName: "After removal", side: .sideA)))
        try await k.keeper.sync()
        let n = Phone(server: server, familyID: familyID, pin: k.pin)
        restore(b, into: n)
        try await n.keeper.reclaim(recovery: recovery)
        let report = try await n.keeper.sync()
        XCTAssertGreaterThan(report.unreadable, 0)
        XCTAssertNotNil(server.manifest?.member(daughter.identity.memberID))
        n.local.sharing.dropUnreadable = true
        let after = try await n.keeper.sync()
        XCTAssertEqual(after.unreadable, 0)
        let r = try await daughter.member.pull()
        XCTAssertEqual(r, .updated, "Relatives can read every scope again")
    }

    func testDeletionWaitsWhileTheMovedToScopeFailsItsCheck() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        _ = try await daughter.member.pull()
        var moved = me
        moved.side = .sideA
        k.local.put(.person(moved))
        var heads = 0
        server.failBefore = { name in
            if name == "putHead" { heads += 1; return heads == 2 }
            return false
        }
        do { try await k.keeper.sync(); XCTFail() } catch {}
        server.failBefore = { _ in false }
        do { _ = try await daughter.member.pull() } catch {}
        XCTAssertTrue(names(daughter).contains("Graham"), "The deletion in core waits for sideA to check out")
        try await k.keeper.sync()
        _ = try await daughter.member.pull()
        XCTAssertTrue(names(daughter).contains("Graham"))
    }

    func testOneConfirmationCoversOneMove() async throws {
        let k = try await startFamily()
        _ = try await admit(k, scopes: [.core])
        var moved = mom
        moved.side = .core
        k.local.put(.person(moved))
        let first = try await k.keeper.sync()
        k.local.sharing.confirmedWidening[first.waitingForConfirmation[0].key] = Scope.core.rawValue
        try await k.keeper.sync()
        k.local.put(.person(mom))      // back to sideA (narrowing, automatic)
        try await k.keeper.sync()
        k.local.put(.person(moved))    // wider again: asks again
        let again = try await k.keeper.sync()
        XCTAssertEqual(again.waitingForConfirmation.count, 1)
    }

    // MARK: Fable's re-check (RS-01 to RS-03)

    func testResumedMergeKeepsMovedRecords() async throws {
        for samePhone in [false, true] {
            server = MemoryRelayServer()
            let k = try await startFamily()
            let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
            let b = backup(k)
            var moved = mom
            moved.side = .sideB   // same readers: a move without confirmation
            k.local.put(.person(moved))
            let file = UUID()
            k.local.files[file] = Data("jpeg".utf8)
            k.local.put(.photo(PhotoData(attachmentID: file, caption: "Later", personIDs: [me.id])))
            try await k.keeper.sync()
            let n = samePhone ? k : Phone(server: server, familyID: familyID, pin: k.pin)
            restore(b, into: n)
            n.local.files = [:]
            if !samePhone { try await n.keeper.reclaim(recovery: recovery) }
            var downloads = 0
            server.failBefore = { name in
                if name == "blob" { downloads += 1; return downloads == 1 }
                return false
            }
            do { try await n.keeper.sync(); XCTFail() } catch {}   // the merge stops at the file
            server.failBefore = { _ in false }
            try await n.keeper.sync()
            XCTAssertTrue(names(n).contains("Mom"), "samePhone \(samePhone)")
            _ = try await daughter.member.pull()
            XCTAssertTrue(names(daughter).contains("Mom"), "samePhone \(samePhone)")
        }
    }

    func testMoveIntoRekeyedScopeWithOlderBackupIsKept() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        let brother = try await admit(k, scopes: [.core, .sideA])
        let b = backup(k)
        k.local.payloads["member-\(brother.identity.memberID)|member"] = nil
        k.local.sharing.pendingRemovals.append(brother.identity.memberID)
        try await k.keeper.sync()   // core and sideA re-keyed
        var moved = wifeDad
        moved.side = .sideA
        k.local.put(.person(moved))
        try await k.keeper.sync()
        let n = Phone(server: server, familyID: familyID, pin: k.pin)
        restore(b, into: n)
        try await n.keeper.reclaim(recovery: recovery)
        try await n.keeper.sync()
        XCTAssertTrue(names(n).contains("Wife's dad"), "The old scope's deletion isn't applied while an unreadable copy may be live")
        _ = daughter
    }

    func testMembersFollowTheManifestAfterAnOlderBackup() async throws {
        let k = try await startFamily()
        let brother = try await admit(k, scopes: [.core, .sideA])
        let b = backup(k)
        k.local.payloads["member-\(brother.identity.memberID)|member"] = nil
        k.local.sharing.pendingRemovals.append(brother.identity.memberID)
        try await k.keeper.sync()
        let son = try await admit(k, scopes: [.core])
        let n = Phone(server: server, familyID: familyID, pin: k.pin)
        restore(b, into: n)
        try await n.keeper.reclaim(recovery: recovery)
        try await n.keeper.sync()
        let ids = Set(n.local.localMembers().map(\.memberID))
        XCTAssertTrue(ids.contains(son.identity.memberID), "Shown so the keeper can see and remove them")
        XCTAssertFalse(ids.contains(brother.identity.memberID), "Not listed again after being removed")
        XCTAssertNil(server.manifest?.member(brother.identity.memberID))
    }

    func testLostReplyThenLocalDeleteLeavesTheLineReadable() async throws {
        let k = try await startFamily()
        let daughter = try await admit(k, scopes: [.core, .sideA, .sideB])
        let stray = PersonData(givenName: "Stray", side: .sideA)
        k.local.put(.person(stray))
        server.loseReply = { $0 == "batch" }
        do { try await k.keeper.sync(); XCTFail() } catch {}
        server.loseReply = { _ in false }
        k.local.payloads[stray.id.uuidString + "|person"] = nil
        try await k.keeper.sync()
        let r = try await daughter.member.pull()
        XCTAssertEqual(r, .updated)
        XCTAssertFalse(names(daughter).contains("Stray"))
    }

    func testTakenAwayLineAndRoleDontComeBackAfterAnOlderBackup() async throws {
        let k = try await startFamily()
        let brother = try await admit(k, scopes: [.core, .sideA], role: .contributor)
        let cousin = try await admit(k, scopes: [.core, .sideA])
        let b = backup(k)
        // A removal first, so core gets a key the backup lacks and the newer member record can't be opened (RU-01).
        k.local.payloads["member-\(cousin.identity.memberID)|member"] = nil
        k.local.sharing.pendingRemovals.append(cousin.identity.memberID)
        try await k.keeper.sync()
        k.local.put(.member(MemberData(memberID: brother.identity.memberID, name: "Relative", role: .viewer, scopes: [.core])))
        try await k.keeper.sync()
        let n = Phone(server: server, familyID: familyID, pin: k.pin)
        restore(b, into: n)
        try await n.keeper.reclaim(recovery: recovery)
        try await n.keeper.sync()
        let m = try XCTUnwrap(server.manifest?.member(brother.identity.memberID))
        XCTAssertEqual(m.role, .viewer)
        XCTAssertEqual(m.scopes, [.core])
        XCTAssertEqual(n.local.localMembers().first { $0.memberID == brother.identity.memberID }?.role, .viewer)
    }

    func testRemovalBeforeTheMergeFinishesStaysRemoved() async throws {
        let k = try await startFamily()
        let brother = try await admit(k, scopes: [.core, .sideA])
        let b = backup(k)
        restore(b, into: k)
        k.local.payloads["member-\(brother.identity.memberID)|member"] = nil
        k.local.sharing.pendingRemovals.append(brother.identity.memberID)
        try await k.keeper.sync()
        XCTAssertNil(server.manifest?.member(brother.identity.memberID))
        XCTAssertFalse(k.local.localMembers().contains { $0.memberID == brother.identity.memberID })
    }

    // MARK: Inbox (CR-08, CR-20)

    func testInboxRefusesMemberChangesAndKeepsUnopened() async throws {
        let k = try await startFamily()
        let mother = try await admit(k, scopes: [.core, .sideA])
        _ = try await mother.member.pull()
        try await mother.member.suggest(.condition(ConditionData(personID: mom.id, name: "Diabetes")), note: "")
        try await mother.member.suggest(.member(MemberData(memberID: mother.identity.memberID, name: "Me", role: .keeper,
                                                           scopes: [.core, .sideA, .sideB])), note: "")
        server.inbox["f".padding(toLength: 32, withPad: "f", startingAt: 0)] = HPKESeal.Sealed(enc: Data([1]), ct: Data([2]))
        let result = try await k.keeper.readInbox(known: [])
        XCTAssertEqual(result.new.count, 1)
        XCTAssertEqual(result.refused, 1)
        XCTAssertEqual(result.unopened, 1)
        XCTAssertEqual(server.inbox.count, 2, "The unopened one stays; the refused one is removed")
    }

    func testApprovedSuggestionKeepsTheKeepersAudience() async {
        var change = mom
        change.side = .core
        change.isPrivate = false
        change.notes = "Born in Ohio"
        guard case .person(let merged) = SuggestionMerge.merge(.person(change), over: .person(mom)) else { return XCTFail() }
        XCTAssertEqual(merged.side, .sideA)
        XCTAssertEqual(merged.notes, "Born in Ohio")
        guard case .condition(let c) = SuggestionMerge.merge(.condition(ConditionData(personID: mom.id, sharing: .shared)), over: nil)
        else { return XCTFail() }
        XCTAssertEqual(c.sharing, .keeperOnly)
    }

    func testStateDecodesWithMissingFields() async throws {
        let s = try WireJSON.decode(SharingState.self, Data(#"{"wasMember":true}"#.utf8))
        XCTAssertTrue(s.wasMember)
        XCTAssertTrue(s.published.isEmpty)
    }
}
