import CryptoKit
import XCTest
@testable import Sinew

final class CryptoTests: XCTestCase {
    func testSealRoundTripAndWrongKeyFails() throws {
        let key = SymmetricKey(size: .bits256)
        let data = Data("Grandma's recipe".utf8)
        let sealed = try Sealer.seal(data, key: key, context: Data("ctx".utf8))
        XCTAssertEqual(try Sealer.open(sealed, key: key, context: Data("ctx".utf8)), data)
        XCTAssertThrowsError(try Sealer.open(sealed, key: SymmetricKey(size: .bits256), context: Data("ctx".utf8)))
        XCTAssertThrowsError(try Sealer.open(sealed, key: key, context: Data("other".utf8)))
    }

    func testChunkedSealRoundTripAndTamper() throws {
        let key = SymmetricKey(size: .bits256)
        let data = Data.random(5 * Sealer.chunkSize + 123)
        var sealed = try Sealer.seal(data, key: key)
        XCTAssertTrue(sealed.starts(with: Sealer.magicChunked))
        XCTAssertEqual(try Sealer.open(sealed, key: key), data)
        sealed[sealed.count - 1] ^= 1
        XCTAssertThrowsError(try Sealer.open(sealed, key: key))
    }

    func testChunkedSealRejectsTruncation() throws {
        let key = SymmetricKey(size: .bits256)
        let sealed = try Sealer.seal(Data.random(5 * Sealer.chunkSize), key: key)
        XCTAssertThrowsError(try Sealer.open(sealed.prefix(sealed.count - 100), key: key))
    }

    func testRecoveryCodeRoundTrip() {
        let seed = VaultKeys.generateSeed()
        let code = RecoveryCode.formatted(seed)
        XCTAssertEqual(code.replacingOccurrences(of: " ", with: "").count, 52)
        XCTAssertEqual(RecoveryCode.decode(code), seed)
        XCTAssertEqual(RecoveryCode.decode(code.lowercased().replacingOccurrences(of: " ", with: "-")), seed)
        XCTAssertNil(RecoveryCode.decode("TOO SHORT"))
        XCTAssertNil(RecoveryCode.decode(String(code.dropLast(4))))
    }

    func testVaultKeysAreStableAndDistinct() {
        let seed = VaultKeys.generateSeed()
        let a = VaultKeys(seed: seed), b = VaultKeys(seed: seed)
        XCTAssertEqual(a.attachmentKey.data, b.attachmentKey.data)
        XCTAssertNotEqual(a.attachmentKey.data, a.backupKey.data)
        XCTAssertEqual(a.recoverySigningKey.publicKey.x963Representation, b.recoverySigningKey.publicKey.x963Representation)
    }

    func testHexAndBase64URL() {
        let d = Data([0, 1, 0xfe, 0xff, 0x10])
        XCTAssertEqual(d.hex, "0001feff10")
        XCTAssertEqual(Data(hex: d.hex), d)
        XCTAssertNil(Data(hex: "abc"))
        XCTAssertEqual(Data(base64URL: d.base64URL), d)
    }

    func testHPKERoundTripAndWrongInfoFails() throws {
        let me = DeviceIdentity.generate()
        let sealed = try HPKESeal.seal(Data("k".utf8), to: me.agreePub, info: Data("i".utf8))
        XCTAssertEqual(try HPKESeal.open(sealed, with: me.agreement, info: Data("i".utf8)), Data("k".utf8))
        XCTAssertThrowsError(try HPKESeal.open(sealed, with: me.agreement, info: Data("j".utf8)))
        XCTAssertThrowsError(try HPKESeal.open(sealed, with: DeviceIdentity.generate().agreement, info: Data("i".utf8)))
    }

    func testSignedObjectDetectsTampering() throws {
        let me = DeviceIdentity.generate()
        var object = try SignedObject.make(["a": 1], signer: me.signing)
        XCTAssertEqual(try object.verified([String: Int].self, signPub: me.signPub), ["a": 1])
        object.body = Data(#"{"a":2}"#.utf8)
        XCTAssertThrowsError(try object.verified([String: Int].self, signPub: me.signPub))
        XCTAssertThrowsError(try SignedObject.make(["a": 1], signer: me.signing)
            .verified([String: Int].self, signPub: DeviceIdentity.generate().signPub))
    }

    /// Review RC-01: a seed left with no record is reused or replaced; a seed protecting a record never is.
    func testVaultInstallHandlesLeftoverSeed() throws {
        // A test-only account, so running tests never touches the app's real seed (review re-check 2).
        let account = "test.vault.seed"
        Keychain.delete(account)
        defer { Keychain.delete(account) }
        if case .unavailable = Keychain.lookup(account) {
            throw XCTSkip("Keychain not available in this test environment")
        }
        let first = try VaultKeys.install(VaultKeys(seed: VaultKeys.generateSeed()), current: nil,
                                          recordExists: false, account: account)
        XCTAssertEqual(VaultKeys.loadFromKeychain(account: account)?.seed, first.seed)
        // Same seed (restoring the backup this phone made): carries on.
        XCTAssertEqual(try VaultKeys.install(first, current: first, recordExists: true, account: account).seed, first.seed)
        // Different seed, no record yet (reinstall, then restore): replaced.
        let backup = VaultKeys(seed: VaultKeys.generateSeed())
        XCTAssertEqual(try VaultKeys.install(backup, current: first, recordExists: false, account: account).seed, backup.seed)
        XCTAssertEqual(VaultKeys.loadFromKeychain(account: account)?.seed, backup.seed)
        // Different seed while a record exists: refused, and the stored seed is unchanged.
        XCTAssertThrowsError(try VaultKeys.install(VaultKeys(seed: VaultKeys.generateSeed()), current: backup,
                                                   recordExists: true, account: account))
        XCTAssertEqual(VaultKeys.loadFromKeychain(account: account)?.seed, backup.seed)
    }
}
