import CryptoKit
import Foundation

// Family sharing logic that doesn't depend on SwiftData or the network, so it can be tested end to end against an
// in-memory relay (CR-30). SyncEngine adapts it to the app's store; RelayClient is the network side.
// Protocol: docs/sharing-protocol.md, version 1.2.

// MARK: Relay interface

enum RelayError: LocalizedError, Equatable {
    case notConfigured, http(Int, String), offline
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Family sharing isn't switched on in this test build yet."
        case .http(let code, let message): return message.isEmpty ? "Sharing didn't go through (\(code)). Try again." : message
        case .offline: return "Couldn't reach your family just now. Check your connection and try again."
        }
    }
    var isConflict: Bool { if case .http(409, _) = self { return true } else { return false } }
}

struct RecordBatchItem: Codable, Equatable {
    var recordID: String
    var rev: Int
    var object: SignedObject
}

struct InboxItem: Codable, Equatable {
    var id: String
    var sealed: HPKESeal.Sealed
}

/// What the app asks of the relay. Every call is signed by this device, except `postJoin`; `putManifest` can be
/// signed by the recovery key instead.
protocol RelayAPI {
    func chain() async throws -> [SignedObject]
    func putManifest(_ o: SignedObject, version: Int, requestSigner: P256.Signing.PrivateKey?) async throws
    func putGrant(_ o: SignedObject, scope: Scope, epoch: Int, memberID: String) async throws
    func myGrants() async throws -> [SignedObject]
    func records(_ scope: Scope) async throws -> [SignedObject]
    func revs(_ scope: Scope) async throws -> [String: Int]
    func putRecords(_ items: [RecordBatchItem], scope: Scope) async throws
    func head(_ scope: Scope) async throws -> SignedObject?
    func putHead(_ o: SignedObject, scope: Scope, seq: Int) async throws
    func putBlob(_ sealed: Data, id: String) async throws
    func blob(_ id: String) async throws -> Data
    func postSuggestion(_ sealed: HPKESeal.Sealed, id: String) async throws
    func inbox() async throws -> [InboxItem]
    func deleteSuggestion(_ id: String) async throws
    func postJoin(_ j: JoinRequest, inviteID: String) async throws
    func joins(_ inviteID: String) async throws -> [JoinRequest]
    func closeInvite(_ inviteID: String) async throws
    // Remote invitations (change 40; docs/proposals/remote-invite.md). Posting, reading the keeper's answer and
    // revealing are unsigned, because the relative isn't a member yet.
    func postRemoteJoin(_ body: Data, inviteID: String) async throws
    func rawJoins(_ inviteID: String) async throws -> [NumberedJoin]
    func putKeeperNonce(_ body: Data, inviteID: String, n: Int) async throws
    /// nil until the keeper has answered that request.
    func keeperNonce(inviteID: String, n: Int) async throws -> Data?
    func putReveal(_ body: Data, inviteID: String, n: Int) async throws
    /// nil until the relative has revealed.
    func reveal(inviteID: String, n: Int) async throws -> Data?
    func deleteFamily() async throws
}

/// Scope keys this phone holds. The app uses the Keychain (ScopeKeyring); tests use memory.
protocol ScopeKeyStore {
    func key(_ scope: Scope, epoch: Int) -> SymmetricKey?
    func store(_ key: SymmetricKey, scope: Scope, epoch: Int) throws
    func remove(scope: Scope)
}

// MARK: State kept on this phone

/// Everything sharing remembers between runs, kept with the family link rather than in UserDefaults (CR-21).
struct SharingState: Codable, Equatable {
    /// Keeper: what is on the relay, per "scope/recordID" (CR-19).
    struct Published: Codable, Equatable {
        var rev: Int
        /// SHA-256 of the payload as sent; "" forces a rewrite; `unknown` marks a record this phone couldn't open.
        var hash: String
        var type: RecordType
        var epoch: Int
        var deleted: Bool
        static let unknown = "?"
    }
    struct Head: Codable, Equatable { var seq: Int; var digest: String; var epoch: Int }
    /// Relative: what has been applied on this phone, per "scope/recordID" (CR-11).
    struct Seen: Codable, Equatable { var rev: Int; var type: RecordType; var deleted: Bool }

    var published: [String: Published] = [:]
    var heads: [String: Head] = [:]
    /// Keeper: "memberID/scope" to the epoch whose key that member has been sent (CR-16).
    var granted: [String: Int] = [:]
    /// Keeper: people accepted on this phone and not yet in a stored manifest (CR-16).
    var pendingMembers: [ManifestMember] = []
    /// Keeper: record keys whose wider audience the keeper has confirmed, to the scope confirmed (protocol 1.2, item 3).
    var confirmedWidening: [String: String] = [:]
    /// Keeper: members the keeper chose to remove; a member is never dropped just because this phone lacks their
    /// record (SR-01).
    var pendingRemovals: [String] = []
    /// Keeper: set when this phone was restored from a backup; nothing is published until the relay's newer records
    /// have been merged in (SR-01).
    var restoredNeedsMerge = false
    /// Keeper: the keeper agreed to replace records this phone can't open with deletions (SR-02).
    var dropUnreadable = false
    /// Keeper: scopes with a record write whose reply hasn't arrived; the next sync catches up first (RS-03).
    var unconfirmedScopes: [String] = []
    var seen: [String: Seen] = [:]
    var seenSeq: [String: Int] = [:]
    var wasMember = false
    /// Suggestions this phone couldn't open; kept on the relay, never deleted unread (CR-20).
    var unopenedSuggestions = 0
    /// Keeper: invitations sent as links, by invite ID (change 40, K1-K6).
    var remoteInvites: [String: RemoteInviteRecord] = [:]
    /// Relative: joining by link (change 40, J1).
    var joining: JoinAttempt?
    /// Set once person records already seen have been applied again, so a phone that updated after the keeper
    /// added other last names (change 45) receives them without waiting for the next edit (Fable D2).
    var replayedPeople = false
    /// Relative: the inviter's first name from the link, display only, kept with the rest of the sharing state
    /// rather than in UserDefaults (Fable L2).
    var inviterName: String?

