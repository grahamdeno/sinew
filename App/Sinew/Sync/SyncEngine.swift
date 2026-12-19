import CryptoKit
import Foundation
import SwiftData

/// Runs family sharing on this phone (docs/sharing-protocol.md, version 1.2). The rules live in
/// Sharing/SyncCore.swift, which is tested end to end against an in-memory relay; this file connects them to the
/// app's store, the Keychain and the network.
@MainActor
final class SyncEngine: ObservableObject {
    @Published private(set) var isSyncing = false
    @Published var lastError: String?
    /// Items that would show to more people, waiting for the keeper (protocol 1.2, item 3).
    @Published private(set) var pendingWidening: [KeeperSync.Widening] = []
    /// Suggestions on the relay that this phone couldn't open (CR-20).
    @Published private(set) var unopenedSuggestions = 0
    /// Records on the relay this phone can't open, after a restore from an older backup (SR-02).
    @Published private(set) var unreadableRecords = 0
    /// What the last restore merge did, shown once on the sharing screen (SR-03).
    @Published var lastMerge: KeeperSync.MergeResult?
    /// After a removal or a line change, an older backup can't open newer records: suggest a fresh one (SR-02).
    @Published var backupSuggested = false

    let store: FamilyStore
    let identity: DeviceIdentity
    var vault: VaultKeys?

    init(store: FamilyStore, identity: DeviceIdentity, vault: VaultKeys?) {
        self.store = store
        self.identity = identity
        self.vault = vault
    }

    static var isAvailable: Bool { RelayClient.configuredURL != nil }

    var link: FamilyLink? { store.link() }

    private func parts(_ link: FamilyLink) throws -> (SyncCore, StoreLocal) {
        let local = StoreLocal(store: store, link: link)
        let core = SyncCore(relay: try RelayClient.make(familyID: link.familyID, identity: identity), local: local,
                            keys: KeychainScopeKeys(), identity: identity, familyID: link.familyID, pin: link.pin)
        return (core, local)
    }

    func manifest() -> Manifest? {
        guard let link else { return nil }
        let c = StoreLocal(store: store, link: link).chain
        return c.isEmpty ? nil : try? ManifestChain.verify(c, familyID: link.familyID, pin: link.pin)
    }

    // MARK: One action at a time

    /// Sharing actions run one after another; a second one waits for the first instead of being dropped (CR-14).
    /// Returns nil on success, or the error to show.
    @discardableResult
    private func run(_ work: () async throws -> Void) async -> String? {
        while isSyncing { try? await Task.sleep(for: .milliseconds(100)) }
        isSyncing = true
        defer { isSyncing = false }
        var message: String?
        do {
            try await work()
            link?.lastSync = .now
            link?.lastError = ""
        } catch {
            message = error.localizedDescription
            link?.lastError = message ?? ""
        }
        lastError = message
        try? store.context.save()
        return message
    }

    // MARK: Keeper

    @discardableResult
    func createFamily() async -> String? {
        await run {
            guard link == nil else { return }
            guard let vault else { throw SyncFailure.missingKey }
            let familyID = Data.random(16).hex
            let link = FamilyLink(familyID: familyID, pin: identity.signPub.sha256.hex, role: .keeper, scopes: Scope.initial)
            store.context.insert(link)
            let (core, local) = try parts(link)
            do {
                try await KeeperSync.createFamily(relay: core.relay, local: local, keys: core.keys, identity: identity,
                                                  familyID: familyID, recoveryPub: vault.recoverySigningKey.publicKey.x963Representation)
            } catch {
                store.context.delete(link)
                throw error
            }
            try await keeperSync(core)
        }
    }

    private func keeperSync(_ core: SyncCore) async throws {
        let report = try await KeeperSync(core: core).sync()
        pendingWidening = report.waitingForConfirmation
        unreadableRecords = report.unreadable
        if let link, let m = try? core.manifest() {
            link.manifestVersion = m.version
            link.scopes = m.member(identity.memberID)?.scopes ?? link.scopes
        }
    }

    @discardableResult
    func publishNow() async -> String? {
        await run {
            guard let link, link.role == .keeper else { return }
            try await keeperSync(try parts(link).0)
        }
    }

    /// The keeper agrees to show these items to more people, then they are shared.
    @discardableResult
    func confirmWidening(_ items: [KeeperSync.Widening]) async -> String? {
        await run {
            guard let link, link.role == .keeper else { return }
            let (core, local) = try parts(link)
            for w in items { local.sharing.confirmedWidening[w.key] = w.to.rawValue }
            try local.save()
            try await keeperSync(core)
        }
    }

