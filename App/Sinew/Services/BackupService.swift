import CryptoKit
import Foundation
import SwiftData

/// The encrypted backup file: the only way the family record leaves this phone besides sharing. Sealed with a key
/// derived from the recovery code, so only someone holding that code can open it.
@MainActor
enum BackupService {
    static let magic = Data("SNWB1".utf8)
    static let context = Data("sinew-backup-v1".utf8)

    struct Contents: Codable {
        var version = 1
        var createdAt: Date
        var records: [RecordPayload]
        var attachments: [String: Data]
        var scopeKeys: [ScopeKeyEntry]
        var link: LinkData?
    }

    struct ScopeKeyEntry: Codable { var scope: Scope; var epoch: Int; var key: Data }

    struct LinkData: Codable {
        var familyID: String
        var pin: String
        var role: Role
        var scopes: [Scope]
        var chain: Data
        var manifestVersion: Int
    }

    enum BackupError: LocalizedError {
        case notABackup, wrongCode
        var errorDescription: String? {
            switch self {
            case .notABackup: return "This file isn't a Sinew backup."
            case .wrongCode: return "That recovery code doesn't open this backup. Check each group of four."
            }
        }
    }

    static func make(store: FamilyStore, vault: VaultKeys) throws -> Data {
        var attachments: [String: Data] = [:]
        for p in store.photos() { if let d = try? AttachmentStore.shared.load(p.attachmentID) { attachments[p.attachmentID.uuidString] = d } }
        for d in store.documents() { if let data = try? AttachmentStore.shared.load(d.attachmentID) { attachments[d.attachmentID.uuidString] = data } }
        for s in store.stories() {
            if let a = s.audioID, let d = try? AttachmentStore.shared.load(a) { attachments[a.uuidString] = d }
        }
        let link = store.link().map {
            LinkData(familyID: $0.familyID, pin: $0.pin, role: $0.role, scopes: $0.scopes, chain: $0.chainData,
                     manifestVersion: $0.manifestVersion)
        }
        let contents = Contents(createdAt: .now, records: store.allPayloads(), attachments: attachments,
                                scopeKeys: ScopeKeyring.export().map { ScopeKeyEntry(scope: $0.key.scope, epoch: $0.key.epoch, key: $0.value) },
                                link: link)
        var out = magic
        out.append(try Sealer.seal(try WireJSON.encode(contents), key: vault.backupKey, context: context))
        return out
    }

    static func open(_ file: Data, vault: VaultKeys) throws -> Contents {
        guard file.starts(with: magic) else { throw BackupError.notABackup }
        let body = file.dropFirst(magic.count)
        guard let plain = try? Sealer.open(Data(body), key: vault.backupKey, context: context) else { throw BackupError.wrongCode }
        return try WireJSON.decode(Contents.self, plain)
    }

    /// Restores into an empty store on this phone.
    static func restore(_ contents: Contents, into store: FamilyStore) throws {
        for (id, data) in contents.attachments {
            if let uuid = UUID(uuidString: id) { _ = try AttachmentStore.shared.save(data, id: uuid) }
        }
        // People first, so relationships and health entries find them.
        let ordered = contents.records.sorted { order($0.type) < order($1.type) }
        for r in ordered { store.apply(r) }
        for k in contents.scopeKeys { try ScopeKeyring.store(SymmetricKey(data: k.key), scope: k.scope, epoch: k.epoch) }
        if let l = contents.link {
            let link = FamilyLink(familyID: l.familyID, pin: l.pin, role: l.role, scopes: l.scopes)
            link.chainData = l.chain
            link.manifestVersion = l.manifestVersion
            store.context.insert(link)
            try store.context.save()
        }
    }

    private static func order(_ t: RecordType) -> Int {
        switch t {
        case .settings: return 0
        case .person: return 1
        case .member: return 2
        default: return 3
        }
    }

    static var suggestedFileName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return "Sinew backup \(f.string(from: .now)).sinewbackup"
    }
}