    init() {}

    static func key(_ scope: Scope, _ recordID: String) -> String { "\(scope.rawValue)/\(recordID)" }
    static func split(_ key: String) -> (Scope, String)? {
        guard let slash = key.firstIndex(of: "/"), let scope = Scope(rawValue: String(key[..<slash])) else { return nil }
        return (scope, String(key[key.index(after: slash)...]))
    }

    // Missing fields decode to their defaults, so later builds can add state without losing it (CR-29).
    enum CodingKeys: String, CodingKey {
        case published, heads, granted, pendingMembers, confirmedWidening, seen, seenSeq, wasMember, unopenedSuggestions
        case pendingRemovals, restoredNeedsMerge, dropUnreadable, unconfirmedScopes, remoteInvites, joining
        case replayedPeople, inviterName
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        published = try c.decodeIfPresent([String: Published].self, forKey: .published) ?? [:]
        heads = try c.decodeIfPresent([String: Head].self, forKey: .heads) ?? [:]
        granted = try c.decodeIfPresent([String: Int].self, forKey: .granted) ?? [:]
        pendingMembers = try c.decodeIfPresent([ManifestMember].self, forKey: .pendingMembers) ?? []
        confirmedWidening = try c.decodeIfPresent([String: String].self, forKey: .confirmedWidening) ?? [:]
        seen = try c.decodeIfPresent([String: Seen].self, forKey: .seen) ?? [:]
        seenSeq = try c.decodeIfPresent([String: Int].self, forKey: .seenSeq) ?? [:]
        wasMember = try c.decodeIfPresent(Bool.self, forKey: .wasMember) ?? false
        unopenedSuggestions = try c.decodeIfPresent(Int.self, forKey: .unopenedSuggestions) ?? 0
        pendingRemovals = try c.decodeIfPresent([String].self, forKey: .pendingRemovals) ?? []
        restoredNeedsMerge = try c.decodeIfPresent(Bool.self, forKey: .restoredNeedsMerge) ?? false
        dropUnreadable = try c.decodeIfPresent(Bool.self, forKey: .dropUnreadable) ?? false
        unconfirmedScopes = try c.decodeIfPresent([String].self, forKey: .unconfirmedScopes) ?? []
        remoteInvites = try c.decodeIfPresent([String: RemoteInviteRecord].self, forKey: .remoteInvites) ?? [:]
        joining = try c.decodeIfPresent(JoinAttempt.self, forKey: .joining)
        replayedPeople = try c.decodeIfPresent(Bool.self, forKey: .replayedPeople) ?? false
        inviterName = try c.decodeIfPresent(String.self, forKey: .inviterName)
    }
}

/// The phone's own records and files, as sharing needs them.
@MainActor
protocol SharingLocal: AnyObject {
    var sharing: SharingState { get set }
    /// The verified manifest chain this phone last accepted.
    var chain: [SignedObject] { get set }
    /// Writes state, chain and applied records together.
    func save() throws

    // Keeper
    func localPayloads() -> [RecordPayload]
    func scope(for payload: RecordPayload) -> Scope
    func localMembers() -> [MemberData]
    func localLines() -> [LineData]
    func retiredLines() -> [Side]

    // Files
    func blobRef(for attachmentID: UUID) -> BlobRef?
    func attachment(_ id: UUID) -> Data?
    func remember(_ ref: BlobRef, for attachmentID: UUID)
    func hasAttachment(_ id: UUID) -> Bool
    func saveAttachment(_ data: Data, id: UUID) throws

    // Relative (and the keeper after a restore)
    func apply(_ payload: RecordPayload)
    /// Removes a family line's name from this phone (a line is never deleted by a record).
    func removeLine(_ side: Side)
    /// Whether this phone already holds that record (for a line, that line).
    func hasRecord(_ payload: RecordPayload) -> Bool
}

enum SyncFailure: LocalizedError, Equatable {
    case incomplete(Int)
    case tooManyLines
    case missingKey
    case notKeeperAnyMore
    case needsTakeOver
    var errorDescription: String? {
        switch self {
        case .incomplete: return "Some family records couldn't be checked, so they weren't shown. Try again later."
        case .tooManyLines: return "A family can have up to 12 lines."
        case .missingKey: return "This iPhone is missing what it needs to open the shared record. Restore from your backup, then try again."
        case .notKeeperAnyMore: return "Another iPhone is now the one that shares this family."
        case .needsTakeOver: return "This iPhone was restored from a backup. On Family sharing, choose to share from this iPhone again."
        }
    }
}

// MARK: Shared helpers

@MainActor
struct SyncCore {
    let relay: RelayAPI
    let local: SharingLocal
    let keys: ScopeKeyStore
    let identity: DeviceIdentity
    let familyID: String
    let pin: String

    /// Fetches, checks and keeps the relay's manifest chain. A shorter chain, or one that no longer starts with what
    /// this phone accepted before, is refused.
    func refreshChain() async throws -> Manifest {
        let fresh = try await relay.chain()
        let known = local.chain
        guard fresh.count >= known.count else { throw WireError.rollback }
        for (a, b) in zip(known, fresh) where a.body != b.body { throw WireError.brokenChain }
        let manifest = try ManifestChain.verify(fresh, familyID: familyID, pin: pin)
        local.chain = fresh
        return manifest
    }

    func manifest() throws -> Manifest {
        try ManifestChain.verify(local.chain, familyID: familyID, pin: pin)
    }

    // MARK: Blobs