    struct JoinCandidate: Identifiable {
        var id: String { request.signPub.base64EncodedString() }
        var request: JoinRequest
        var name: String
        var safetyCode: String
    }

    func makeInvite(role: Role, scopes: [Scope]) throws -> Invite {
        guard let link, link.role == .keeper else { throw WireError.notKeeper }
        let live = Set(manifest()?.liveScopes ?? Scope.initial)
        let host = store.settings()?.keeperID.flatMap { store.person($0)?.givenName }
        return Invite(familyID: link.familyID, pin: link.pin, secret: Data.random(32), role: role,
                      scopes: Array(Set(scopes + [.core]).subtracting([.private]).intersection(live)).sorted(),
                      hostName: host)
    }

    /// Where an earlier test build kept the inviter's name; only removed now (Fable L2).
    static let inviterNameKey = "inviteHostName"

    /// The inviter's first name from the link, so the waiting screen can say it. Display only.
    var inviterName: String? {
        guard let link, link.role != .keeper else { return nil }
        return StoreLocal(store: store, link: link).sharing.inviterName
    }

    func checkJoins(_ invite: Invite) async throws -> [JoinCandidate] {
        guard let link else { return [] }
        let requests = try await RelayClient.make(familyID: link.familyID, identity: identity).joins(invite.inviteID)
        return requests.compactMap { r in
            guard let name = try? r.open(secret: invite.secret) else { return nil }
            return JoinCandidate(request: r, name: name,
                                 safetyCode: JoinRequest.safetyCode(keeperSignPub: identity.signPub, memberSignPub: r.signPub))
        }
    }

    /// Adds a relative after the safety codes match. Saved on this phone first, so an interrupted add finishes on
    /// the next sync (CR-16).
    @discardableResult
    func admit(_ candidate: JoinCandidate, invite: Invite, personID: UUID?) async -> String? {
        await run {
            guard let link, link.role == .keeper else { return }
            let (core, local) = try parts(link)
            let member = ManifestMember(memberID: MemberID.of(signPub: candidate.request.signPub),
                                        signPub: candidate.request.signPub, agreePub: candidate.request.agreePub,
                                        role: invite.role, scopes: invite.scopes)
            local.sharing.pendingMembers.removeAll { $0.memberID == member.memberID }
            local.sharing.pendingMembers.append(member)
            store.apply(.member(MemberData(memberID: member.memberID, name: candidate.name, role: invite.role,
                                           scopes: invite.scopes, personID: personID)))
            try local.save()
            try await keeperSync(core)
            try? await core.relay.closeInvite(invite.inviteID)
        }
    }

    // MARK: Keeper: invitations sent as links (change 40; docs/proposals/remote-invite.md)

    /// Invitations sent as links, newest first.
    var remoteInvites: [(id: String, record: RemoteInviteRecord)] {
        guard let link, link.role == .keeper else { return [] }
        return StoreLocal(store: store, link: link).sharing.remoteInvites.map { (id: $0.key, record: $0.value) }
            .sorted { $0.record.createdAt > $1.record.createdAt }
    }

    func remoteInvite(_ id: String) -> RemoteInviteRecord? {
        guard let link else { return nil }
        return StoreLocal(store: store, link: link).sharing.remoteInvites[id]
    }

    private func updateRemote(_ id: String, _ change: (inout RemoteInviteRecord) -> Void) throws {
        guard let link else { return }
        let local = StoreLocal(store: store, link: link)
        guard var rec = local.sharing.remoteInvites[id] else { return }
        change(&rec)
        local.sharing.remoteInvites[id] = rec
        try store.context.save()
    }

    /// A new invitation for sending as a link. Always new, never the QR on screen, and recorded on this phone as a
    /// link before the share sheet opens (K1).
    func makeRemoteInvite(role: Role, scopes: [Scope], name: String, personID: UUID?) async -> Invite? {
        var made: Invite?
        let failure = await run {
            guard let link, link.role == .keeper else { throw WireError.notKeeper }
            var invite = try makeInvite(role: role, scopes: scopes)
            invite.remote = true
            let local = StoreLocal(store: store, link: link)
            // Finished invitations older than a week are forgotten, so the list stays short.
            local.sharing.remoteInvites = local.sharing.remoteInvites.filter { _, r in
                !(r.dead || r.added) || Date().timeIntervalSince(r.createdAt) < 7 * 24 * 3600
            }
            local.sharing.remoteInvites[invite.inviteID] = RemoteInviteRecord(link: invite.url.absoluteString, name: name,
                                                                              personID: personID, createdAt: Date())
            try store.context.save()
            made = invite
        }
        if failure != nil { return nil }
        return made
    }

