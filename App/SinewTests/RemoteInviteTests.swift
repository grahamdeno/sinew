import CryptoKit
import XCTest
@testable import Sinew

/// Remote invitations (change 40): docs/proposals/remote-invite.md, revision 3. Rule names refer to that document.
final class RemoteInviteTests: XCTestCase {
    var f = TestFamily()
    var server: MemoryRelayServer!
    var invite: Invite!
    var rec = RemoteInviteRecord(link: "", name: "", personID: nil, createdAt: Date())
    var saves = 0

    override func setUp() async throws {
        f = TestFamily()
        server = MemoryRelayServer()
        server.chain = [try f.manifest(version: 1, prev: nil, members: [f.member(f.keeper, .keeper, Scope.initial)])]
        invite = Invite(familyID: f.familyID, pin: f.pin, secret: Data.random(32), role: .contributor, scopes: [.core, .sideA], remote: true)
        rec = RemoteInviteRecord(link: invite.url.absoluteString, name: "Linda", personID: nil, createdAt: Date())
        saves = 0
    }

    var keeper: RemoteInviteKeeper { RemoteInviteKeeper(relay: MemoryRelay(server: server, identity: f.keeper), identity: f.keeper) }
    func joiner(_ d: DeviceIdentity) -> RemoteJoiner { RemoteJoiner(relay: MemoryRelay(server: server, identity: d), identity: d) }

    func poll() async throws { try await keeper.poll(&rec) { _ in saves += 1 } }

    /// Posts a join request by link from `d` and returns the attempt as the relative's phone saves it.
    func ask(_ d: DeviceIdentity, name: String = "Linda") async throws -> JoinAttempt {
        let a = try RemoteJoiner.start(invite, me: d, name: name)
        try await MemoryRelay(server: server, identity: d).postRemoteJoin(a.body, inviteID: invite.inviteID)
        return a
    }

    func advance(_ a: inout JoinAttempt, _ d: DeviceIdentity) async throws -> Int? {
        try await joiner(d).advance(&a) { _ in }
    }

    // MARK: Shared vectors

    func testVectorsMatchTheRelayReference() throws {
        // A copy of relay/test/sas-vectors.json, so this test always runs (Fable C6). The relay's tests check that
        // this copy is the same as the file.
        let data = Data(Self.sasVectors.utf8)
        struct V: Decodable {
            var secret: Data; var inviteID: String; var familyID: String; var n: Int; var role: String; var scopes: [String]
            var keeperSignPub: Data; var joinerSignPub: Data; var joinerAgreePub: Data; var nonceJ: Data
            var request: Data; var requestHash: Data; var commit: Data; var sasKey: Data; var revealMAC: Data
            var keeperNonceForSig: Data; var keeperSig: Data
            struct C: Decodable { var keeperNonce: Data; var code: Int }
            var codes: [C]
        }
        let v = try JSONDecoder().decode(V.self, from: data)
        let inv = Invite(familyID: v.familyID, pin: String(repeating: "0", count: 64), secret: v.secret,
                         role: Role(rawValue: v.role)!, scopes: v.scopes.compactMap(Scope.init(rawValue:)))
        XCTAssertEqual(inv.scopes.count, v.scopes.count)
        XCTAssertEqual(inv.inviteID, v.inviteID)
        XCTAssertEqual(SAS.commit(joinerSignPub: v.joinerSignPub, joinerAgreePub: v.joinerAgreePub, nonceJ: v.nonceJ), v.commit)
        XCTAssertEqual(SAS.key(secret: v.secret).withUnsafeBytes { Data($0) }, v.sasKey)
        XCTAssertEqual(SAS.revealMAC(secret: v.secret, inviteID: v.inviteID, n: v.n, nonceJ: v.nonceJ), v.revealMAC)
        XCTAssertEqual(v.request.sha256, v.requestHash)
        let input = SAS.keeperInput(familyID: v.familyID, inviteID: v.inviteID, n: v.n, requestHash: v.requestHash,
                                    keeperNonce: v.keeperNonceForSig)
        XCTAssertTrue(Signatures.verify(v.keeperSig, over: input, signPub: v.keeperSignPub))
        // Signed over different request bytes: refused.
        let other = SAS.keeperInput(familyID: v.familyID, inviteID: v.inviteID, n: v.n, requestHash: Data("{}".utf8).sha256,
                                    keeperNonce: v.keeperNonceForSig)
        XCTAssertFalse(Signatures.verify(v.keeperSig, over: other, signPub: v.keeperSignPub))
        XCTAssertTrue(v.codes.contains { $0.code < 100_000 }, "one code has a leading zero")
        for c in v.codes {
            let code = SAS.code(.init(invite: inv, n: v.n, commit: v.commit, keeperSignPub: v.keeperSignPub, joinerSignPub: v.joinerSignPub,
                                      joinerAgreePub: v.joinerAgreePub, keeperNonce: c.keeperNonce, nonceJ: v.nonceJ))
            XCTAssertEqual(code, c.code)
        }
        XCTAssertEqual(SAS.format(41726), "041 726")
        XCTAssertEqual(SAS.parse("041 726"), 41726)
        XCTAssertEqual(SAS.parse("041-726"), 41726)
        XCTAssertNil(SAS.parse("41726"))
        XCTAssertNil(SAS.parse("04172a"))
    }