    /// Uploads a photo or recording once and adds its blob reference to the payload.
    func attachBlobs(_ payload: RecordPayload) async throws -> RecordPayload {
        switch payload {
        case .photo(var d):
            d.blob = try await blobRef(for: d.attachmentID)
            return .photo(d)
        case .story(var d):
            if let a = d.audioID { d.audioBlob = try await blobRef(for: a) }
            return .story(d)
        case .document(var d):
            d.blob = try await blobRef(for: d.attachmentID)
            return .document(d)
        default:
            return payload
        }
    }

    private func blobRef(for attachmentID: UUID) async throws -> BlobRef? {
        if let ref = local.blobRef(for: attachmentID) { return ref }
        guard let data = local.attachment(attachmentID) else { return nil }
        let (ref, sealed) = try BlobRef.seal(data)
        try await relay.putBlob(sealed, id: ref.blobID)
        local.remember(ref, for: attachmentID)
        return ref
    }

    /// Downloads the files a payload refers to and keeps them sealed on this phone.
    func importBlobs(_ payload: RecordPayload) async throws -> RecordPayload {
        switch payload {
        case .photo(var d):
            if let ref = d.blob { try await importBlob(ref, as: d.attachmentID); d.blob = nil }
            return .photo(d)
        case .story(var d):
            if let ref = d.audioBlob, let a = d.audioID { try await importBlob(ref, as: a); d.audioBlob = nil }
            return .story(d)
        case .document(var d):
            if let ref = d.blob { try await importBlob(ref, as: d.attachmentID); d.blob = nil }
            return .document(d)
        default:
            return payload
        }
    }

    private func importBlob(_ ref: BlobRef, as attachmentID: UUID) async throws {
        if !local.hasAttachment(attachmentID) {
            try local.saveAttachment(try ref.open(try await relay.blob(ref.blobID)), id: attachmentID)
        }
        if local.blobRef(for: attachmentID) == nil { local.remember(ref, for: attachmentID) }
    }

    static func applyOrder(_ p: RecordPayload) -> Int {
        if p.isDeletion { return 4 }
        switch p.type {
        case .settings, .line: return 0
        case .person: return 1
        case .member: return 2
        default: return 3
        }
    }
}

// MARK: Keeper

@MainActor
struct KeeperSync {
    let core: SyncCore
    var relay: RelayAPI { core.relay }
    var local: SharingLocal { core.local }
    var keys: ScopeKeyStore { core.keys }
    var me: DeviceIdentity { core.identity }

    struct Report: Equatable {
        var written = 0
        /// Records on the relay this phone can't open (made after the backup it was restored from; SR-02).
        var unreadable = 0
        /// Items held back until the keeper confirms a wider audience (protocol 1.2, item 3).
        var waitingForConfirmation: [Widening] = []
    }

    struct Widening: Equatable, Identifiable {
        var id: String { key }
        var key: String
        var title: String
        var from: Scope
        var to: Scope
        /// How many more people would see it.
        var newReaders: Int
    }

    /// The whole keeper run, safe to repeat after any failure (CR-16): manifest, keys, records, heads.
    @discardableResult
    func sync() async throws -> Report {
        var manifest = try await core.refreshChain()
        if local.sharing.restoredNeedsMerge {
            // After a restore nothing is written until the relay's newer records are on this phone (SR-01).
            guard manifest.member(me.memberID)?.role == .keeper else { throw SyncFailure.needsTakeOver }
            _ = try await mergeFromRelay(manifest)
        }
        guard manifest.member(me.memberID)?.role == .keeper else { throw SyncFailure.notKeeperAnyMore }
        manifest = try await reconcileManifest(manifest)
        try await sendGrants(manifest)
        var report = try await publish(manifest, retry: true)
        try await publishHeads(manifest)
        report.unreadable = local.sharing.published.values.filter { $0.hash == SharingState.Published.unknown && !$0.deleted }.count
        if report.unreadable == 0 && local.sharing.dropUnreadable { local.sharing.dropUnreadable = false; try local.save() }
        return report
    }

    // MARK: Manifest

    /// The manifest this phone's records describe: members from local member records (plus people just accepted),
    /// lines from local lines, a new epoch for any scope someone lost (protocol 1.2, items 1, 5, 6).
    func desiredManifest(from cur: Manifest) throws -> Manifest {
        var next = cur
        let retired = Set(local.retiredLines().map { Scope(side: $0) })
        for line in local.localLines() {
            let s = Scope(side: line.id)
            if next.epochs[s.rawValue] == nil && !retired.contains(s) { next.epochs[s.rawValue] = 1 }
        }
        for s in retired where next.epochs[s.rawValue] != nil && !next.retired.contains(s.rawValue) {
            next.retired.append(s.rawValue)
        }
        next.retired.sort()
        guard next.liveLines.count <= Manifest.maxLiveLines, next.epochs.count <= Manifest.maxEpochs else {
            throw SyncFailure.tooManyLines
        }
        let wanted = Dictionary(local.localMembers().map { ($0.memberID, $0) }, uniquingKeysWith: { a, _ in a })
        func scopes(_ list: [Scope]) -> [Scope] {
            Array(Set([.core] + list.filter { $0.line != nil && next.isLive($0) })).sorted()
        }
        var members: [ManifestMember] = []
        for m in cur.members {
            if m.role == .keeper {
                var k = m
                k.scopes = next.liveScopes
                members.append(k)
            } else if local.sharing.pendingRemovals.contains(m.memberID) {
                continue
            } else if let w = wanted[m.memberID], w.role != .keeper {
                var x = m
                x.role = w.role
                x.scopes = scopes(w.scopes)
                members.append(x)
            } else {
                // No record on this phone (an older backup, say): keep them as they are (SR-01).
                var x = m
                x.scopes = scopes(m.scopes)
                members.append(x)
            }
        }
        for p in local.sharing.pendingMembers where !members.contains(where: { $0.memberID == p.memberID }) {
            guard let w = wanted[p.memberID], w.role != .keeper else { continue }
            var x = p
            x.role = w.role
            x.scopes = scopes(w.scopes)
            members.append(x)
        }
        next.members = members
        // Anyone who lost a scope means a new key for it, unless the line is being retired.
        var raise = Set<String>()
        for old in cur.members {
            let now = next.member(old.memberID)
            for s in old.scopes where !(now?.scopes.contains(s) ?? false) && !next.retired.contains(s.rawValue) {
                raise.insert(s.rawValue)
            }
        }
        for s in raise { next.epochs[s] = (cur.epochs[s] ?? 0) + 1 }
        return next
    }