    /// One pass over an invitation sent as a link: answers requests and reads reveals (K2-K4).
    @discardableResult
    func pollRemoteInvite(_ id: String) async -> String? {
        await run {
            guard let link, link.role == .keeper, var rec = remoteInvite(id), !rec.dead, !rec.added else { return }
            let relay = try RelayClient.make(familyID: link.familyID, identity: identity)
            let local = StoreLocal(store: store, link: link)
            defer { local.sharing.remoteInvites[id] = rec; try? store.context.save() }
            try await RemoteInviteKeeper(relay: relay, identity: identity).poll(&rec) { r in
                local.sharing.remoteInvites[id] = r
                try store.context.save()
            }
            if rec.dead { try? await relay.closeInvite(id) }
        }
    }

    /// The keeper typed the code the relative read out (K5a).
    func checkRemoteCode(_ id: String, typed: Int) async -> RemoteInviteKeeper.CodeResult {
        var result = RemoteInviteKeeper.CodeResult.dead
        await run {
            guard let link else { return }
            let relay = try RelayClient.make(familyID: link.familyID, identity: identity)
            try updateRemote(id) { rec in result = RemoteInviteKeeper(relay: relay, identity: identity).check(typed, &rec) }
            if result == .dead { try? await relay.closeInvite(id) }
        }
        return result
    }

    /// The relative's name and keys from the checked request, exactly as held on this phone (K5).
    func remoteCandidate(_ id: String, hash: String) -> (JoinCandidate, Invite)? {
        guard let rec = remoteInvite(id), let c = RemoteInviteKeeper.candidate(rec, hash: hash) else { return nil }
        return (JoinCandidate(request: c.request, name: c.name, safetyCode: ""), c.invite)
    }

    @discardableResult
    func admitRemote(_ id: String, hash: String) async -> String? {
        guard let pair = remoteCandidate(id, hash: hash) else { return "This invitation can't be used any more." }
        if let failure = await admit(pair.0, invite: pair.1, personID: remoteInvite(id)?.personID) { return failure }
        return await run { try updateRemote(id) { $0.markAdded() } }
    }

    @discardableResult
    func cancelRemoteInvite(_ id: String) async -> String? {
        await run {
            guard let link else { return }
            try updateRemote(id) { $0.kill("You cancelled this invitation.") }
            try? await RelayClient.make(familyID: link.familyID, identity: identity).closeInvite(id)
        }
    }

    /// Removes a member: new keys for every scope they held, records sealed again, and the others sent the new keys.
    /// Anything the member already downloaded stays on their phone (stated in the app).
    @discardableResult
    func remove(memberID: String) async -> String? {
        await run {
            guard let link, link.role == .keeper else { return }
            let (core, local) = try parts(link)
            // Saved as a removal first, so an interrupted one finishes on the next sync (CR-16, SR-01).
            if !local.sharing.pendingRemovals.contains(memberID) { local.sharing.pendingRemovals.append(memberID) }
            store.delete(type: .member, recordID: "member-\(memberID)")
            try local.save()
            backupSuggested = true
            try await keeperSync(core)
        }
    }

    /// The keeper agrees to replace records this phone can't open with deletions, so relatives can read again (SR-02).
    @discardableResult
    func dropUnreadable() async -> String? {
        await run {
            guard let link, link.role == .keeper else { return }
            let (core, local) = try parts(link)
            local.sharing.dropUnreadable = true
            try local.save()
            try await keeperSync(core)
        }
    }

    /// Members whose removal hasn't reached the family server yet (SR-23).
    var pendingRemovals: [String] {
        guard let link else { return [] }
        return StoreLocal(store: store, link: link).sharing.pendingRemovals
    }

    // MARK: Keeper: inbox

