import CryptoKit
import Foundation

/// Photos and recordings, each sealed with the vault's attachment key before it touches the disk.
final class AttachmentStore {
    static let shared = AttachmentStore()

    var vault: VaultKeys?

    enum AttachmentError: Error { case locked, missing }

    private func url(_ id: UUID) -> URL { StorageLocation.attachments.appendingPathComponent(id.uuidString + ".sealed") }

    private func context(_ id: UUID) -> Data { Data("attachment|\(id.uuidString)".utf8) }

    func save(_ data: Data, id: UUID = UUID()) throws -> UUID {
        guard let key = vault?.attachmentKey else { throw AttachmentError.locked }
        let sealed = try Sealer.seal(data, key: key, context: context(id))
        try sealed.write(to: url(id), options: [.atomic, .completeFileProtection])
        return id
    }

    func load(_ id: UUID) throws -> Data {
        guard let key = vault?.attachmentKey else { throw AttachmentError.locked }
        guard let sealed = try? Data(contentsOf: url(id)) else { throw AttachmentError.missing }
        return try Sealer.open(sealed, key: key, context: context(id))
    }

    func exists(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }

    func remove(_ id: UUID) { try? FileManager.default.removeItem(at: url(id)) }

    /// A temporary plain copy for playback, deleted by the caller when done.
    func temporaryPlainFile(_ id: UUID, ext: String) throws -> URL {
        let data = try load(id)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try data.write(to: tmp, options: [.atomic, .completeFileProtection])
        return tmp
    }
}
