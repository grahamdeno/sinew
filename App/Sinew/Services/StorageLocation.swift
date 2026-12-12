import Foundation

/// Where the app keeps its database and sealed files: Application Support, complete file protection (unreadable
/// while the phone is locked), and excluded from iCloud and computer backups (sharing protocol 1.1, item 10).
enum StorageLocation {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sinew", isDirectory: true)
        prepare(base)
        return base
    }

    static var databaseURL: URL { root.appendingPathComponent("sinew.store") }

    static var attachments: URL {
        let url = root.appendingPathComponent("Attachments", isDirectory: true)
        prepare(url)
        return url
    }

    static func prepare(_ url: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        }
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
    }

    /// Applies protection and backup exclusion to the database files SwiftData creates beside the store.
    static func protectDatabaseFiles() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix("sinew.store") {
            try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: item.path)
            var u = item
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? u.setResourceValues(values)
        }
    }
}