    func refreshInbox() async {
        await run {
            guard let link, link.role == .keeper else { return }
            let (core, _) = try parts(link)
            let known = Set(((try? store.context.fetch(FetchDescriptor<SuggestionItem>())) ?? []).map(\.suggestionID))
            let names = Dictionary(store.members().map { ($0.memberID, $0.name) }, uniquingKeysWith: { a, _ in a })
            let result = try await KeeperSync(core: core).readInbox(known: known)
            for s in result.new {
                store.context.insert(SuggestionItem(suggestionID: s.suggestionID, isIncoming: true, authorMemberID: s.author,
                                                    authorName: names[s.author] ?? "A relative", payload: s.payload,
                                                    note: s.note, createdAt: s.createdAt))
            }
            unopenedSuggestions = result.unopened
            try store.context.save()
        }
    }

    /// What the suggestion would change, for the inbox (CR-08).
    func existing(for payload: RecordPayload) -> RecordPayload? {
        let id = payload.recordID
        return store.allPayloads().first { $0.recordID == id && $0.type == payload.type }
    }

    /// Approves a suggestion, optionally as edited by the keeper, keeping the keeper's choice of who sees it.
    @discardableResult
    func approve(_ item: SuggestionItem, payload edited: RecordPayload? = nil) async -> String? {
        await run {
            guard let link, var payload = edited ?? item.payload else { return }
            if [RecordType.member, .settings, .line].contains(payload.type) { return }
            let (core, _) = try parts(link)
            payload = try await core.importBlobs(payload)
            if edited == nil { payload = SuggestionMerge.merge(payload, over: existing(for: payload)) }
            payload = Self.withSource(payload, name: item.authorName)
            store.apply(payload)
            item.status = .approved
            try store.context.save()
            try? await core.relay.deleteSuggestion(item.suggestionID)
            try await keeperSync(core)
        }
    }

    @discardableResult
    func decline(_ item: SuggestionItem) async -> String? {
        await run {
            guard let link else { return }
            item.status = .declined
            try? await RelayClient.make(familyID: link.familyID, identity: identity).deleteSuggestion(item.suggestionID)
        }
    }

    static func withSource(_ payload: RecordPayload, name: String) -> RecordPayload {
        switch payload {
        case .person(var d): if d.sourceName.isEmpty { d.sourceName = name }; return .person(d)
        case .photo(var d): if d.sourceName.isEmpty { d.sourceName = name }; return .photo(d)
        case .condition(var d): if d.source.isEmpty { d.source = "From \(name)" }; return .condition(d)
        case .story(var d): if d.author.isEmpty { d.author = name }; return .story(d)
        default: return payload
        }
    }

    // MARK: Relative

    /// Sends the join request; the keeper's phone must then add this person.
    @discardableResult
    func requestJoin(_ invite: Invite, name: String) async -> String? {
        UserDefaults.standard.removeObject(forKey: Self.inviterNameKey)
        if invite.remote { return await requestRemoteJoin(invite, name: name) }
        return await run {
            let relay = try RelayClient.make(familyID: invite.familyID, identity: identity)
            try await relay.postJoin(try JoinRequest.make(invite: invite, me: identity, name: name), inviteID: invite.inviteID)
            if link != nil { leaveFamily() }
            let newLink = FamilyLink(familyID: invite.familyID, pin: invite.pin, role: invite.role, scopes: invite.scopes)
            store.context.insert(newLink)
            StoreLocal(store: store, link: newLink).sharing.inviterName = invite.hostName
            try store.context.save()
        }
    }

    /// Joining by link: the request and its nonce are made once and saved on this phone before they are sent (J1).
    private func requestRemoteJoin(_ invite: Invite, name: String) async -> String? {
        await run {
            let relay = try RelayClient.make(familyID: invite.familyID, identity: identity)
            let attempt = try RemoteJoiner.start(invite, me: identity, name: name)
            if link != nil { leaveFamily() }
            let newLink = FamilyLink(familyID: invite.familyID, pin: invite.pin, role: invite.role, scopes: invite.scopes)
            store.context.insert(newLink)
            let local = StoreLocal(store: store, link: newLink)
            local.sharing.joining = attempt
            local.sharing.inviterName = invite.hostName
            try store.context.save()
            do {
                try await relay.postRemoteJoin(attempt.body, inviteID: invite.inviteID)
            } catch {
                // Nothing reached the keeper: forget the attempt, so the relative can try again from the start.
                store.context.delete(newLink)
                try? store.context.save()
                throw error
            }
        }
    }

    /// Joining by link: whether this phone is waiting on the safety-code check, its code once ready, and why it
    /// stopped if it did.
    var joining: JoinAttempt? {
        guard let link, link.role != .keeper else { return nil }
        return StoreLocal(store: store, link: link).sharing.joining
    }
    @Published private(set) var joinCode: String?

