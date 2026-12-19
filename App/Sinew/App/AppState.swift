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
    /// Set when an invitation link arrives on an iPhone that already has a family record. Never applied silently.
    @Published var inviteBlockedMessage: String?
    @Published var banner: String?
    /// A failed action, shown at the bottom in the error color with an icon (never Rosewood, never a family color).
    @Published var errorBanner: String?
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
        // A family from before family lines already confirmed its recovery code during the old first launch.
        if FamilyStore(context: container.mainContext).ensureLines() { recoveryCodeSaved = true }
        lines = FamilyStore(context: container.mainContext).lines()
        saveObserver = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadLines() }
        }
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
    /// No Face ID while reading a code on a call, but only when nothing is stored on this phone yet (Fable L4).
    var skipsLockWhileJoining: Bool { isWaitingToJoin && store.people().isEmpty }

    var settingsData: SettingsData {
        settings?.data ?? SettingsData(familyName: "Family")
    }

    /// The family's lines in display order (protocol 1.2), reloaded whenever the database saves, so every box in
    /// the tree can ask for its line's name and color without a fetch.
    @Published private(set) var lines: [LineData] = []
    private var saveObserver: NSObjectProtocol?
    func reloadLines() { let l = store.lines(); if l != lines { lines = l } }
    func lineName(_ side: Side) -> String {
        side == .core ? "Immediate family" : lines.first { $0.id == side }?.name ?? "Family line"
    }
    func lineColor(_ side: Side) -> Int? { side == .core ? nil : lines.first { $0.id == side }?.colorIndex }
    var canAddLine: Bool { lines.count < LineData.maxLines }

    /// A new line record, not yet saved: the next free color and the end of the list.
    func newLine(named name: String) -> LineData {
        let used = Dictionary(grouping: lines, by: \.colorIndex).mapValues(\.count)
        let color = (0..<LineData.colorCount).min { (used[$0] ?? 0, $0) < (used[$1] ?? 0, $1) } ?? 0
        return LineData(id: .newLine(), name: name, colorIndex: color, sortIndex: (lines.map(\.sortIndex).max() ?? -1) + 1).cleaned
    }

    /// The person this phone belongs to: the keeper's own person, or the invited relative once they are linked.
    var viewerPersonID: UUID? {
        if isKeeper { return settings?.keeperID }
        return store.members().first { $0.memberID == identity.memberID }?.personID
    }

    /// The keeper's first name, for labels on a relative's phone when their own person isn't linked yet.
    var keeperFirstName: String {
        if let id = settings?.keeperID,
           let name = store.person(id)?.givenName.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let member = store.members().first(where: { $0.role == .keeper }) {
            let first = member.name.split(separator: " ").first.map(String.init) ?? ""
            if !first.isEmpty { return first }
        }
        return "the family"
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
        container.mainContext.insert(FamilyLine(LineData(id: .sideA, name: sideA, colorIndex: 0, sortIndex: 0).cleaned))
        container.mainContext.insert(FamilyLine(LineData(id: .sideB, name: sideB, colorIndex: 1, sortIndex: 1).cleaned))
        try? container.mainContext.save()
        // The tree comes first. The guided questions stay a choice on the tree, not a cover over it.
        objectWillChange.send()
    }

    /// Opens the guided family interview; set once a new family is started.
    @Published var showInterview = false

    /// Opens the recovery code screen (from Settings, or before inviting or backing up; never straight after setup).
    @Published var showRecoveryCode = false

    /// Whether the keeper has confirmed saving the recovery code. Kept on this iPhone only.
    @Published var recoveryCodeSaved: Bool = UserDefaults.standard.bool(forKey: "recoveryCodeSaved") {
        didSet { UserDefaults.standard.set(recoveryCodeSaved, forKey: "recoveryCodeSaved") }
    }

    /// Saves several records in order (people before the links between them). Stops at the first failure.
    /// One confirmation and one haptic at the end, not one per record.
    func commitAll(_ payloads: [RecordPayload], note: String = "") async -> Bool {
        for p in payloads { guard await commit(p, note: note, quiet: true) else { return false } }
        guard !payloads.isEmpty else { return true }
        if role == .keeper {
            let people = payloads.filter { if case .person = $0 { return true } else { return false } }.count
            banner = people > 0 ? "\(people) \(people == 1 ? "person" : "people") saved." : "Saved."
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } else if role == .contributor {
            banner = "Waiting for \(approverPhrase) to approve."
        }
        return true
    }

    // MARK: Saving changes

    /// The one way screens save a change. The keeper's edits are stored and published; a contributor's become a
    /// suggestion for the keeper; viewers can't edit.
    func commit(_ payload: RecordPayload, note: String = "", quiet: Bool = false) async -> Bool {
        switch role {
        case .keeper:
            store.apply(payload)
            schedulePublish()
            if !quiet {
                if let message = Self.confirmation(for: payload) { banner = message }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            return true
        case .contributor:
            // Fable D1: other last names go in a suggestion only when this relative changed them.
            var stored: [String]?
            if case .person(let d) = payload { stored = store.person(d.id)?.otherNames }
            let payload = SuggestionMerge.stating(payload, storedOtherNames: stored)
            let failure = await sync.suggest(payload, note: note)
            if let failure { errorBanner = failure } else if !quiet { banner = "Waiting for \(approverPhrase) to approve." }
            return failure == nil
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
        case .document: return "Paper saved."
        case .settings: return "Saved."
        case .line(let l): return "\(l.name) saved."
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
            if result == .removed {
                WidgetPromptWriter.clear()
                banner = "You're no longer part of this family record. Your copy was removed."
            }
            objectWillChange.send()
        }
    }

    /// The person a relative is waiting on. Their name once this phone knows it, otherwise a plain phrase.
    var approverPhrase: String {
        if !isKeeper {
            if let id = keeperPersonID, let name = store.person(id)?.givenName.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty { return name }
            if let member = store.members().first(where: { $0.role == .keeper }) {
                let first = member.name.split(separator: " ").first.map(String.init) ?? ""
                if !first.isEmpty { return first }
            }
            if let saved = sync.inviterName, let name = Invite.displayName(saved) { return name }
            if let name = sync.joining?.invite?.hostName { return name }
        }
        return "the person who invited you"
    }

    /// "Margaret's" or "their" when the name isn't known yet.
    var approverPossessive: String {
        approverPhrase == "the person who invited you" ? "their" : "\(approverPhrase)'s"
    }

    /// Opening a link never changes anything by itself: the relative still gives a name and taps Ask to join.
    /// An iPhone that already has a record does not join quietly. It explains that, and what to do instead.
    func handle(url: URL) {
        guard let invite = Invite(url: url) else { return }
        guard isSetUp else { pendingInvite = invite; return }
        if isWaitingToJoin {
            inviteBlockedMessage = "You're already waiting to join a family on this iPhone, so this invitation wasn't opened. If this is a different one, tap Stop waiting, then open the link again."
        } else if isKeeper && settings != nil {
            inviteBlockedMessage = "You already started a separate family record on this iPhone, so this invitation wasn't opened. If you meant to join someone else's family instead, open Settings, tap Erase everything on this iPhone, and then open the invitation again."
        } else {
            inviteBlockedMessage = "This iPhone is already part of a family record, so this invitation wasn't opened."
        }
    }

    /// Erases everything on this phone, including keys. Used by "Erase this phone's copy".
    func eraseAll() {
        sync.leaveFamily()
        Keychain.delete(VaultKeys.seedAccount)
        vault = nil
        AttachmentStore.shared.vault = nil
        sync.vault = nil
        recoveryCodeSaved = false
        UserDefaults.standard.removeObject(forKey: "retiredLines")
        UserDefaults.standard.removeObject(forKey: "lastBackupAt")
        UserDefaults.standard.removeObject(forKey: "lastBackupItems")
        WidgetPromptWriter.clear()
        objectWillChange.send()
    }
}
