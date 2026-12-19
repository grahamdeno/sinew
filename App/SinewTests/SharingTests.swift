import CryptoKit
import XCTest
@testable import Sinew

/// A small family with one keeper and one relative, for the sharing tests.
struct TestFamily {
    let familyID = Data.random(16).hex
    let keeper = DeviceIdentity.generate()
    let relative = DeviceIdentity.generate()
    let recovery = VaultKeys(seed: VaultKeys.generateSeed()).recoverySigningKey
    var keys: [Scope: SymmetricKey] = Dictionary(uniqueKeysWithValues: Scope.initial.map { ($0, SymmetricKey(size: .bits256)) })

    var pin: String { keeper.signPub.sha256.hex }

    func member(_ d: DeviceIdentity, _ role: Role, _ scopes: [Scope]) -> ManifestMember {
        ManifestMember(memberID: d.memberID, signPub: d.signPub, agreePub: d.agreePub, role: role, scopes: scopes)
    }

    func manifest(version: Int, prev: SignedObject?, members: [ManifestMember], signer: P256.Signing.PrivateKey? = nil,
                  epochs: [String: Int] = ["core": 1, "sideA": 1, "sideB": 1, "private": 1], retired: [String] = []) throws -> SignedObject {
        let m = Manifest(familyID: familyID, version: version, prevHash: prev?.body.sha256.hex ?? "", members: members,
                         epochs: epochs, recoveryPub: recovery.publicKey.x963Representation, retired: retired)
        return try SignedObject.make(m, signer: signer ?? keeper.signing)
    }

    func twoVersionChain() throws -> [SignedObject] {
        let v1 = try manifest(version: 1, prev: nil, members: [member(keeper, .keeper, Scope.initial)])
        let v2 = try manifest(version: 2, prev: v1, members: [member(keeper, .keeper, Scope.initial),
                                                               member(relative, .contributor, [.core, .sideA])])
        return [v1, v2]
    }
}

final class SharingTests: XCTestCase {
    func testManifestChainVerifies() throws {
        let f = TestFamily()
        let m = try ManifestChain.verify(try f.twoVersionChain(), familyID: f.familyID, pin: f.pin)
        XCTAssertEqual(m.version, 2)
        XCTAssertEqual(m.member(f.relative.memberID)?.role, .contributor)
    }

    func testManifestChainRejectsWrongPin() throws {
        let f = TestFamily()
        XCTAssertThrowsError(try ManifestChain.verify(try f.twoVersionChain(), familyID: f.familyID,
                                                      pin: DeviceIdentity.generate().signPub.sha256.hex))
    }

    func testManifestChainRejectsUnchainedAndForeignSigner() throws {
        let f = TestFamily()
        let chain = try f.twoVersionChain()
        // Skipping a version breaks the chain.
        let v3 = try f.manifest(version: 3, prev: chain[0], members: [f.member(f.keeper, .keeper, Scope.initial)])
        XCTAssertThrowsError(try ManifestChain.verify(chain + [v3], familyID: f.familyID, pin: f.pin))
        // A contributor can't sign a manifest.
        let bad = try f.manifest(version: 3, prev: chain[1], members: [f.member(f.relative, .keeper, Scope.initial)],
                                 signer: f.relative.signing)
        XCTAssertThrowsError(try ManifestChain.verify(chain + [bad], familyID: f.familyID, pin: f.pin))
    }

    func testRecoveryKeyMaySignNextManifest() throws {
        let f = TestFamily()
        let chain = try f.twoVersionChain()
        let newKeeper = DeviceIdentity.generate()
        let others = [f.member(f.relative, .contributor, [.core, .sideA])]
        let raised = ["core": 2, "sideA": 2, "sideB": 2, "private": 2]
        // The recovery key must move every key on, and may change only the keeper (CR-31).
        let same = try f.manifest(version: 3, prev: chain[1], members: [f.member(newKeeper, .keeper, Scope.initial)] + others,
                                  signer: f.recovery)
        XCTAssertThrowsError(try ManifestChain.verify(chain + [same], familyID: f.familyID, pin: f.pin))
        let dropped = try f.manifest(version: 3, prev: chain[1], members: [f.member(newKeeper, .keeper, Scope.initial)],
                                     signer: f.recovery, epochs: raised)
        XCTAssertThrowsError(try ManifestChain.verify(chain + [dropped], familyID: f.familyID, pin: f.pin))
        let v3 = try f.manifest(version: 3, prev: chain[1], members: [f.member(newKeeper, .keeper, Scope.initial)] + others,
                                signer: f.recovery, epochs: raised)
        XCTAssertEqual(try ManifestChain.verify(chain + [v3], familyID: f.familyID, pin: f.pin).keepers.first?.memberID,
                       newKeeper.memberID)
    }