    /// One pass of the relative's side of the check (J1a, J2, J3). Quiet on network errors: the waiting screen
    /// keeps trying.
    func advanceRemoteJoin() async {
        await run {
            guard let link, link.role != .keeper, var attempt = joining, attempt.failed.isEmpty else { return }
            let local = StoreLocal(store: store, link: link)
            let relay = try RelayClient.make(familyID: link.familyID, identity: identity)
            let code = try? await RemoteJoiner(relay: relay, identity: identity).advance(&attempt) { a in
                local.sharing.joining = a
                try store.context.save()
            }
            local.sharing.joining = attempt
            if let code { joinCode = SAS.format(code) }
        }
    }

    /// Six digits from the current keeper's key in the verified manifest, the same key the keeper's phone uses (CR-22).
    /// Before this phone has the manifest, the founding keeper from the invite pin is the keeper.
    func safetyCode() -> String? {
        guard let link else { return nil }
        let chain = StoreLocal(store: store, link: link).chain
        let keeper: Data?
        if let m = manifest() { keeper = ManifestChain.keeperSignPub(m) }
        else if let first = chain.first, let m = try? WireJSON.decode(Manifest.self, first.body),
                m.member(first.by)?.signPub.sha256.hex == link.pin { keeper = m.member(first.by)?.signPub }
        else { keeper = nil }
        return keeper.map { JoinRequest.safetyCode(keeperSignPub: $0, memberSignPub: identity.signPub) }
    }

    /// Before the first manifest arrives, reads the chain so the safety code can be shown.
    func fetchChainForSafetyCode() async {
        guard let link, manifest() == nil, let p = try? parts(link) else { return }
        _ = try? await p.0.refreshChain()
        try? store.context.save()
    }

    enum PullResult { case waiting, updated, removed, failed }

    @discardableResult
    func pull() async -> PullResult {
        var result = PullResult.failed
        await run {
            guard let link, link.role != .keeper else { return }
            let (core, _) = try parts(link)
            switch try await MemberSync(core: core).pull() {
            case .waiting: result = .waiting
            case .removed: result = .removed
            case .updated:
                result = .updated
                if let m = try? core.manifest(), let me = m.member(identity.memberID) {
                    link.role = me.role
                    link.scopes = me.scopes
                    link.manifestVersion = m.version
                }
                reconcileOutgoingSuggestions()
            }
        }
        if result == .removed { leaveFamily() }
        return result
    }

    /// Sends a suggestion to the keeper. Returns nil once it is on the relay; anything else is the reason it wasn't sent.
    @discardableResult
    func suggest(_ payload: RecordPayload, note: String) async -> String? {
        await run {
            guard let link, link.role == .contributor else { throw WireError.notKeeper }
            let (core, _) = try parts(link)
            let id = Data.random(16).hex
            try await MemberSync(core: core).suggest(payload, note: note, id: id)
            let item = SuggestionItem(suggestionID: id, isIncoming: false, authorMemberID: identity.memberID,
                                      authorName: "You", payload: payload, note: note)
            item.status = .sent
            store.context.insert(item)
        }
    }

    /// Marks suggestions this phone sent once the shared record shows them. The relay does not tell a relative
    /// that something was declined, so a suggestion that never appears stays waiting.
    func reconcileOutgoingSuggestions() {
        guard link?.role == .contributor else { return }
        let items = (try? store.context.fetch(FetchDescriptor<SuggestionItem>())) ?? []
        var changed = false
        for item in items where !item.isIncoming && (item.status == .sent || item.status == .waiting) {
            guard let payload = item.payload else { continue }
            let next: SuggestionStatus
            if payload.isDeletion {
                next = existing(for: payload) == nil ? .approved : item.status
            } else if let current = existing(for: payload), current.reflects(payload) {
                next = .approved
            } else {
                next = item.status
            }
            if next != item.status { item.status = next; changed = true }
        }
        if changed { try? store.context.save() }
    }

    /// Erases the shared copy, keys and every piece of sharing state from this phone (CR-21).
    func leaveFamily() {
        store.eraseSharedCopy()
        ScopeKeyring.eraseAll()
        for key in ["headSeqs", "recordTypes", "wasMember"] { UserDefaults.standard.removeObject(forKey: key) }
        pendingWidening = []
        unopenedSuggestions = 0
        joinCode = nil
        UserDefaults.standard.removeObject(forKey: Self.inviterNameKey)
    }