    static func same(_ a: Manifest, _ b: Manifest) -> Bool {
        func norm(_ m: Manifest) -> [ManifestMember] { m.members.sorted { $0.memberID < $1.memberID } }
        return norm(a) == norm(b) && a.epochs == b.epochs && Set(a.retired) == Set(b.retired) && a.recoveryPub == b.recoveryPub
    }

    /// Writes the desired manifest if it differs. On a conflict, catches up with the relay and tries once more (CR-15).
    func reconcileManifest(_ current: Manifest, retry: Bool = true) async throws -> Manifest {
        var cur = current
        for attempt in 0..<2 {
            let desired = try desiredManifest(from: cur)
            var state = local.sharing
            state.pendingMembers.removeAll { p in cur.member(p.memberID) != nil }
            state.pendingRemovals.removeAll { id in cur.member(id) == nil }
            local.sharing = state
            if Self.same(desired, cur) { try local.save(); return cur }
            // A key for every new epoch before the manifest names it; kept if the write fails, so a retry reuses it.
            for (s, e) in desired.epochs where cur.epochs[s] != e {
                guard let scope = Scope(rawValue: s) else { continue }
                if keys.key(scope, epoch: e) == nil { try keys.store(SymmetricKey(size: .bits256), scope: scope, epoch: e) }
            }
            do {
                try await write(desired, after: cur)
                var state = local.sharing
                state.pendingMembers.removeAll { p in desired.member(p.memberID) != nil }
                state.pendingRemovals.removeAll { id in desired.member(id) == nil }
                local.sharing = state
                try local.save()
                return try core.manifest()
            } catch let e as RelayError where e.isConflict && attempt == 0 && retry {
                cur = try await core.refreshChain()
                guard cur.member(me.memberID)?.role == .keeper else { throw SyncFailure.notKeeperAnyMore }
            }
        }
        throw WireError.brokenChain
    }

    private func write(_ next: Manifest, after cur: Manifest, signer: P256.Signing.PrivateKey? = nil) async throws {
        guard let last = local.chain.last else { throw WireError.brokenChain }
        var m = next
        m.version = cur.version + 1
        m.prevHash = last.body.sha256.hex
        try ManifestRules.checkShape(m)
        try ManifestRules.checkStep(from: cur, to: m, byRecovery: signer != nil)
        let signed = try SignedObject.make(m, signer: signer ?? me.signing)
        try await relay.putManifest(signed, version: m.version, requestSigner: signer)
        local.chain.append(signed)
        try local.save()
    }

    // MARK: Grants

    /// Every member gets the current key for every scope they hold; old entries are dropped (CR-16).
    func sendGrants(_ manifest: Manifest) async throws {
        var granted = local.sharing.granted
        var keep = Set<String>()
        for member in manifest.members where member.role != .keeper {
            for scope in member.scopes {
                guard let epoch = manifest.epoch(scope) else { continue }
                let k = "\(member.memberID)/\(scope.rawValue)"
                keep.insert(k)
                if granted[k] == epoch { continue }
                guard let key = keys.key(scope, epoch: epoch) else { throw SyncFailure.missingKey }
                let grant = try ScopeGrant.make(key: key, familyID: manifest.familyID, scope: scope, epoch: epoch,
                                                to: member, keeper: me.signing)
                try await relay.putGrant(grant, scope: scope, epoch: epoch, memberID: member.memberID)
                granted[k] = epoch
                local.sharing.granted = granted
                try local.save()
            }
        }
        local.sharing.granted = granted.filter { keep.contains($0.key) }
        try local.save()
    }

    // MARK: Records

    /// Who can read a scope: the keeper plus each member holding it.
    static func readers(_ scope: Scope, _ manifest: Manifest) -> Set<String> {
        Set(manifest.members.filter { $0.role == .keeper || $0.scopes.contains(scope) }.map(\.memberID))
    }

    struct Planned {
        var scope: Scope
        var recordID: String
        var rev: Int
        var payload: RecordPayload
        var state: SharingState.Published
    }

