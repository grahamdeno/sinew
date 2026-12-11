import CryptoKit
import Foundation

/// This device's signing and agreement keys. Build 1 uses software P-256 keys kept in the Keychain with
/// ThisDeviceOnly access (the protocol's stated fallback to Secure Enclave keys, item 11).
struct DeviceIdentity {
    let signing: P256.Signing.PrivateKey
    let agreement: P256.KeyAgreement.PrivateKey

    static let signingAccount = "device.sign.v1"
    static let agreementAccount = "device.agree.v1"

    var signPub: Data { signing.publicKey.x963Representation }
    var agreePub: Data { agreement.publicKey.x963Representation }
    var memberID: String { MemberID.of(signPub: signPub) }

    static func generate() -> DeviceIdentity {
        DeviceIdentity(signing: P256.Signing.PrivateKey(), agreement: P256.KeyAgreement.PrivateKey())
    }

    static func load() -> DeviceIdentity? {
        guard let s = Keychain.get(signingAccount), let a = Keychain.get(agreementAccount),
              let signing = try? P256.Signing.PrivateKey(rawRepresentation: s),
              let agreement = try? P256.KeyAgreement.PrivateKey(rawRepresentation: a) else { return nil }
        return DeviceIdentity(signing: signing, agreement: agreement)
    }

    enum IdentityError: Error { case keychainUnavailable }

    /// Creates keys only when the Keychain confirms there are none; a read that fails for another reason (such as
    /// a locked phone) throws instead of replacing the keys.
    static func loadOrCreate() throws -> DeviceIdentity {
        if let existing = load() { return existing }
        guard case .notFound = Keychain.lookup(signingAccount), case .notFound = Keychain.lookup(agreementAccount) else {
            throw IdentityError.keychainUnavailable
        }
        let fresh = generate()
        try Keychain.add(fresh.signing.rawRepresentation, for: signingAccount)
        try Keychain.add(fresh.agreement.rawRepresentation, for: agreementAccount)
        return fresh
    }

    /// Replaces this device's keys, used after restoring a keeper from backup on a new phone.
    static func replace() throws -> DeviceIdentity {
        Keychain.delete(signingAccount)
        Keychain.delete(agreementAccount)
        return try loadOrCreate()
    }

    func sign(_ bytes: Data) throws -> Data {
        try signing.signature(for: bytes).rawRepresentation
    }
}

enum MemberID {
    /// First 16 bytes of SHA-256 of the x963 signing public key, as 32 lowercase hex characters.
    static func of(signPub: Data) -> String { Data(signPub.sha256.prefix(16)).hex }
}

enum Signatures {
    static func verify(_ signature: Data, over bytes: Data, signPub: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: signPub),
              let sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.isValidSignature(sig, for: bytes)
    }
}

/// HPKE base mode, P256_SHA256_AES_GCM_256, sealing to one member's agreement key.
enum HPKESeal {
    static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

    struct Sealed: Codable, Equatable {
        var enc: Data
        var ct: Data
    }

    static func seal(_ plaintext: Data, to agreePub: Data, info: Data, aad: Data = Data()) throws -> Sealed {
        let recipient = try P256.KeyAgreement.PublicKey(x963Representation: agreePub)
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: info)
        let ct = try sender.seal(plaintext, authenticating: aad)
        return Sealed(enc: sender.encapsulatedKey, ct: ct)
    }

    static func open(_ sealed: Sealed, with key: P256.KeyAgreement.PrivateKey, info: Data, aad: Data = Data()) throws -> Data {
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info, encapsulatedKey: sealed.enc)
        return try recipient.open(sealed.ct, authenticating: aad)
    }
}