    /// The keeper removes the whole family from the family server (CR-26). This phone's own records stay.
    @discardableResult
    func deleteFromServer() async -> String? {
        await run {
            guard let link, link.role == .keeper else { return }
            try await RelayClient.make(familyID: link.familyID, identity: identity).deleteFamily()
            store.context.delete(link)
            ScopeKeyring.eraseAll()
        }
    }

    // MARK: Keeper: recovery on a new phone

    /// After restoring the backup on a new phone, and after the keeper agrees (it signs out the old phone): the
    /// recovery key makes this phone the keeper with new keys, then anything the relay has that is newer than the
    /// backup is merged in before publishing (protocol 1.1, item 9; CR-17, CR-18).
    @discardableResult
    func reclaimKeeper() async -> String? {
        await run {
            guard let link, link.role == .keeper, let vault else { return }
            let (core, _) = try parts(link)
            let keeper = KeeperSync(core: core)
            let m = try await core.refreshChain()
            if m.member(identity.memberID) == nil { try await keeper.reclaim(recovery: vault.recoverySigningKey) }
            lastMerge = try await keeper.mergeFromRelay(try core.manifest())
            try await keeperSync(core)
        }
    }

    /// Whether this phone, restored from a backup, still has to take over as keeper.
    func needsReclaim() -> Bool {
        guard let link, link.role == .keeper, let m = manifest() else { return false }
        return m.member(identity.memberID) == nil
    }
}

// MARK: Adapters

/// Scope keys in the Keychain (ThisDeviceOnly).
struct KeychainScopeKeys: ScopeKeyStore {
    func key(_ scope: Scope, epoch: Int) -> SymmetricKey? { ScopeKeyring.key(scope, epoch: epoch) }
    func store(_ key: SymmetricKey, scope: Scope, epoch: Int) throws { try ScopeKeyring.store(key, scope: scope, epoch: epoch) }
    func remove(scope: Scope) { ScopeKeyring.remove(scope: scope) }
}

/// The app's store and family link as sharing sees them.
@MainActor
final class StoreLocal: SharingLocal {
    let store: FamilyStore
    let link: FamilyLink

    init(store: FamilyStore, link: FamilyLink) { self.store = store; self.link = link }

    var sharing: SharingState {
        get { (try? WireJSON.decode(SharingState.self, link.stateData)) ?? SharingState() }
        set { link.stateData = (try? WireJSON.encode(newValue)) ?? link.stateData }
    }

    var chain: [SignedObject] {
        get { (try? WireJSON.decode([SignedObject].self, link.chainData)) ?? [] }
        set {
            link.chainData = (try? WireJSON.encode(newValue)) ?? link.chainData
            link.manifestVersion = newValue.count
        }
    }

    func save() throws { try store.context.save() }

    func localPayloads() -> [RecordPayload] { store.allPayloads() }
    func scope(for payload: RecordPayload) -> Scope { store.policy.scope(for: payload) }
    func localMembers() -> [MemberData] {
        store.members().map { MemberData(memberID: $0.memberID, name: $0.name, role: $0.role, scopes: $0.scopes, personID: $0.personID) }
    }
    func localLines() -> [LineData] { store.lines() }
    func retiredLines() -> [Side] {
        (UserDefaults.standard.stringArray(forKey: "retiredLines") ?? []).compactMap(Side.init(rawValue:))
    }

    func blobRef(for attachmentID: UUID) -> BlobRef? {
        (try? store.context.fetch(FetchDescriptor<SyncedBlob>(predicate: #Predicate { $0.attachmentID == attachmentID })).first)?.ref
    }
    func attachment(_ id: UUID) -> Data? { try? AttachmentStore.shared.load(id) }
    func remember(_ ref: BlobRef, for attachmentID: UUID) { store.context.insert(SyncedBlob(attachmentID: attachmentID, ref: ref)) }
    func hasAttachment(_ id: UUID) -> Bool { AttachmentStore.shared.exists(id) }
    func saveAttachment(_ data: Data, id: UUID) throws { _ = try AttachmentStore.shared.save(data, id: id) }

    func apply(_ payload: RecordPayload) { store.apply(payload) }
    func removeLine(_ side: Side) {
        if let l = store.line(side) { store.context.delete(l) }
    }
    func hasRecord(_ payload: RecordPayload) -> Bool {
        if case .line(let d) = payload { return store.line(d.id) != nil }
        let id = payload.recordID, type = payload.type
        return store.allPayloads().contains { $0.recordID == id && $0.type == type }
    }
}