    /// Works out every write this run needs (pure apart from uploading files).
    func plan(_ manifest: Manifest) async throws -> (writes: [Planned], report: Report) {
        let state = local.sharing
        var report = Report()
        var wanted: [String: (Scope, RecordPayload)] = [:]
        for payload in local.localPayloads() {
            let scope = local.scope(for: payload)
            guard manifest.isLive(scope) else { continue }
            wanted[SharingState.key(scope, payload.recordID)] = (scope, payload)
        }
        // Rescoping: where else each record ID is live on the relay now.
        var liveAt: [String: [Scope]] = [:]
        for (k, p) in state.published where !p.deleted {
            if let (s, id) = SharingState.split(k) { liveAt[id, default: []].append(s) }
        }
        var held = Set<String>()   // old keys kept because the move waits for confirmation
        var writes: [Planned] = []

        for (k, (scope, raw)) in wanted.sorted(by: { $0.key < $1.key }) {
            let prior = state.published[k]
            let epoch = manifest.epoch(scope)!
            // A move to a wider audience waits for the keeper (protocol 1.2, item 3; CR-07).
            if raw.type != .line, prior == nil || prior!.deleted, let from = liveAt[raw.recordID]?.first(where: { $0 != scope }) {
                let gain = Self.readers(scope, manifest).subtracting(Self.readers(from, manifest))
                if !gain.isEmpty && state.confirmedWidening[k] != scope.rawValue {
                    report.waitingForConfirmation.append(Widening(key: k, title: raw.summary, from: from, to: scope,
                                                                  newReaders: gain.count))
                    held.insert(SharingState.key(from, raw.recordID))
                    continue
                }
            }
            let payload = try await core.attachBlobs(raw)
            let hash = try WireJSON.encode(payload).sha256.hex
            if let prior, !prior.deleted, prior.hash == hash, prior.epoch == epoch { continue }
            let rev = (prior?.rev ?? 0) + 1
            writes.append(Planned(scope: scope, recordID: raw.recordID, rev: rev, payload: payload,
                                  state: .init(rev: rev, hash: hash, type: raw.type, epoch: epoch, deleted: false)))
        }
        // Gone from this phone, or moved: a deletion where it was. Deletion markers are sealed again after a new key.
        for (k, prior) in state.published.sorted(by: { $0.key < $1.key }) where wanted[k] == nil && !held.contains(k) {
            guard let (scope, id) = SharingState.split(k), manifest.isLive(scope), let epoch = manifest.epoch(scope) else { continue }
            // Never delete what this phone couldn't read, unless the keeper agreed (SR-02).
            if prior.hash == SharingState.Published.unknown && !(state.dropUnreadable && !prior.deleted) { continue }
            if prior.deleted && prior.epoch == epoch { continue }
            if prior.type == .line { continue }   // a line record is never deleted (protocol 1.2, item 4)
            let rev = prior.rev + 1
            writes.append(Planned(scope: scope, recordID: id, rev: rev, payload: .deletion(type: prior.type, recordID: id),
                                  state: .init(rev: rev, hash: "", type: prior.type, epoch: epoch, deleted: true)))
        }
        // Lines first in each scope, so a line's name arrives before anything in it.
        writes.sort { a, b in
            (a.scope, a.payload.type == .line ? 0 : 1, a.recordID) < (b.scope, b.payload.type == .line ? 0 : 1, b.recordID)
        }
        return (writes, report)
    }

    func publish(_ manifest: Manifest, retry: Bool) async throws -> Report {
        // A write whose reply was lost last time: take the relay's revs before planning (RS-03).
        for raw in local.sharing.unconfirmedScopes {
            if let scope = Scope(rawValue: raw), manifest.isLive(scope) { try await adoptRevs(scope, lostReply: true) }
        }
        local.sharing.unconfirmedScopes = []
        try local.save()
        var (writes, report) = try await plan(manifest)
        // Retired scopes are gone from the relay; forget them.
        local.sharing.published = local.sharing.published.filter { k, _ in
            SharingState.split(k).map { manifest.isLive($0.0) } ?? false
        }
        let byScope = Dictionary(grouping: writes, by: \.scope)
        for scope in byScope.keys.sorted() {
            let list = byScope[scope]!
            guard let epoch = manifest.epoch(scope), let key = keys.key(scope, epoch: epoch) else { throw SyncFailure.missingKey }
            for start in stride(from: 0, to: list.count, by: 200) {
                let chunk = Array(list[start..<min(start + 200, list.count)])
                let items = try chunk.map { w in
                    RecordBatchItem(recordID: w.recordID, rev: w.rev,
                                    object: try RecordEnvelope.seal(w.payload, familyID: manifest.familyID, scope: scope,
                                                                    epoch: epoch, rev: w.rev, key: key, keeper: me.signing))
                }
                if !local.sharing.unconfirmedScopes.contains(scope.rawValue) {
                    local.sharing.unconfirmedScopes.append(scope.rawValue)
                    try local.save()
                }
                do {
                    try await relay.putRecords(items, scope: scope)
                    local.sharing.unconfirmedScopes.removeAll { $0 == scope.rawValue }
                } catch let e as RelayError where e.isConflict && retry {
                    local.sharing.unconfirmedScopes.removeAll { $0 == scope.rawValue }
                    // The relay already has newer revs (a lost reply, or a restore): adopt them and plan again (CR-15).
                    for s in manifest.liveScopes { try await adoptRevs(s) }
                    return try await publish(manifest, retry: false)
                }
                for w in chunk {
                    let k = SharingState.key(scope, w.recordID)
                    local.sharing.published[k] = w.state
                    local.sharing.confirmedWidening[k] = nil   // one confirmation covers one move (SR-06)
                }
                report.written += chunk.count
                try local.save()
            }
        }
        return report
    }

    /// Takes the relay's revs for a scope (routing fields only) so the next write continues the sequence.
    /// - Parameter lostReply: the scope carries the "not confirmed" mark, so a record this phone never recorded is
    ///   its own write whose reply was lost and may be deleted (RS-03). Otherwise it is kept as unknown (RT-03).
    func adoptRevs(_ scope: Scope, lostReply: Bool = false) async throws {
        for (id, rev) in try await relay.revs(scope) {
            let k = SharingState.key(scope, id)
            if var p = local.sharing.published[k] {
                if p.rev < rev {
                    p.rev = rev
                    if p.hash != SharingState.Published.unknown { p.hash = ""; p.deleted = false }
                }
                local.sharing.published[k] = p
            } else {
                // Rewritten if this phone holds it; deleted only when it is this phone's own lost write (RS-03, RT-03).
                local.sharing.published[k] = .init(rev: rev, hash: lostReply ? "" : SharingState.Published.unknown,
                                                   type: .person, epoch: 0, deleted: false)
            }
        }
        try local.save()
    }

    // MARK: Heads

