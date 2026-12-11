import CryptoKit
import XCTest
@testable import Sinew

/// A small family with one keeper and one relative, for the sharing tests.
struct TestFamily {
    let familyID = Data.random(16).hex
    let keeper = DeviceIdentity.generate()
    let relative = DeviceIdentity.generate()
    let recovery = VaultKeys(seed: VaultKeys.generateSeed()).recoverySigningKey
    var keys: [Scope: SymmetricKey] = Dictionary(uniqueKeysWithValues: Scope.allCases.map { ($0, SymmetricKey(size: .bits256)) })

    var pin: String { keeper.signPub.sha256.hex }

    func member(_ d: DeviceIdentity, _ role: Role, _ scopes: [Scope]) -> ManifestMember {
        ManifestMember(memberID: d.memberID, signPub: d.signPub, agreePub: d.agreePub, role: role, scopes: scopes)
    }

    func manifest(version: Int, prev: SignedObject?, members: [ManifestMember], signer: P256.Signing.PrivateKey? = nil) throws -> SignedObject {
        let m = Manifest(familyID: familyID, version: version, prevHash: prev?.body.sha256.hex ?? "", members: members,
                         epochs: ["core": 1, "sideA": 1, "sideB": 1, "private": 1],
                         recoveryPub: recovery.publicKey.x963Representation)
        return try SignedObject.make(m, signer: signer ?? keeper.signing)
    }

    func twoVersionChain() throws -> [SignedObject] {
        let v1 = try manifest(version: 1, prev: nil, members: [member(keeper, .keeper, Scope.allCases)])
        let v2 = try manifest(version: 2, prev: v1, members: [member(keeper, .keeper, Scope.allCases),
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
        let v3 = try f.manifest(version: 3, prev: chain[0], members: [f.member(f.keeper, .keeper, Scope.allCases)])
        XCTAssertThrowsError(try ManifestChain.verify(chain + [v3], familyID: f.familyID, pin: f.pin))
        // A contributor can't sign a manifest.
        let bad = try f.manifest(version: 3, prev: chain[1], members: [f.member(f.relative, .keeper, Scope.allCases)],
                                 signer: f.relative.signing)
        XCTAssertThrowsError(try ManifestChain.verify(chain + [bad], familyID: f.familyID, pin: f.pin))
    }

    func testRecoveryKeyMaySignNextManifest() throws {
        let f = TestFamily()
        let chain = try f.twoVersionChain()
        let newKeeper = DeviceIdentity.generate()
        let v3 = try f.manifest(version: 3, prev: chain[1], members: [f.member(newKeeper, .keeper, Scope.allCases)],
                                signer: f.recovery)
        XCTAssertEqual(try ManifestChain.verify(chain + [v3], familyID: f.familyID, pin: f.pin).keepers.first?.memberID,
                       newKeeper.memberID)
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
