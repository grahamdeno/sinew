import CryptoKit
import Foundation

/// Keys derived from the vault seed (the recovery code). The seed lives in the Keychain, this device only.
struct VaultKeys {
    let seed: Data

    static let seedAccount = "vault.seed.v1"

    static func generateSeed() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "No secure random bytes available")
        return Data(bytes)
    }

    static func loadFromKeychain(account: String = seedAccount) -> VaultKeys? {
        Keychain.get(account).map(VaultKeys.init(seed:))
    }

    /// Saves a new seed. Refuses to replace an existing one, so a seed that couldn't be read is never overwritten.
    func saveToKeychain(account: String = Self.seedAccount) throws {
        try Keychain.add(seed, for: account)
    }

    enum InstallError: LocalizedError {
        case recordExists, keysUnreadable
        var errorDescription: String? {
            switch self {
            case .recordExists: return "This iPhone already holds a family record. Erase it in Settings before restoring a different backup."
            case .keysUnreadable: return "Sinew can't read its keys right now. Unlock your iPhone and try again."
            }
        }
    }

    /// Makes `new` this phone's vault (review RC-01). A seed left behind with no record (setup stopped before
    /// Finish, or the app was deleted and reinstalled, which keeps Keychain items) is reused or replaced; a seed
    /// that protects an existing record is never replaced.
    /// `account` is only changed by tests, so they never touch the app's real seed.
    static func install(_ new: VaultKeys, current: VaultKeys?, recordExists: Bool,
                        account: String = seedAccount) throws -> VaultKeys {
        if let current, current.seed == new.seed { return current }
        if current == nil && !confirmedAbsent(account: account) { throw InstallError.keysUnreadable }
        if current != nil {
            guard !recordExists else { throw InstallError.recordExists }
            try Keychain.set(new.seed, for: account)
            return new
        }
        try new.saveToKeychain(account: account)
        return new
    }

    /// Whether the Keychain confirms there is no seed (as opposed to being unreadable right now).
    static func confirmedAbsent(account: String = seedAccount) -> Bool {
        if case .notFound = Keychain.lookup(account) { return true }
        return false
    }

    private func derive(_ info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: seed),
                               salt: Data("sinew".utf8),
                               info: Data(info.utf8),
                               outputByteCount: 32)
    }

    /// Seals photos and recordings stored on this phone.
    var attachmentKey: SymmetricKey { derive("attachments-v1") }
    /// Seals the encrypted backup file.
    var backupKey: SymmetricKey { derive("backup-v1") }

    /// A P-256 signing key derived from the seed. Listed in the family manifest so a restored keeper can replace
    /// their device entry (sharing protocol 1.1, item 9).
    var recoverySigningKey: P256.Signing.PrivateKey {
        var counter: UInt8 = 0
        while true {
            let material = derive("recovery-signing-v1-\(counter)").withUnsafeBytes { Data($0) }
            if let key = try? P256.Signing.PrivateKey(rawRepresentation: material) { return key }
            counter &+= 1
        }
    }

    var recoveryCode: String { RecoveryCode.formatted(seed) }
}

/// AES-256-GCM sealing. Small items are one sealed box; large files are sealed in 1 MB chunks, each bound to its
/// position and the total count so chunks can't be dropped, reordered or swapped between files.
enum Sealer {
    static let chunkSize = 1 << 20
    static let magicChunked = Data("KFC1".utf8)

    enum SealError: Error { case malformed }

    static func seal(_ data: Data, key: SymmetricKey, context: Data = Data()) throws -> Data {
        guard data.count > 4 * chunkSize else {
            guard let combined = try AES.GCM.seal(data, using: key, authenticating: context).combined else {
                throw SealError.malformed
            }
            return combined
        }
        var out = magicChunked
        let total = (data.count + chunkSize - 1) / chunkSize
        out.append(contentsOf: withUnsafeBytes(of: UInt32(total).bigEndian, Array.init))
        for index in 0..<total {
            let start = index * chunkSize
            let piece = data.subdata(in: start..<min(start + chunkSize, data.count))
            var aad = context
            aad.append(contentsOf: withUnsafeBytes(of: UInt32(index).bigEndian, Array.init))
            aad.append(contentsOf: withUnsafeBytes(of: UInt32(total).bigEndian, Array.init))
            guard let box = try AES.GCM.seal(piece, using: key, authenticating: aad).combined else {
                throw SealError.malformed
            }
            out.append(contentsOf: withUnsafeBytes(of: UInt32(box.count).bigEndian, Array.init))
            out.append(box)
        }
        return out
    }

    static func open(_ sealed: Data, key: SymmetricKey, context: Data = Data()) throws -> Data {
        guard sealed.starts(with: magicChunked) else {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key, authenticating: context)
        }
        var cursor = sealed.startIndex + magicChunked.count
        func readUInt32() throws -> Int {
            guard sealed.endIndex - cursor >= 4 else { throw SealError.malformed }
            let value = sealed[cursor..<cursor + 4].reduce(0) { ($0 << 8) | Int($1) }
            cursor += 4
            return value
        }
        let total = try readUInt32()
        var out = Data()
        for index in 0..<total {
            let length = try readUInt32()
            guard sealed.endIndex - cursor >= length else { throw SealError.malformed }
            let box = sealed[cursor..<cursor + length]
            cursor += length
            var aad = context
            aad.append(contentsOf: withUnsafeBytes(of: UInt32(index).bigEndian, Array.init))
            aad.append(contentsOf: withUnsafeBytes(of: UInt32(total).bigEndian, Array.init))
            out.append(try AES.GCM.open(AES.GCM.SealedBox(combined: Data(box)), using: key, authenticating: aad))
        }
        guard cursor == sealed.endIndex else { throw SealError.malformed }
        return out
    }
}
