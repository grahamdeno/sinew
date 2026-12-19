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
        /// Added after review: keep who the keeper is and when things were added, so a restore matches the original.
        var keeperID: UUID?
        var recordCreatedAt: [String: Date]?
        var memberJoined: [String: Date]?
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
        case notABackup, wrongCode, newerVersion, unreadableFiles(Int)
        var errorDescription: String? {
            switch self {
            case .unreadableFiles(let n):
                return "\(n) \(n == 1 ? "photo or recording" : "photos or recordings") couldn't be read, so no backup was made. Try again; if it keeps happening, remove or re-add that item."
            case .newerVersion: return "This backup was made by a newer version of Sinew. Update the app, then try again."
            case .notABackup: return "This file isn't a Sinew backup."
            case .wrongCode: return "That recovery code doesn't open this backup. Check each group of four."
            }
        }
    }

    static func make(store: FamilyStore, vault: VaultKeys) throws -> Data {
        var attachments: [String: Data] = [:]
        var unreadable = 0
        // A file that can't be read stops the backup instead of being left out without a word (CR-29).
        func add(_ id: UUID) {
            guard AttachmentStore.shared.exists(id) else { return }
            if let d = try? AttachmentStore.shared.load(id) { attachments[id.uuidString] = d } else { unreadable += 1 }
        }
        for p in store.photos() { add(p.attachmentID) }
        for d in store.documents() { add(d.attachmentID) }
        for s in store.stories() { if let a = s.audioID { add(a) } }
        if unreadable > 0 { throw BackupError.unreadableFiles(unreadable) }
        let link = store.link().map {
            LinkData(familyID: $0.familyID, pin: $0.pin, role: $0.role, scopes: $0.scopes, chain: $0.chainData,
                     manifestVersion: $0.manifestVersion)
        }
        var created: [String: Date] = [:]
        for p in store.people() { created[p.id.uuidString] = p.createdAt }
        for c in store.conditions() { created[c.id.uuidString] = c.createdAt }
        for s in store.stories() { created[s.id.uuidString] = s.createdAt }
        for p in store.photos() { created[p.id.uuidString] = p.createdAt }
        for d in store.documents() { created[d.id.uuidString] = d.createdAt }
        let joined = Dictionary(store.members().map { ($0.memberID, $0.joinedAt) }, uniquingKeysWith: { a, _ in a })
        let contents = Contents(createdAt: .now, records: store.allPayloads(), attachments: attachments,
                                scopeKeys: ScopeKeyring.export().map { ScopeKeyEntry(scope: $0.key.scope, epoch: $0.key.epoch, key: $0.value) },
                                link: link, keeperID: store.settings()?.keeperID, recordCreatedAt: created, memberJoined: joined)
        var out = magic
        out.append(try Sealer.seal(try WireJSON.encode(contents), key: vault.backupKey, context: context))
        return out
    }

    static func open(_ file: Data, vault: VaultKeys) throws -> Contents {
        guard file.starts(with: magic) else { throw BackupError.notABackup }
        let body = file.dropFirst(magic.count)
        guard let plain = try? Sealer.open(Data(body), key: vault.backupKey, context: context) else { throw BackupError.wrongCode }
        let contents = try WireJSON.decode(Contents.self, plain)
        guard contents.version <= 1 else { throw BackupError.newerVersion }
        return contents
    }

    /// Restores into an empty store on this phone.
    static func restore(_ contents: Contents, into store: FamilyStore) throws {
        for (id, data) in contents.attachments {
            if let uuid = UUID(uuidString: id) { _ = try AttachmentStore.shared.save(data, id: uuid) }
        }
        // People first, so relationships and health entries find them.
        let ordered = contents.records.sorted { order($0.type) < order($1.type) }
        for r in ordered { store.apply(r) }
        if let id = contents.keeperID { store.settings()?.keeperID = id }
        if let created = contents.recordCreatedAt {
            for p in store.people() { if let d = created[p.id.uuidString] { p.createdAt = d } }
            for c in store.conditions() { if let d = created[c.id.uuidString] { c.createdAt = d } }
            for s in store.stories() { if let d = created[s.id.uuidString] { s.createdAt = d } }
            for p in store.photos() { if let d = created[p.id.uuidString] { p.createdAt = d } }
            for d in store.documents() { if let v = created[d.id.uuidString] { d.createdAt = v } }
        }
        if let joined = contents.memberJoined {
            for m in store.members() { if let d = joined[m.memberID] { m.joinedAt = d } }
        }
        try store.context.save()
        store.ensureLines() // backups made before family lines carry the two side names in settings
        for k in contents.scopeKeys { try ScopeKeyring.store(SymmetricKey(data: k.key), scope: k.scope, epoch: k.epoch) }
        if let l = contents.link {
            let link = FamilyLink(familyID: l.familyID, pin: l.pin, role: l.role, scopes: l.scopes)
            link.chainData = l.chain
            link.manifestVersion = l.manifestVersion
            if l.role == .keeper {
                // Nothing is shared from a restored copy until the family server's newer records are merged in (SR-01).
                var state = SharingState()
                state.restoredNeedsMerge = true
                link.stateData = (try? WireJSON.encode(state)) ?? Data()
            }
            store.context.insert(link)
            try store.context.save()
        }
    }

    private static func order(_ t: RecordType) -> Int {
        switch t {
        case .settings, .line: return 0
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
