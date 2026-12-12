import UIKit
import SwiftData
import SwiftUI

/// App-wide state: the database, keys, lock and sharing engine.
@MainActor
final class AppState: ObservableObject {
    let container: ModelContainer
    let lock = LockManager()
    let identity: DeviceIdentity
    let sync: SyncEngine
    @Published var vault: VaultKeys?
    @Published var pendingInvite: Invite?
    @Published var banner: String?
    /// The Keychain couldn't be read (for example, launched while the phone was locked). Nothing is created or
    /// replaced in this state.
    @Published private(set) var keysUnavailable = false

    init() {
        let config = ModelConfiguration(url: StorageLocation.databaseURL, allowsSave: true, cloudKitDatabase: .none)
        do {
            container = try ModelContainer(for: Schema(SinewSchema.models), configurations: config)
        } catch {
            fatalError("Sinew couldn't open its database: \(error)")
        }
        StorageLocation.protectDatabaseFiles()
        var unavailable = false
        if let id = try? DeviceIdentity.loadOrCreate() {
            identity = id
        } else {
            identity = DeviceIdentity.generate() // not saved; sharing stays unusable until a relaunch
            unavailable = true
        }
        let vault = VaultKeys.loadFromKeychain()
        if vault == nil && !VaultKeys.confirmedAbsent() { unavailable = true }
        keysUnavailable = unavailable
        self.vault = vault
        AttachmentStore.shared.vault = vault
        sync = SyncEngine(store: FamilyStore(context: container.mainContext), identity: identity, vault: vault)
    }

    var store: FamilyStore { FamilyStore(context: container.mainContext) }
    var settings: FamilySettings? { store.settings() }
    var link: FamilyLink? { store.link() }

    /// Keeper unless this phone joined someone else's family.
    var role: Role { link?.role ?? .keeper }
    var isKeeper: Bool { role == .keeper }
    var canEdit: Bool { role != .viewer }
    var isSetUp: Bool { vault != nil && (settings != nil || link != nil) }
    var isWaitingToJoin: Bool { link != nil && link?.role != .keeper && settings == nil }

    var settingsData: SettingsData {
        settings?.data ?? SettingsData(familyName: "Family", sideAName: "Mom's side", sideBName: "Dad's side")
    }

    var keeperPersonID: UUID? {
        if let id = settings?.keeperID { return id }
        if let link, let me = store.members().first(where: { $0.memberID == identity.memberID }) { _ = link; return me.personID }
        return nil
    }

    // MARK: Setup

    /// Reuses a seed left from an unfinished setup, so its recovery code is shown again instead of failing.
    func createVault() throws -> VaultKeys {
        if let existing = vault, settings == nil, link == nil { return existing }
        let v = try VaultKeys.install(VaultKeys(seed: VaultKeys.generateSeed()), current: vault,
                                      recordExists: settings != nil || link != nil)
        vault = v
        AttachmentStore.shared.vault = v
        sync.vault = v
        return v
    }

    func adopt(_ v: VaultKeys) throws {
        let installed: VaultKeys
        do {
            installed = try VaultKeys.install(v, current: vault, recordExists: settings != nil || link != nil)
        } catch {
            // A failed replace may have removed the stored seed; keep memory in step with the Keychain.
            vault = VaultKeys.loadFromKeychain()
            throw error
        }
        vault = installed
        AttachmentStore.shared.vault = installed
        sync.vault = installed
    }

    func startFamily(familyName: String, myGivenName: String, myFamilyName: String, sideA: String, sideB: String) {
        let me = Person(givenName: myGivenName, familyName: myFamilyName, side: .core)
        container.mainContext.insert(me)
        let s = FamilySettings(familyName: familyName, sideAName: sideA, sideBName: sideB, keeperID: me.id)
        container.mainContext.insert(s)
        try? container.mainContext.save()
        showInterview = true
        objectWillChange.send()
    }

    /// Opens the guided family interview; set once a new family is started.
    @Published var showInterview = false

    /// Opens the recovery code screen (after the first relatives are added, from Settings, or before inviting).
    @Published var showRecoveryCode = false

    /// Whether the keeper has confirmed saving the recovery code. Kept on this iPhone only.
    @Published var recoveryCodeSaved: Bool = UserDefaults.standard.bool(forKey: "recoveryCodeSaved") {
        didSet { UserDefaults.standard.set(recoveryCodeSaved, forKey: "recoveryCodeSaved") }
    }

    /// Saves several records in order (people before the links between them). Stops at the first failure.
    func commitAll(_ payloads: [RecordPayload], note: String = "") async -> Bool {
        for p in payloads { guard await commit(p, note: note) else { return false } }
        return true
    }

    // MARK: Saving changes

    /// The one way screens save a change. The keeper's edits are stored and published; a contributor's become a
    /// suggestion for the keeper; viewers can't edit.
    func commit(_ payload: RecordPayload, note: String = "") async -> Bool {
        switch role {
        case .keeper:
            store.apply(payload)
            schedulePublish()
            if let message = Self.confirmation(for: payload) { banner = message }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        case .contributor:
            await sync.suggest(payload, note: note)
            if sync.lastError == nil { banner = "Sent to the keeper for approval." }
            return sync.lastError == nil
        case .viewer:
            return false
        }
    }

    /// The short note shown at the bottom after a save. Callers that know more (such as "added and linked") set
    /// their own banner afterwards, which replaces this one.
    static func confirmation(for payload: RecordPayload) -> String? {
        switch payload {
        case .person(let p): return "\(p.givenName) saved."
        case .relationship: return "Link saved."
        case .condition: return "Health entry saved."
        case .story: return "Story saved."
        case .photo: return "Photo saved."
        case .document: return "Document saved."
        case .settings: return "Saved."
        case .member: return nil
        case .deletion: return "Removed."
        }
    }

    private var publishTask: Task<Void, Never>?

    func schedulePublish() {
        guard !keysUnavailable, link != nil, isKeeper, SyncEngine.isAvailable else { return }
        publishTask?.cancel()
        publishTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await sync.publishNow()
        }
    }

    func becameActive() async {
        guard !keysUnavailable else { return }
        if lock.isLocked { await lock.unlock() }
        await refreshSharing()
    }

    func refreshSharing() async {
        guard !keysUnavailable, SyncEngine.isAvailable, link != nil else { return }
        if isKeeper {
            await sync.refreshInbox()
        } else {
            let result = await sync.pull()
            if result == .removed { banner = "You're no longer part of this family record. Your copy was removed." }
            objectWillChange.send()
        }
    }

    func handle(url: URL) {
        if let invite = Invite(url: url) { pendingInvite = invite }
    }

    /// Erases everything on this phone, including keys. Used by "Erase this phone's copy".
    func eraseAll() {
        store.eraseSharedCopy()
        ScopeKeyring.eraseAll()
        Keychain.delete(VaultKeys.seedAccount)
        vault = nil
        AttachmentStore.shared.vault = nil
        sync.vault = nil
        objectWillChange.send()
    }
}
