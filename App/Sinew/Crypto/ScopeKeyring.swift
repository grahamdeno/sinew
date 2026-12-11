import CryptoKit
import Foundation

/// Scope keys this device holds, one per scope and epoch, kept in the Keychain (ThisDeviceOnly).
enum ScopeKeyring {
    private static func account(_ scope: Scope, _ epoch: Int) -> String { "scope.\(scope.rawValue).\(epoch)" }
    private static let indexAccount = "scope.index"

    static func key(_ scope: Scope, epoch: Int) -> SymmetricKey? {
        Keychain.get(account(scope, epoch)).map { SymmetricKey(data: $0) }
    }

    static func store(_ key: SymmetricKey, scope: Scope, epoch: Int) throws {
        try Keychain.set(key.data, for: account(scope, epoch))
        var index = all()
        index.insert(Entry(scope: scope, epoch: epoch))
        try Keychain.set(try WireJSON.encode(Array(index)), for: indexAccount)
    }

    struct Entry: Codable, Hashable { var scope: Scope; var epoch: Int }

    static func all() -> Set<Entry> {
        guard let d = Keychain.get(indexAccount), let list = try? WireJSON.decode([Entry].self, d) else { return [] }
        return Set(list)
    }

    /// Every key, for the keeper's encrypted backup.
    static func export() -> [Entry: Data] {
        var out: [Entry: Data] = [:]
        for e in all() { if let k = key(e.scope, epoch: e.epoch) { out[e] = k.data } }
        return out
    }

    static func eraseAll() {
        for e in all() { Keychain.delete(account(e.scope, e.epoch)) }
        Keychain.delete(indexAccount)
    }
}