    /// A new signed head for every live scope whose contents or key changed since the last one (CR-13).
    func publishHeads(_ manifest: Manifest) async throws {
        for scope in manifest.liveScopes {
            guard let epoch = manifest.epoch(scope) else { continue }
            let revs = Self.revs(local.sharing, scope)
            let digest = ScopeHead.digest(revs)
            let last = local.sharing.heads[scope.rawValue]
            if let last, last.digest == digest, last.epoch == epoch { continue }
            guard let key = keys.key(scope, epoch: epoch) else { throw SyncFailure.missingKey }
            var seq: Int
            if let last { seq = last.seq } else { seq = try await relaySeq(scope) }
            for attempt in 0..<2 {
                seq += 1
                let head = try ScopeHead.make(revs: revs, familyID: manifest.familyID, scope: scope, seq: seq, epoch: epoch,
                                              key: key, keeper: me.signing)
                do {
                    try await relay.putHead(head, scope: scope, seq: seq)
                    local.sharing.heads[scope.rawValue] = .init(seq: seq, digest: digest, epoch: epoch)
                    try local.save()
                    break
                } catch let e as RelayError where e.isConflict && attempt == 0 {
                    seq = try await relaySeq(scope)
                }
            }
        }
    }

    static func revs(_ state: SharingState, _ scope: Scope) -> [String: Int] {
        var out: [String: Int] = [:]
        for (k, p) in state.published { if let (s, id) = SharingState.split(k), s == scope { out[id] = p.rev } }
        return out
    }

    private func relaySeq(_ scope: Scope) async throws -> Int {
        guard let o = try await relay.head(scope), let h = try? WireJSON.decode(ScopeHead.self, o.body) else { return 0 }
        return h.seq
    }

    // MARK: Start, invite, recover

    /// Starts a family: the first manifest, a key for each starting scope, then the first publish.
    static func createFamily(relay: RelayAPI, local: SharingLocal, keys: ScopeKeyStore, identity: DeviceIdentity,
                             familyID: String, recoveryPub: Data) async throws {
        let me = ManifestMember(memberID: identity.memberID, signPub: identity.signPub, agreePub: identity.agreePub,
                                role: .keeper, scopes: Scope.initial)
        let manifest = Manifest.first(familyID: familyID, keeper: me, recoveryPub: recoveryPub)
        for scope in Scope.initial where keys.key(scope, epoch: 1) == nil {
            try keys.store(SymmetricKey(size: .bits256), scope: scope, epoch: 1)
        }
        let signed = try SignedObject.make(manifest, signer: identity.signing)
        try await relay.putManifest(signed, version: 1, requestSigner: nil)
        local.chain = [signed]
        try local.save()
    }

    struct MergeResult: Equatable { var added = 0; var replaced = 0; var removed = 0; var unreadable = 0 }

    /// After a restore: everything the relay holds that this phone can open replaces the backup's copy, and the
    /// relay's deletions are applied, so nothing added, changed or removed since the backup is undone (CR-17, SR-01,
    /// SR-03). File references are kept, so nothing is uploaded again (SR-04). Safe to repeat; publishing waits for it.
    @discardableResult
    func mergeFromRelay(_ manifest: Manifest) async throws -> MergeResult {
        var result = MergeResult()
        // Records still carry the old keeper's signature until they are sealed again; accept any keeper the verified
        // chain has had, for reading only.
        var readable = manifest
        for o in local.chain {
            guard let m = try? WireJSON.decode(Manifest.self, o.body) else { continue }
            for k in m.keepers where readable.member(k.memberID) == nil { readable.members.append(k) }
        }
        var opened: [(String, Scope, RecordEnvelope, RecordPayload)] = []
        // Where each record ID may be live on the relay: copies opened now, copies merged in an earlier run that
        // stopped, and copies this phone can't open (which might be live). A deletion is applied only when no other
        // scope may hold the record, so a resumed merge never loses something that moved (RS-01).
        var maybeLiveIn: [String: Set<Scope>] = [:]
        for scope in manifest.liveScopes {
            for object in try await relay.records(scope) {
                guard let env = try? WireJSON.decode(RecordEnvelope.self, object.body), env.scope == scope else { continue }
                let k = SharingState.key(scope, env.recordID)
                if let p = local.sharing.published[k], p.rev >= env.rev, p.hash != "", p.hash != SharingState.Published.unknown {
                    if !p.deleted { maybeLiveIn[env.recordID, default: []].insert(scope) }
                    continue
                }
                if let (e, payload) = try? RecordEnvelope.open(object, manifest: readable, keys: { s, e in keys.key(s, epoch: e) }) {
                    opened.append((k, scope, e, payload))
                    if !payload.isDeletion { maybeLiveIn[e.recordID, default: []].insert(scope) }
                } else {
                    local.sharing.published[k] = .init(rev: env.rev, hash: SharingState.Published.unknown, type: .person,
                                                       epoch: env.epoch, deleted: false)
                    maybeLiveIn[env.recordID, default: []].insert(scope)
                    result.unreadable += 1
                }
            }
        }
        let liveIn = maybeLiveIn
        for (k, scope, env, payload) in opened.sorted(by: { SyncCore.applyOrder($0.3) < SyncCore.applyOrder($1.3) }) {
            if payload.isDeletion {
                if liveIn[env.recordID, default: []].subtracting([scope]).isEmpty, local.hasRecord(payload) {
                    local.apply(payload)
                    result.removed += 1
                }
            } else if case .member(let d) = payload, local.sharing.pendingRemovals.contains(d.memberID) {
                // The keeper removed them after the restore; the next publish deletes this record (RT-02).
            } else {
                let existed = local.hasRecord(payload)
                local.apply(try await core.importBlobs(payload))
                if existed { result.replaced += 1 } else { result.added += 1 }
            }
            let hash = payload.isDeletion ? "" : try WireJSON.encode(payload).sha256.hex
            local.sharing.published[k] = .init(rev: env.rev, hash: hash, type: payload.type, epoch: env.epoch,
                                               deleted: payload.isDeletion)
            try local.save()
        }
        // The members list follows the manifest, which this phone can always read (RS-02).
        let localMembers = Dictionary(local.localMembers().map { ($0.memberID, $0) }, uniquingKeysWith: { a, _ in a })
        let removing = Set(local.sharing.pendingRemovals)
        for m in manifest.members where m.role != .keeper && !removing.contains(m.memberID) {
            if var d = localMembers[m.memberID] {
                // Role and lines as the manifest has them now, so nothing the keeper took away comes back (RT-01).
                if d.role != m.role || Set(d.scopes) != Set(m.scopes) {
                    d.role = m.role
                    d.scopes = m.scopes
                    local.apply(.member(d))
                }
            } else {
                local.apply(.member(MemberData(memberID: m.memberID, name: "Relative (name not in this backup)", role: m.role,
                                               scopes: m.scopes)))
            }
        }
        let pending = Set(local.sharing.pendingMembers.map(\.memberID))
        for id in localMembers.keys where manifest.member(id) == nil && !pending.contains(id) {
            local.apply(.deletion(type: .member, recordID: "member-\(id)"))
        }
        local.sharing.restoredNeedsMerge = false
        try local.save()
        return result
    }