    static let sasVectors = #"""
{
  "secret": "BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=",
  "inviteID": "4bb06f8e4e3a7715d201d573d0aa4237",
  "familyID": "0123456789abcdef0123456789abcdef",
  "n": 1,
  "role": "contributor",
  "scopes": [
    "ln-0123456789abcdef",
    "core"
  ],
  "keeperSignPub": "BBr9NVYE9Xg54MpcHvD1eiTDTRFS6HhzcrO40KkV07DTXVDy1JflfZ8GL51Wb/+5rumxSc5SKYZpgmSa+Kalyzw=",
  "joinerSignPub": "BAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4OTo7PD0+P0A=",
  "joinerAgreePub": "BMfGxcTDwsHAv769vLu6ubi3trW0s7KxsK+urayrqqmop6alpKOioaCfnp2cm5qZmJeWlZSTkpGQj46NjIuKiYg=",
  "nonceJ": "ERERERERERERERERERERERERERERERERERERERERERE=",
  "request": "eyJhZ3JlZVB1YiI6IngiLCJjb21taXQiOiJ5IiwibWFjIjoieiIsInNlYWxlZE5hbWUiOiJ3Iiwic2lnblB1YiI6InYifQ==",
  "requestHash": "6MjM7NLT18VmwR3EwpnKZmvb/jko1OqY5qvPKe4sv/o=",
  "commit": "EUXZ3+jq9Cuq4wxeHblzfMKz5Y8N54a+SbkXjlCkSq0=",
  "sasKey": "fKbS0in/FBt3VwTnI1epOIMZ28jiVWfhz4jGgXbp8mM=",
  "revealMAC": "TVxtdwm3Y1aSwG9128+boMM9hsXI35x2s8w17NGF6Xc=",
  "keeperNonceForSig": "IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI=",
  "keeperSig": "T58sy1hPikkDDaTKpM+CsXJ+tUy/uIlDN4wosJYz7vfYmwCQlV9V0ACjT+ZVksSTsLI8Ls2CtGd5Pv00G1ZnJQ==",
  "codes": [
    {
      "keeperNonce": "IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI=",
      "code": 363296
    },
    {
      "keeperNonce": "IyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyM=",
      "code": 41726
    }
  ]
}
"""#

    // MARK: The whole exchange

    func testRelativeReadsCodeAndKeeperTypesIt() async throws {
        let linda = DeviceIdentity.generate()
        var a = try await ask(linda)
        let nothingYet = try await advance(&a, linda)
        XCTAssertNil(nothingYet, "no code before the keeper answers")
        try await poll()
        XCTAssertEqual(rec.requests.count, 1)
        XCTAssertTrue(rec.ready.isEmpty, "no code on the keeper's side before the reveal (J3)")
        let code = try await advance(&a, linda)
        XCTAssertNotNil(code)
        XCTAssertTrue(a.revealed)
        try await poll()
        XCTAssertEqual(rec.ready.count, 1)
        // A typing mistake does not stop the invitation.
        XCTAssertEqual(keeper.check((code! + 1) % 1_000_000, &rec), .wrong)
        // Nobody can be added before the right code is typed (C1).
        let readyHash = rec.ready[0].hash
        XCTAssertNil(RemoteInviteKeeper.candidate(rec, hash: readyHash))
        guard case .match(let hash) = keeper.check(code!, &rec) else { return XCTFail("the right code matches") }
        XCTAssertNotNil(RemoteInviteKeeper.candidate(rec, hash: hash))
        // Added once only: afterwards there is nothing left to add (C1, C4).
        var after = rec
        after.markAdded()
        XCTAssertNil(RemoteInviteKeeper.candidate(after, hash: hash))
        XCTAssertEqual(after.link, "")
        // An expired invitation can't be added (C5).
        var old = rec
        old.createdAt = Date().addingTimeInterval(-25 * 3600)
        XCTAssertNil(RemoteInviteKeeper.candidate(old, hash: hash))
        // The keys added are the ones in the checked request (K5).
        let j = try WireJSON.decode(JoinRequest.self, rec.requests[hash]!.body)
        XCTAssertEqual(j.signPub, linda.signPub)
        XCTAssertEqual(try j.open(secret: invite.secret), "Linda")
    }

    func testFiveWrongCodesStopTheInvitation() async throws {
        let linda = DeviceIdentity.generate()
        var a = try await ask(linda)
        try await poll()
        let code = try await advance(&a, linda)!
        try await poll()
        for n in 1..<RemoteInviteKeeper.maxWrongCodes {
            XCTAssertEqual(keeper.check((code + n) % 1_000_000, &rec), .wrong)
        }
        XCTAssertEqual(keeper.check((code + RemoteInviteKeeper.maxWrongCodes) % 1_000_000, &rec), .dead)
        XCTAssertTrue(rec.dead)
        XCTAssertEqual(keeper.check(code, &rec), .dead, "dead stays dead (K4)")
    }

    // MARK: Keeper's phone rules

    func testRequestWithoutCommitIsNeverAddable() async throws {   // K1
        let old = try JoinRequest.make(invite: invite, me: DeviceIdentity.generate(), name: "Linda")
        try await MemoryRelay(server: server, identity: f.relative).postRemoteJoin(try WireJSON.encode(old), inviteID: invite.inviteID)
        try await poll()
        XCTAssertTrue(rec.needsUpdate)
        XCTAssertTrue(rec.requests.isEmpty)
        XCTAssertTrue(server.keeperNonces.isEmpty)
    }

    func testRequestNotMadeWithTheSecretIsIgnored() async throws {
        let other = Invite(familyID: f.familyID, pin: f.pin, secret: Data.random(32), role: .contributor, scopes: [.core])
        let a = try RemoteJoiner.start(other, me: DeviceIdentity.generate(), name: "Someone")
        try await MemoryRelay(server: server, identity: f.relative).postRemoteJoin(a.body, inviteID: invite.inviteID)
        try await poll()
        XCTAssertTrue(rec.requests.isEmpty)
        XCTAssertFalse(rec.dead)
    }

    func testOneNoncePerRequestEvenWhenTheReplyIsLost() async throws {   // K2
        _ = try await ask(DeviceIdentity.generate())
        server.loseReply = { $0 == "putKeeperNonce" }
        do { try await poll(); XCTFail("lost reply") } catch {}
        XCTAssertGreaterThan(saves, 0, "saved before sending")
        let first = rec.requests.values.first!
        server.loseReply = { _ in false }
        try await poll()
        XCTAssertEqual(rec.requests.values.first!.keeperNonce, first.keeperNonce)
        XCTAssertEqual(server.keeperNonces["\(invite.inviteID)/1"], first.answer)
        XCTAssertFalse(rec.dead)
    }

    func testDifferentRequestUnderAnAnsweredNumberStopsTheInvitation() async throws {   // X1
        _ = try await ask(DeviceIdentity.generate())
        try await poll()
        // The relay swaps request 1 for another one made with the link, chosen after seeing the keeper's nonce.
        let swapped = try RemoteJoiner.start(invite, me: DeviceIdentity.generate(), name: "Linda")
        server.rawJoins[invite.inviteID]![0] = swapped.body
        try await poll()
        XCTAssertTrue(rec.dead)
        XCTAssertTrue(rec.requests.isEmpty, "the requests and the secret are cleared once stopped (C4)")
        XCTAssertEqual(rec.link, "")
    }

    func testAtMostThreeRequestsAnsweredWhateverTheRelaySays() async throws {   // K3
        for _ in 0..<5 {
            let a = try RemoteJoiner.start(invite, me: DeviceIdentity.generate(), name: "Linda")
            server.rawJoins[invite.inviteID, default: []].append(a.body)   // the relay ignores its own limit
        }
        try await poll()
        XCTAssertEqual(rec.requests.count, 3)
        XCTAssertEqual(server.keeperNonces.count, 3)
        XCTAssertTrue(rec.severalPhones, "more than one phone answered (K6)")
    }

    func testRevealThatDoesNotMatchTheCommitStopsTheInvitation() async throws {   // K4
        _ = try await ask(DeviceIdentity.generate())
        try await poll()
        let wrong = Data.random(32)
        let reveal = RevealObject(nonceJ: wrong, mac: SAS.revealMAC(secret: invite.secret, inviteID: invite.inviteID, n: 1, nonceJ: wrong))
        server.reveals["\(invite.inviteID)/1"] = try WireJSON.encode(reveal)
        try await poll()
        XCTAssertTrue(rec.dead)
        XCTAssertTrue(rec.ready.isEmpty)
    }

    func testRevealWithABadMACStopsTheInvitation() async throws {   // K4
        let linda = DeviceIdentity.generate()
        let a = try await ask(linda)
        try await poll()
        let reveal = RevealObject(nonceJ: a.nonceJ, mac: Data.random(32))
        server.reveals["\(invite.inviteID)/1"] = try WireJSON.encode(reveal)
        try await poll()
        XCTAssertTrue(rec.dead)
    }

    func testExpiredInvitationIsNotAnswered() async throws {
        _ = try await ask(DeviceIdentity.generate())
        rec.createdAt = Date().addingTimeInterval(-25 * 3600)
        try await poll()
        XCTAssertTrue(rec.dead)
        XCTAssertTrue(server.keeperNonces.isEmpty)
    }

    // MARK: Relative's phone rules

    func testRelativeRefusesASecondDifferentKeeperNonce() async throws {   // J1a
        let linda = DeviceIdentity.generate()
        var a = try await ask(linda)
        try await poll()
        _ = try await advance(&a, linda)
        // A different (validly signed) answer appears for the same request.
        var fresh = RemoteInviteRecord(link: invite.url.absoluteString, name: "Linda", personID: nil, createdAt: Date())
        let k = keeper
        server.keeperNonces = [:]
        try await k.poll(&fresh) { _ in }
        XCTAssertNotEqual(fresh.requests.values.first?.keeperNonce, a.keeperNonce)
        let code = try await advance(&a, linda)
        XCTAssertNil(code)
        XCTAssertFalse(a.failed.isEmpty)
    }

    func testRelativeIgnoresAnAnswerFromAnotherKey() async throws {   // J2
        let linda = DeviceIdentity.generate()
        var a = try await ask(linda)
        let impostor = DeviceIdentity.generate()
        let nonce = Data.random(32)
        let sig = try impostor.signing.signature(for: SAS.keeperInput(familyID: invite.familyID, inviteID: invite.inviteID, n: 1,
                                                                       requestHash: a.body.sha256, keeperNonce: nonce)).rawRepresentation
        server.keeperNonces["\(invite.inviteID)/1"] = try WireJSON.encode(KeeperNonceObject(keeperNonce: nonce, keeperSignPub: impostor.signPub, sig: sig))
        let code = try await advance(&a, linda)
        XCTAssertNil(code)
        XCTAssertNil(a.keeperNonce)
        XCTAssertTrue(server.reveals.isEmpty, "nothing revealed to an answer the keeper didn't sign")
    }

    func testRelativeIgnoresAnAnswerSignedForAnotherRequest() async throws {   // X1, J2
        let linda = DeviceIdentity.generate()
        var a = try await ask(linda)
        let nonce = Data.random(32)
        let sig = try f.keeper.signing.signature(for: SAS.keeperInput(familyID: invite.familyID, inviteID: invite.inviteID, n: 1,
                                                                       requestHash: Data("other".utf8).sha256, keeperNonce: nonce)).rawRepresentation
        server.keeperNonces["\(invite.inviteID)/1"] = try WireJSON.encode(KeeperNonceObject(keeperNonce: nonce, keeperSignPub: f.keeper.signPub, sig: sig))
        let code = try await advance(&a, linda)
        XCTAssertNil(code)
        XCTAssertTrue(server.reveals.isEmpty)
    }

    func testNothingAfterTheKeeperCancels() async throws {   // K4
        let linda = DeviceIdentity.generate()
        var a = try await ask(linda)
        try await poll()
        try await MemoryRelay(server: server, identity: f.keeper).closeInvite(invite.inviteID)
        do { _ = try await advance(&a, linda); XCTFail("closed") } catch {}
        do { try await MemoryRelay(server: server, identity: linda).postRemoteJoin(a.body, inviteID: invite.inviteID); XCTFail("closed") } catch {}
    }

    // MARK: Links

    func testLinkFoundInsidePastedMessage() {
        let text = "Linda, here's your invitation to our family in Sinew.\n\(invite.url.absoluteString)\nThen call me."
        let found = Invite(pasted: text)
        XCTAssertEqual(found, invite)
        XCTAssertEqual(found?.remote, true)
        XCTAssertNil(Invite(pasted: "no link here"))
        // An in-person QR invitation is not marked remote.
        var inPerson = invite!
        inPerson.remote = false
        XCTAssertEqual(Invite(url: inPerson.url)?.remote, false)
    }

    func testInPersonRequestIsUnchanged() throws {
        // No commit: the MAC input and the JSON are what they were before change 40.
        let j = try JoinRequest.make(invite: invite, me: f.relative, name: "Linda")
        XCTAssertNil(j.commit)
        XCTAssertFalse(String(decoding: try WireJSON.encode(j), as: UTF8.self).contains("commit"))
        XCTAssertEqual(try j.open(secret: invite.secret), "Linda")
        // A commit can't be stripped or added without breaking the MAC.
        var stripped = try JoinRequest.make(invite: invite, me: f.relative, name: "Linda", commit: Data.random(32))
        stripped.commit = nil
        XCTAssertThrowsError(try stripped.open(secret: invite.secret))
    }
}