    // MARK: Protocol 1.2 rejection cases (item 7), the same ones the relay's tests check

    func testLineRulesOnTheChain() throws {
        let f = TestFamily()
        let chain = try f.twoVersionChain()
        let line = "ln-0123456789abcdef"
        let base = ["core": 1, "sideA": 1, "sideB": 1, "private": 1]
        let keeper = f.member(f.keeper, .keeper, Scope.initial)
        let rel = f.member(f.relative, .contributor, [.core, .sideA])
        func next(_ members: [ManifestMember], _ epochs: [String: Int], _ retired: [String] = []) throws -> [SignedObject] {
            chain + [try f.manifest(version: 3, prev: chain[1], members: members, epochs: epochs, retired: retired)]
        }
        // A new line is fine; uppercase or unknown names aren't.
        XCTAssertNoThrow(try ManifestChain.verify(try next([keeper, rel], base.merging([line: 1]) { a, _ in a }), familyID: f.familyID, pin: f.pin))
        XCTAssertThrowsError(try ManifestChain.verify(try next([keeper, rel], base.merging(["ln-0123456789ABCDEF": 1]) { a, _ in a }),
                                                      familyID: f.familyID, pin: f.pin))
        // A 13th line.
        var many = base
        for i in 0..<11 { many[String(format: "ln-%016x", i + 1)] = 1 }
        XCTAssertThrowsError(try ManifestChain.verify(try next([keeper, rel], many), familyID: f.familyID, pin: f.pin))
        // A line taken from a member without a new key.
        let narrowed = f.member(f.relative, .contributor, [.core])
        XCTAssertThrowsError(try ManifestChain.verify(try next([keeper, narrowed], base), familyID: f.familyID, pin: f.pin))
        XCTAssertNoThrow(try ManifestChain.verify(try next([keeper, narrowed], base.merging(["sideA": 2]) { _, b in b }),
                                                  familyID: f.familyID, pin: f.pin))
        // A member holding a retired line.
        XCTAssertThrowsError(try ManifestChain.verify(try next([keeper, rel], base, ["sideA"]), familyID: f.familyID, pin: f.pin))
        // Retiring a line removes it from every member in the same manifest.
        XCTAssertNoThrow(try ManifestChain.verify(try next([f.member(f.keeper, .keeper, [.core, .sideB, .private]), narrowed], base, ["sideA"]),
                                                  familyID: f.familyID, pin: f.pin))
        // No manifest without `retired`.
        XCTAssertThrowsError(try WireJSON.decode(Manifest.self, Data(#"{"familyID":"x","version":1,"prevHash":"","members":[],"epochs":{},"recoveryPub":""}"#.utf8)))
    }

    func testHeadAtWrongEpochAndRecordInUnknownLineAreRefused() throws {
        let f = TestFamily()
        let manifest = try ManifestChain.verify(try f.twoVersionChain(), familyID: f.familyID, pin: f.pin)
        let head = try ScopeHead.make(revs: [:], familyID: f.familyID, scope: .sideA, seq: 1, epoch: 2, key: f.keys[.sideA]!,
                                      keeper: f.keeper.signing)
        XCTAssertThrowsError(try ScopeHead.open(head, manifest: manifest) { s, _ in f.keys[s] })
        let line = Scope(side: Side(rawValue: "ln-0123456789abcdef")!)
        let key = SymmetricKey(size: .bits256)
        let rec = try RecordEnvelope.seal(.person(PersonData(givenName: "X")), familyID: f.familyID, scope: line, epoch: 1, rev: 1,
                                          key: key, keeper: f.keeper.signing)
        XCTAssertThrowsError(try RecordEnvelope.open(rec, manifest: manifest) { _, _ in key })
        // A line record names only its own line.
        let other = try RecordEnvelope.seal(.line(LineData(id: .sideB, name: "B")), familyID: f.familyID, scope: .sideA, epoch: 1,
                                            rev: 1, key: f.keys[.sideA]!, keeper: f.keeper.signing)
        XCTAssertThrowsError(try RecordEnvelope.open(other, manifest: manifest) { s, _ in f.keys[s] })
    }

    func testScopeGrantOpensOnlyForItsMember() throws {
        let f = TestFamily()
        let manifest = try ManifestChain.verify(try f.twoVersionChain(), familyID: f.familyID, pin: f.pin)
        let relative = manifest.member(f.relative.memberID)!
        let grant = try ScopeGrant.make(key: f.keys[.sideA]!, familyID: f.familyID, scope: .sideA, epoch: 1, to: relative,
                                        keeper: f.keeper.signing)
        let (scope, epoch, key) = try ScopeGrant.open(grant, manifest: manifest, me: f.relative)
        XCTAssertEqual(scope, .sideA)
        XCTAssertEqual(epoch, 1)
        XCTAssertEqual(key.data, f.keys[.sideA]!.data)
        XCTAssertThrowsError(try ScopeGrant.open(grant, manifest: manifest, me: f.keeper))
        // A grant signed by a non-keeper is refused.
        let forged = try ScopeGrant.make(key: SymmetricKey(size: .bits256), familyID: f.familyID, scope: .sideB, epoch: 1,
                                         to: relative, keeper: f.relative.signing)
        XCTAssertThrowsError(try ScopeGrant.open(forged, manifest: manifest, me: f.relative))
    }

    func testRecordEnvelopeRoundTripAndTamper() throws {
        let f = TestFamily()
        let manifest = try ManifestChain.verify(try f.twoVersionChain(), familyID: f.familyID, pin: f.pin)
        let person = PersonData(givenName: "Carol", familyName: "Deno", side: .sideA)
        let object = try RecordEnvelope.seal(.person(person), familyID: f.familyID, scope: .sideA, epoch: 1, rev: 3,
                                             key: f.keys[.sideA]!, keeper: f.keeper.signing)
        let (env, payload) = try RecordEnvelope.open(object, manifest: manifest) { s, _ in f.keys[s] }
        XCTAssertEqual(env.rev, 3)
        XCTAssertEqual(payload, .person(person))
        // Without the side A key, the record can't be read.
        XCTAssertThrowsError(try RecordEnvelope.open(object, manifest: manifest) { s, _ in s == .sideA ? nil : f.keys[s] })
        // Changing the rev breaks the signature.
        var env2 = try WireJSON.decode(RecordEnvelope.self, object.body)
        env2.rev = 4
        var tampered = object
        tampered.body = try WireJSON.encode(env2)
        XCTAssertThrowsError(try RecordEnvelope.open(tampered, manifest: manifest) { s, _ in f.keys[s] })
    }

    func testScopeHeadRoundTrip() throws {
        let f = TestFamily()
        let manifest = try ManifestChain.verify(try f.twoVersionChain(), familyID: f.familyID, pin: f.pin)
        let revs = ["a": 1, "b": 2]
        let head = try ScopeHead.make(revs: revs, familyID: f.familyID, scope: .core, seq: 5, epoch: 1, key: f.keys[.core]!,
                                      keeper: f.keeper.signing)
        let (h, contents) = try ScopeHead.open(head, manifest: manifest) { s, _ in f.keys[s] }
        XCTAssertEqual(h.seq, 5)
        XCTAssertEqual(contents.digest, ScopeHead.digest(["b": 2, "a": 1]))
        XCTAssertNotEqual(contents.digest, ScopeHead.digest(["a": 1]))
    }

    func testSuggestionRoundTripAndBinding() throws {
        let f = TestFamily()
        let manifest = try ManifestChain.verify(try f.twoVersionChain(), familyID: f.familyID, pin: f.pin)
        let keeper = manifest.keepers[0]
        let s = Suggestion(familyID: f.familyID, suggestionID: "s1", recipients: [keeper.memberID], author: f.relative.memberID,
                           payload: .condition(ConditionData(personID: UUID(), name: "Heart attack")), note: "From Mom",
                           createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let sealed = try Suggestion.seal(s, author: f.relative.signing, to: keeper)
        XCTAssertEqual(try Suggestion.open(sealed, suggestionID: "s1", manifest: manifest, me: f.keeper), s)
        // Moved to another ID, it no longer opens.
        XCTAssertThrowsError(try Suggestion.open(sealed, suggestionID: "s2", manifest: manifest, me: f.keeper))
    }

    func testInviteURLRoundTrip() throws {
        let invite = Invite(familyID: Data.random(16).hex, pin: Data.random(32).hex, secret: Data.random(32),
                            role: .contributor, scopes: [.core, .sideB])
        XCTAssertEqual(Invite(url: invite.url), invite)
        let keeperInvite = Invite(familyID: invite.familyID, pin: invite.pin, secret: invite.secret, role: .keeper, scopes: [.core])
        XCTAssertNil(Invite(url: keeperInvite.url))
        let privateInvite = Invite(familyID: invite.familyID, pin: invite.pin, secret: invite.secret, role: .viewer,
                                   scopes: [.core, .private])
        XCTAssertNil(Invite(url: privateInvite.url))
        var named = invite
        named.hostName = "Margaret"
        XCTAssertEqual(Invite(url: named.url), named)
        XCTAssertEqual(Invite(pasted: "Open Sinew and tap 'Yes, I have an invitation'.\n\(named.url.absoluteString)")?.hostName, "Margaret" as String?)
        var noisy = invite
        noisy.hostName = "Ann\nSmith!!!"
        XCTAssertEqual(Invite(url: noisy.url)?.hostName, "Ann Smith" as String?)
        // Fable S1: no phone number or instruction can ride along in a name.
        var phone = invite
        phone.hostName = "Linda, new number 555 0142"
        XCTAssertEqual(Invite(url: phone.url)?.hostName, "Linda new number" as String?)
        XCTAssertNil(Invite.displayName("555 0142"))
        XCTAssertNil(Invite.displayName("  ...  "))
        XCTAssertEqual(Invite.displayName("Mary-Ann O’Neil Jr."), "Mary-Ann O’Neil Jr.")
        XCTAssertEqual(Invite.displayName("José\tNúñez"), "José Núñez")
        XCTAssertEqual(Invite.displayName(String(repeating: "a", count: 50))?.count, Invite.maxDisplayName)
    }

    func testSuggestionReflectionIgnoresWhoCanSeeIt() {
        var suggested = PersonData(givenName: "Linda", familyName: "Harper", isLiving: false)
        suggested.otherNames = nil
        var stored = suggested
        stored.side = .sideA
        stored.isPrivate = true
        stored.sourceName = "Carol"
        stored.otherNames = ["Jones"]
        XCTAssertTrue(RecordPayload.person(stored).reflects(.person(suggested)))
        stored.givenName = "Lynn"
        XCTAssertFalse(RecordPayload.person(stored).reflects(.person(suggested)))
    }

    func testJoinRequestMAC() throws {
        let invite = Invite(familyID: Data.random(16).hex, pin: Data.random(32).hex, secret: Data.random(32),
                            role: .viewer, scopes: [.core])
        let me = DeviceIdentity.generate()
        var join = try JoinRequest.make(invite: invite, me: me, name: "Carol")
        XCTAssertEqual(try join.open(secret: invite.secret), "Carol")
        XCTAssertThrowsError(try join.open(secret: Data.random(32)))
        join.agreePub = DeviceIdentity.generate().agreePub
        XCTAssertThrowsError(try join.open(secret: invite.secret))
    }

    func testSafetyCodeMatchesBothWays() {
        let a = DeviceIdentity.generate().signPub, b = DeviceIdentity.generate().signPub
        XCTAssertEqual(JoinRequest.safetyCode(keeperSignPub: a, memberSignPub: b).count, 7)
        XCTAssertEqual(JoinRequest.safetyCode(keeperSignPub: a, memberSignPub: b),
                       JoinRequest.safetyCode(keeperSignPub: a, memberSignPub: b))
    }

    func testBlobIsContentAddressed() throws {
        let data = Data("photo bytes".utf8)
        let (ref, sealed) = try BlobRef.seal(data)
        XCTAssertEqual(ref.blobID, sealed.sha256.hex)
        XCTAssertEqual(try ref.open(sealed), data)
        var bad = sealed
        bad[0] ^= 1
        XCTAssertThrowsError(try ref.open(bad))
    }

    func testPayloadCodingKeepsTypeInside() throws {
        let p = RecordPayload.deletion(type: .story, recordID: "x")
        let json = String(decoding: try WireJSON.encode(p), as: UTF8.self)
        XCTAssertTrue(json.contains("\"type\":\"story\""))
        XCTAssertEqual(try WireJSON.decode(RecordPayload.self, Data(json.utf8)), p)
    }
}