    /// The recovery key replaces the old keeper device with this one; every live scope moves to a new key
    /// (protocol 1.1, item 9; CR-31). Call `mergeFromRelay` first.
    func reclaim(recovery: P256.Signing.PrivateKey) async throws {
        let cur = try await core.refreshChain()
        guard cur.member(me.memberID) == nil else { return }
        var next = cur
        next.members.removeAll { $0.role == .keeper }
        next.members.append(ManifestMember(memberID: me.memberID, signPub: me.signPub, agreePub: me.agreePub,
                                           role: .keeper, scopes: cur.liveScopes))
        for (s, e) in cur.epochs where !cur.retired.contains(s) {
            next.epochs[s] = e + 1
            if let scope = Scope(rawValue: s), keys.key(scope, epoch: e + 1) == nil {
                try keys.store(SymmetricKey(size: .bits256), scope: scope, epoch: e + 1)
            }
        }
        try await write(next, after: cur, signer: recovery)
        local.sharing.granted = [:]
        local.sharing.heads = [:]
        try local.save()
    }

    // MARK: Inbox

    struct InboxResult { var new: [Suggestion] = []; var refused = 0; var unopened = 0 }

    /// Opens new suggestions. Ones this phone can't open stay on the relay (CR-20); ones that try to change members,
    /// settings or lines are refused and removed (CR-08).
    func readInbox(known: Set<String>) async throws -> InboxResult {
        let manifest = try core.manifest()
        var out = InboxResult()
        for item in try await relay.inbox() where !known.contains(item.id) {
            guard let s = try? Suggestion.open(item.sealed, suggestionID: item.id, manifest: manifest, me: me) else {
                out.unopened += 1
                continue
            }
            switch s.payload.type {
            case .member, .settings, .line:
                out.refused += 1
                try? await relay.deleteSuggestion(item.id)
            default:
                out.new.append(s)
            }
        }
        local.sharing.unopenedSuggestions = out.unopened
        try local.save()
        return out
    }
}

// MARK: Relative

@MainActor
struct MemberSync {
    let core: SyncCore
    var relay: RelayAPI { core.relay }
    var local: SharingLocal { core.local }
    var keys: ScopeKeyStore { core.keys }

    enum Result: Equatable { case waiting, updated, removed }

    func pull() async throws -> Result {
        let manifest = try await core.refreshChain()
        guard let me = manifest.member(core.identity.memberID) else {
            try local.save()
            return local.sharing.wasMember ? .removed : .waiting
        }
        local.sharing.wasMember = true
        for grant in try await relay.myGrants() {
            if let (scope, epoch, key) = try? ScopeGrant.open(grant, manifest: manifest, me: core.identity) {
                try keys.store(key, scope: scope, epoch: epoch)
            }
        }
        let readable = me.scopes.filter { $0 != .private && manifest.isLive($0) }

        // Check each scope's signed head before using anything in it (CR-12).
        struct Accepted { var scope: Scope; var records: [(RecordEnvelope, RecordPayload)]; var seq: Int? }
        var accepted: [Accepted] = []
        var problems = 0
        for scope in readable {
            let objects = try await relay.records(scope)
            var opened: [(RecordEnvelope, RecordPayload)] = []
            var bad = false
            for o in objects {
                guard let r = try? RecordEnvelope.open(o, manifest: manifest, keys: { s, e in keys.key(s, epoch: e) }),
                      r.0.scope == scope else { bad = true; break }
                opened.append(r)
            }
            let headObject = try await relay.head(scope)
            let lastSeq = local.sharing.seenSeq[scope.rawValue]
            guard !bad else { problems += 1; continue }
            guard let headObject else {
                if lastSeq != nil || !objects.isEmpty { problems += 1; continue }
                accepted.append(Accepted(scope: scope, records: [], seq: nil))
                continue
            }
            guard let (head, contents) = try? ScopeHead.open(headObject, manifest: manifest, key: { s, e in keys.key(s, epoch: e) }),
                  head.scope == scope, head.seq >= (lastSeq ?? 0),
                  contents.digest == ScopeHead.digest(Dictionary(opened.map { ($0.0.recordID, $0.0.rev) },
                                                                 uniquingKeysWith: { max($0, $1) }))
            else { problems += 1; continue }
            accepted.append(Accepted(scope: scope, records: opened, seq: head.seq))
        }

        // A record that moved scope is a deletion in one and a record in another: apply the deletion only if the
        // record isn't live in another scope this phone reads (CR-10).
        var liveIn: [String: Set<Scope>] = [:]
        for a in accepted { for (env, p) in a.records where !p.isDeletion { liveIn[env.recordID, default: []].insert(a.scope) } }
        let failedScopes = Set(readable).subtracting(accepted.map(\.scope))
        var todo: [(String, RecordEnvelope, RecordPayload)] = []
        // Once after updating, people already seen at this rev are applied again (Fable D2). `seen` is left as it is:
        // it is the rollback floor.
        let replayPeople = !local.sharing.replayedPeople
        for a in accepted {
            for (env, p) in a.records {
                let k = SharingState.key(a.scope, env.recordID)
                if let seen = local.sharing.seen[k], seen.rev > env.rev
                    || (seen.rev == env.rev && !(replayPeople && p.type == .person && !p.isDeletion)) { continue }
                todo.append((k, env, p))
            }
        }
        // Scopes this phone no longer reads (taken away or retired): remove what came only from them (protocol 1.2, item 6).
        var dropped: [(String, SharingState.Seen)] = []
        for (k, seen) in local.sharing.seen {
            guard let (s, _) = SharingState.split(k) else { continue }
            if !readable.contains(s) { dropped.append((k, seen)) }
        }

        for (k, env, p) in todo.sorted(by: { SyncCore.applyOrder($0.2) < SyncCore.applyOrder($1.2) }) {
            if p.isDeletion {
                // While any scope this phone reads failed its check, deletions wait: the record may have moved there
                // (SR-05). Not marked seen, so the next clean pull applies them.
                if !failedScopes.isEmpty { continue }
                let elsewhere = liveIn[env.recordID, default: []].subtracting([env.scope])
                if elsewhere.isEmpty { local.apply(p) }
            } else {
                local.apply(try await core.importBlobs(p))
            }
            // Marked as seen only once applied, so a failure part-way is picked up next time (CR-11).
            local.sharing.seen[k] = .init(rev: env.rev, type: p.type, deleted: p.isDeletion)
            try local.save()
        }
        if failedScopes.isEmpty {
            for (k, seen) in dropped {
                local.sharing.seen[k] = nil
                guard let (s, id) = SharingState.split(k) else { continue }
                if seen.type == .line, let side = s.line { local.removeLine(side) }   // protocol 1.2, item 6 (SR-21)
                guard !seen.deleted, seen.type != .line else { continue }
                let stillLive = liveIn[id] != nil || local.sharing.seen.contains { key, x in
                    SharingState.split(key).map { $0.1 == id && $0.0 != s && !x.deleted } ?? false
                }
                if !stillLive { local.apply(.deletion(type: seen.type, recordID: id)) }
            }
            for (k, _) in dropped {
                if let (s, _) = SharingState.split(k), !manifest.isLive(s) { keys.remove(scope: s) }
            }
        }
        for a in accepted { if let seq = a.seq { local.sharing.seenSeq[a.scope.rawValue] = seq } }
        for s in local.sharing.seenSeq.keys where !readable.contains(where: { $0.rawValue == s }) { local.sharing.seenSeq[s] = nil }
        if problems == 0 && failedScopes.isEmpty { local.sharing.replayedPeople = true }
        try local.save()
        if problems > 0 { throw SyncFailure.incomplete(problems) }
        return .updated
    }

    /// Seals a suggestion to the current keeper, after fetching the latest manifest (CR-20).
    func suggest(_ payload: RecordPayload, note: String, id: String = Data.random(16).hex) async throws {
        let manifest = try await core.refreshChain()
        guard let me = manifest.member(core.identity.memberID), me.role == .contributor,
              let keeper = manifest.keepers.first else { throw WireError.notKeeper }
        let wire = try await core.attachBlobs(payload)
        let s = Suggestion(familyID: manifest.familyID, suggestionID: id, recipients: [keeper.memberID],
                           author: core.identity.memberID, payload: wire, note: note, createdAt: .now)
        try await relay.postSuggestion(try Suggestion.seal(s, author: core.identity.signing, to: keeper), id: id)
        try local.save()
    }
}

// MARK: Approving suggestions

enum SuggestionMerge {
    /// D1 (Fable, change 45): a suggestion states the other last names only when the relative changed them. A phone
    /// that updated late may hold an empty list for a person whose names it never received; sending that list would
    /// erase the keeper's. `stored` is what this phone holds for the person, nil when the person is new here.
    static func stating(_ payload: RecordPayload, storedOtherNames stored: [String]?) -> RecordPayload {
        guard case .person(var d) = payload, let stored else { return payload }
        let birth = PersonNames.birthSurname(d)
        if PersonNames.clamp(d.otherNames ?? [], current: d.familyName, birth: birth)
            == PersonNames.clamp(stored, current: d.familyName, birth: birth) {
            d.otherNames = nil
        }
        return .person(d)
    }

    /// What a contributor may change. Who sees a person or item (side, private flag, health sharing) stays as the
    /// keeper set it (CR-08).
    static func merge(_ incoming: RecordPayload, over existing: RecordPayload?) -> RecordPayload {
        switch (incoming, existing) {
        case (.person(var d), .person(let old)?):
            d.side = old.side; d.isPrivate = old.isPrivate
            // A relative on an older build sends no other last names; that must not erase them (change 45).
            if d.otherNames == nil { d.otherNames = old.otherNames }
            return .person(d)
        case (.person(var d), nil):
            d.isPrivate = true   // a new person stays with the keeper until the keeper places them
            return .person(d)
        case (.condition(var d), .condition(let old)?):
            d.sharing = old.sharing
            return .condition(d)
        case (.condition(var d), nil):
            d.sharing = .keeperOnly
            return .condition(d)
        case (.story(var d), .story(let old)?):
            d.isPrivate = old.isPrivate
            return .story(d)
        case (.photo(var d), .photo(let old)?):
            d.isPrivate = old.isPrivate
            return .photo(d)
        case (.document(var d), .document(let old)?):
            d.isPrivate = old.isPrivate
            return .document(d)
        default:
            return incoming
        }
    }
}

/// In-memory scope keys, for tests and for previews.
final class MemoryKeyStore: ScopeKeyStore {
    var keys: [String: SymmetricKey] = [:]
    init() {}
    func key(_ scope: Scope, epoch: Int) -> SymmetricKey? { keys["\(scope.rawValue)/\(epoch)"] }
    func store(_ key: SymmetricKey, scope: Scope, epoch: Int) throws { keys["\(scope.rawValue)/\(epoch)"] = key }
    func remove(scope: Scope) { keys = keys.filter { !$0.key.hasPrefix("\(scope.rawValue)/") } }
}
