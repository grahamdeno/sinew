import CryptoKit
import Foundation
import SwiftData

/// Runs family sharing on this phone, following docs/sharing-protocol.md (version 1.1, first build scope).
/// The keeper publishes signed, sealed records; relatives pull what their keys open and send suggestions back.
@MainActor
final class SyncEngine: ObservableObject {
    @Published private(set) var isSyncing = false
    @Published var lastError: String?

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

    private func client(_ link: FamilyLink) throws -> RelayClient {
        try RelayClient.make(familyID: link.familyID, identity: identity)
    }

    private func chain(_ link: FamilyLink) -> [SignedObject] {
        (try? WireJSON.decode([SignedObject].self, link.chainData)) ?? []
    }

    func manifest() -> Manifest? {
        guard let link else { return nil }
        let c = chain(link)
        guard !c.isEmpty else { return nil }
        return try? ManifestChain.verify(c, familyID: link.familyID, pin: link.pin)
    }

    private func run(_ work: () async throws -> Void) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await work()
            lastError = nil
            link?.lastSync = .now
            link?.lastError = ""
        } catch {
            lastError = error.localizedDescription
            link?.lastError = error.localizedDescription
        }
        try? store.context.save()
    }

    // MARK: Keeper: start a family

    func createFamily() async {
        await run {
            guard link == nil, let vault else { return }
            let familyID = Data.random(16).hex
            let me = ManifestMember(memberID: identity.memberID, signPub: identity.signPub, agreePub: identity.agreePub,
                                    role: .keeper, scopes: Scope.allCases)
            let manifest = Manifest(familyID: familyID, version: 1, prevHash: "", members: [me],
                                    epochs: Dictionary(uniqueKeysWithValues: Scope.allCases.map { ($0.rawValue, 1) }),
                                    recoveryPub: vault.recoverySigningKey.publicKey.x963Representation)
            let signed = try SignedObject.make(manifest, signer: identity.signing)
            let relay = try RelayClient.make(familyID: familyID, identity: identity)
            try await relay.putManifest(signed, version: 1)
            for scope in Scope.allCases { try ScopeKeyring.store(SymmetricKey(size: .bits256), scope: scope, epoch: 1) }
            let link = FamilyLink(familyID: familyID, pin: identity.signPub.sha256.hex, role: .keeper, scopes: Scope.allCases)
            link.chainData = try WireJSON.encode([signed])
            link.manifestVersion = 1
            store.context.insert(link)
            try store.context.save()
            try await publish(relay: relay, manifest: manifest)
        }
    }

    // MARK: Keeper: invites

    struct JoinCandidate: Identifiable {
        var id: String { request.signPub.base64EncodedString() }
        var request: JoinRequest
        var name: String
        var safetyCode: String
    }

    func makeInvite(role: Role, scopes: [Scope]) throws -> Invite {
        guard let link, link.role == .keeper else { throw WireError.notKeeper }
        let invite = Invite(familyID: link.familyID, pin: link.pin, secret: Data.random(32), role: role,
                            scopes: Array(Set(scopes + [.core]).subtracting([.private])).sorted())
        return invite
    }

    func checkJoins(_ invite: Invite) async throws -> [JoinCandidate] {
        guard let link else { return [] }
        let requests = try await client(link).joins(invite.inviteID)
        return requests.compactMap { r in
            guard let name = try? r.open(secret: invite.secret) else { return nil }
            return JoinCandidate(request: r, name: name,
                                 safetyCode: JoinRequest.safetyCode(keeperSignPub: identity.signPub, memberSignPub: r.signPub))
        }
    }

    func admit(_ candidate: JoinCandidate, invite: Invite, personID: UUID?) async {
        await run {
            guard let link, var manifest = manifest() else { return }
            let relay = try client(link)
            let member = ManifestMember(memberID: MemberID.of(signPub: candidate.request.signPub),
                                        signPub: candidate.request.signPub, agreePub: candidate.request.agreePub,
                                        role: invite.role, scopes: invite.scopes)
            manifest.members.removeAll { $0.memberID == member.memberID }
            manifest.members.append(member)
            try await writeManifest(manifest, relay: relay, link: link)
            for scope in invite.scopes {
                let epoch = manifest.epoch(scope)
                guard let key = ScopeKeyring.key(scope, epoch: epoch) else { continue }
                let grant = try ScopeGrant.make(key: key, familyID: link.familyID, scope: scope, epoch: epoch, to: member,
                                                keeper: identity.signing)
                try await relay.putGrant(grant, scope: scope, epoch: epoch, memberID: member.memberID)
            }
            store.apply(.member(MemberData(memberID: member.memberID, name: candidate.name, role: invite.role,
                                           scopes: invite.scopes, personID: personID)))
            try? await relay.closeInvite(invite.inviteID)
            try await publish(relay: relay, manifest: manifest)
        }
    }

    /// Removes a member: new manifest, new keys for every scope they held, and records re-sealed under them.
    /// Anything the member already downloaded stays on their phone (stated in the app).
    func remove(memberID: String) async {
        await run {
            guard let link, var manifest = manifest(), let removed = manifest.member(memberID), removed.role != .keeper else { return }
            let relay = try client(link)
            manifest.members.removeAll { $0.memberID == memberID }
            for scope in removed.scopes {
                manifest.epochs[scope.rawValue] = manifest.epoch(scope) + 1
                try ScopeKeyring.store(SymmetricKey(size: .bits256), scope: scope, epoch: manifest.epoch(scope))
            }
            try await writeManifest(manifest, relay: relay, link: link)
            try await grantAll(scopes: removed.scopes, manifest: manifest, relay: relay)
            // Force every record in those scopes to be sealed again under the new epoch.
            for record in syncRecords() where removed.scopes.contains(record.scope) { record.payloadHash = "" }
            store.delete(type: .member, recordID: "member-\(memberID)")
            try await publish(relay: relay, manifest: manifest)
        }
    }

    private func grantAll(scopes: [Scope], manifest: Manifest, relay: RelayClient) async throws {
        for member in manifest.members where member.role != .keeper {
            for scope in member.scopes where scopes.contains(scope) {
                let epoch = manifest.epoch(scope)
                guard let key = ScopeKeyring.key(scope, epoch: epoch) else { continue }
                let grant = try ScopeGrant.make(key: key, familyID: manifest.familyID, scope: scope, epoch: epoch, to: member,
                                                keeper: identity.signing)
                try await relay.putGrant(grant, scope: scope, epoch: epoch, memberID: member.memberID)
            }
        }
    }

    private func writeManifest(_ next: Manifest, relay: RelayClient, link: FamilyLink, signer: P256.Signing.PrivateKey? = nil) async throws {
        var chain = chain(link)
        guard let last = chain.last else { throw WireError.brokenChain }
        var m = next
        m.version = link.manifestVersion + 1
        m.prevHash = last.body.sha256.hex
        let signed = try SignedObject.make(m, signer: signer ?? identity.signing)
        try await relay.putManifest(signed, version: m.version)
        chain.append(signed)
        link.chainData = try WireJSON.encode(chain)
        link.manifestVersion = m.version
        try store.context.save()
    }

    // MARK: Keeper: publish records

    private func syncRecords() -> [SyncRecord] { (try? store.context.fetch(FetchDescriptor<SyncRecord>())) ?? [] }

    private var headSeqs: [String: Int] {
        get { (UserDefaults.standard.dictionary(forKey: "headSeqs") as? [String: Int]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "headSeqs") }
    }

    func publishNow() async {
        await run {
            guard let link, link.role == .keeper, let manifest = manifest() else { return }
            try await publish(relay: try client(link), manifest: manifest)
        }
    }

    private func publish(relay: RelayClient, manifest: Manifest) async throws {
        let policy = store.policy
        let familyID = manifest.familyID
        var existing = Dictionary(syncRecords().map { ($0.recordID, $0) }, uniquingKeysWith: { a, b in a.rev >= b.rev ? a : b })
        var touched = Set<Scope>()
        var current = Set<String>()

        for var payload in store.allPayloads() {
            let scope = policy.scope(for: payload)
            let recordID = payload.recordID
            current.insert(recordID)
            payload = try await attachBlobs(payload, relay: relay)
            let hash = try WireJSON.encode(payload).sha256.hex
            let prior = existing[recordID]
            if let prior, prior.scope == scope, prior.payloadHash == hash { continue }
            var rev = (prior?.rev ?? 0) + 1
            if let prior, prior.scope != scope {
                // Rescoping is a deletion in the old scope plus a new record (protocol 1.1, item 11).
                try await putRecord(.deletion(type: payload.type, recordID: recordID), scope: prior.scope, rev: rev,
                                    manifest: manifest, relay: relay)
                prior.payloadHash = "deleted"
                prior.rev = rev
                touched.insert(prior.scope)
                rev += 1
            }
            try await putRecord(payload, scope: scope, rev: rev, manifest: manifest, relay: relay)
            if let prior, prior.scope == scope {
                prior.rev = rev
                prior.payloadHash = hash
            } else {
                let r = SyncRecord(recordID: recordID, scope: scope, rev: rev, payloadHash: hash)
                store.context.insert(r)
                existing[recordID] = r
            }
            touched.insert(scope)
        }

        // Records deleted on this phone become deletions on the relay.
        for record in syncRecords() where !current.contains(record.recordID) && record.payloadHash != "deleted" {
            record.rev += 1
            try await putRecord(.deletion(type: deletionType(record) ?? .person, recordID: record.recordID), scope: record.scope,
                                rev: record.rev, manifest: manifest, relay: relay)
            record.payloadHash = "deleted"
            touched.insert(record.scope)
        }
        try store.context.save()

        // Signed heads for every scope that changed, so relatives can tell if anything is missing.
        var seqs = headSeqs
        for scope in touched {
            let revs = Dictionary(syncRecords().filter { $0.scope == scope }.map { ($0.recordID, $0.rev) },
                                  uniquingKeysWith: { max($0, $1) })
            let epoch = manifest.epoch(scope)
            guard let key = ScopeKeyring.key(scope, epoch: epoch) else { continue }
            if seqs[scope.rawValue] == nil, let current = try await relay.head(scope),
               let h = try? WireJSON.decode(ScopeHead.self, current.body) {
                seqs[scope.rawValue] = h.seq
            }
            let seq = (seqs[scope.rawValue] ?? 0) + 1
            let head = try ScopeHead.make(revs: revs, familyID: familyID, scope: scope, seq: seq, epoch: epoch, key: key,
                                          keeper: identity.signing)
            try await relay.putHead(head, scope: scope, seq: seq)
            seqs[scope.rawValue] = seq
        }
        headSeqs = seqs
    }

    /// The type of a deleted record, remembered from its type prefix in the type map.
    private func deletionType(_ record: SyncRecord) -> RecordType? {
        (UserDefaults.standard.dictionary(forKey: "recordTypes") as? [String: String])?[record.recordID].flatMap(RecordType.init)
    }

    private func putRecord(_ payload: RecordPayload, scope: Scope, rev: Int, manifest: Manifest, relay: RelayClient) async throws {
        let epoch = manifest.epoch(scope)
        guard let key = ScopeKeyring.key(scope, epoch: epoch) else { throw WireError.notForMe }
        let object = try RecordEnvelope.seal(payload, familyID: manifest.familyID, scope: scope, epoch: epoch, rev: rev,
                                             key: key, keeper: identity.signing)
        try await relay.putRecord(object, scope: scope, recordID: payload.recordID, rev: rev)
        var types = (UserDefaults.standard.dictionary(forKey: "recordTypes") as? [String: String]) ?? [:]
        types[payload.recordID] = payload.type.rawValue
        UserDefaults.standard.set(types, forKey: "recordTypes")
    }

    /// Uploads a photo or recording once and adds its blob reference to the payload.
    private func attachBlobs(_ payload: RecordPayload, relay: RelayClient) async throws -> RecordPayload {
        switch payload {
        case .photo(var d):
            d.blob = try await blobRef(for: d.attachmentID, relay: relay)
            return .photo(d)
        case .story(var d):
            if let a = d.audioID { d.audioBlob = try await blobRef(for: a, relay: relay) }
            return .story(d)
        case .document(var d):
            d.blob = try await blobRef(for: d.attachmentID, relay: relay)
            return .document(d)
        default:
            return payload
        }
    }

    private func blobRef(for attachmentID: UUID, relay: RelayClient) async throws -> BlobRef? {
        if let s = try? store.context.fetch(FetchDescriptor<SyncedBlob>(predicate: #Predicate { $0.attachmentID == attachmentID })).first {
            return s.ref
        }
        guard let data = try? AttachmentStore.shared.load(attachmentID) else { return nil }
        let (ref, sealed) = try BlobRef.seal(data)
        try await relay.putBlob(sealed, id: ref.blobID)
        store.context.insert(SyncedBlob(attachmentID: attachmentID, ref: ref))
        return ref
    }

    // MARK: Keeper: inbox

    func refreshInbox() async {
        await run {
            guard let link, link.role == .keeper, let manifest = manifest() else { return }
            let relay = try client(link)
            let known = Set(((try? store.context.fetch(FetchDescriptor<SuggestionItem>())) ?? []).map(\.suggestionID))
            let names = Dictionary(store.members().map { ($0.memberID, $0.name) }, uniquingKeysWith: { a, _ in a })
            for item in try await relay.inbox() where !known.contains(item.id) {
                guard let s = try? Suggestion.open(item.sealed, suggestionID: item.id, manifest: manifest, me: identity) else {
                    try? await relay.deleteSuggestion(item.id)
                    continue
                }
                store.context.insert(SuggestionItem(suggestionID: s.suggestionID, isIncoming: true, authorMemberID: s.author,
                                                    authorName: names[s.author] ?? "A relative", payload: s.payload,
                                                    note: s.note, createdAt: s.createdAt))
            }
            try store.context.save()
        }
    }

    /// Approves a suggestion, optionally as edited by the keeper, then publishes it.
    func approve(_ item: SuggestionItem, payload edited: RecordPayload? = nil) async {
        await run {
            guard let link, let manifest = manifest(), var payload = edited ?? item.payload else { return }
            let relay = try client(link)
            payload = try await importBlobs(payload, relay: relay)
            payload = Self.withSource(payload, name: item.authorName)
            store.apply(payload)
            item.status = .approved
            try? await relay.deleteSuggestion(item.suggestionID)
            try await publish(relay: relay, manifest: manifest)
        }
    }

    func decline(_ item: SuggestionItem) async {
        await run {
            guard let link else { return }
            item.status = .declined
            try? await client(link).deleteSuggestion(item.suggestionID)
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

    /// Downloads blobs referenced by a payload and seals them into this phone's attachment store.
    private func importBlobs(_ payload: RecordPayload, relay: RelayClient) async throws -> RecordPayload {
        switch payload {
        case .photo(var d):
            if let ref = d.blob { try await importBlob(ref, as: d.attachmentID, relay: relay); d.blob = nil }
            return .photo(d)
        case .story(var d):
            if let ref = d.audioBlob, let a = d.audioID { try await importBlob(ref, as: a, relay: relay); d.audioBlob = nil }
            return .story(d)
        case .document(var d):
            if let ref = d.blob { try await importBlob(ref, as: d.attachmentID, relay: relay); d.blob = nil }
            return .document(d)
        default:
            return payload
        }
    }

    private func importBlob(_ ref: BlobRef, as attachmentID: UUID, relay: RelayClient) async throws {
        guard !AttachmentStore.shared.exists(attachmentID) else { return }
        let data = try ref.open(try await relay.blob(ref.blobID))
        _ = try AttachmentStore.shared.save(data, id: attachmentID)
        if (try? store.context.fetch(FetchDescriptor<SyncedBlob>(predicate: #Predicate { $0.attachmentID == attachmentID })).first) == nil {
            store.context.insert(SyncedBlob(attachmentID: attachmentID, ref: ref))
        }
    }

    // MARK: Relative: join and pull

    /// Sends the join request; the keeper's phone must then add this person.
    func requestJoin(_ invite: Invite, name: String) async {
        await run {
            let relay = try RelayClient.make(familyID: invite.familyID, identity: identity)
            try await relay.postJoin(try JoinRequest.make(invite: invite, me: identity, name: name), inviteID: invite.inviteID)
            if let old = link { store.context.delete(old) }
            let link = FamilyLink(familyID: invite.familyID, pin: invite.pin, role: invite.role, scopes: invite.scopes)
            store.context.insert(link)
            try store.context.save()
        }
    }

    func safetyCode() -> String? {
        guard let link, let first = chain(link).first,
              let m = try? WireJSON.decode(Manifest.self, first.body), let keeper = m.member(first.by) else { return nil }
        return JoinRequest.safetyCode(keeperSignPub: keeper.signPub, memberSignPub: identity.signPub)
    }

    enum PullResult { case waiting, updated, removed }

    @discardableResult
    func pull() async -> PullResult {
        var result = PullResult.waiting
        await run {
            guard let link, link.role != .keeper else { return }
            let relay = try client(link)
            let fresh = try await relay.chain()
            guard fresh.count >= chain(link).count else { throw WireError.rollback }
            let manifest = try ManifestChain.verify(fresh, familyID: link.familyID, pin: link.pin)
            link.chainData = try WireJSON.encode(fresh)
            link.manifestVersion = manifest.version
            guard let me = manifest.member(identity.memberID) else {
                // Not added yet, or removed by the keeper.
                if UserDefaults.standard.bool(forKey: "wasMember") { result = .removed }
                return
            }
            UserDefaults.standard.set(true, forKey: "wasMember")
            link.role = me.role
            link.scopes = me.scopes
            for grant in try await relay.myGrants() {
                if let opened = try? ScopeGrant.open(grant, manifest: manifest, me: identity) {
                    try ScopeKeyring.store(opened.2, scope: opened.0, epoch: opened.1)
                }
            }
            let known = Dictionary(syncRecords().map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            var problems = 0
            for scope in me.scopes where scope != .private {
                var revs: [String: Int] = [:]
                var payloads: [RecordPayload] = []
                for object in try await relay.records(scope) {
                    guard let opened = try? RecordEnvelope.open(object, manifest: manifest, keys: { s, e in
                        ScopeKeyring.key(s, epoch: e)
                    }), opened.0.scope == scope else { problems += 1; continue }
                    let (env, payload) = opened
                    revs[env.recordID] = env.rev
                    let key = "\(scope.rawValue)/\(env.recordID)"
                    if let prior = known[key], prior.rev > env.rev { problems += 1; continue }
                    if let prior = known[key], prior.rev == env.rev { continue }
                    if let prior = known[key] { prior.rev = env.rev } else {
                        store.context.insert(SyncRecord(recordID: env.recordID, scope: scope, rev: env.rev, payloadHash: ""))
                    }
                    payloads.append(payload)
                }
                for p in payloads.sorted(by: { Self.applyOrder($0) < Self.applyOrder($1) }) {
                    store.apply(try await importBlobs(p, relay: relay))
                }
                if let headObject = try await relay.head(scope) {
                    let (head, contents) = try ScopeHead.open(headObject, manifest: manifest) { s, e in ScopeKeyring.key(s, epoch: e) }
                    var seqs = headSeqs
                    if head.seq < (seqs[scope.rawValue] ?? 0) || contents.digest != ScopeHead.digest(revs) { problems += 1 }
                    seqs[scope.rawValue] = max(head.seq, seqs[scope.rawValue] ?? 0)
                    headSeqs = seqs
                }
            }
            try store.context.save()
            result = .updated
            if problems > 0 { throw SyncProblem.incomplete }
        }
        if result == .removed { leaveFamily() }
        return result
    }

    enum SyncProblem: LocalizedError {
        case incomplete
        var errorDescription: String? { "Some family records couldn't be checked, so they weren't shown. Try again later." }
    }

    private static func applyOrder(_ p: RecordPayload) -> Int {
        switch p.type {
        case .settings: return 0
        case .person: return 1
        case .member: return 2
        default: return p.isDeletion ? 4 : 3
        }
    }

    // MARK: Relative: suggest

    func suggest(_ payload: RecordPayload, note: String) async {
        await run {
            guard let link, link.role == .contributor, let manifest = manifest(), let keeper = manifest.keepers.first else {
                throw WireError.notKeeper
            }
            let relay = try client(link)
            let wire = try await attachBlobs(payload, relay: relay)
            let id = Data.random(16).hex
            let s = Suggestion(familyID: link.familyID, suggestionID: id, recipients: [keeper.memberID],
                               author: identity.memberID, payload: wire, note: note, createdAt: .now)
            try await relay.postSuggestion(try Suggestion.seal(s, author: identity.signing, to: keeper), id: id)
            let item = SuggestionItem(suggestionID: id, isIncoming: false, authorMemberID: identity.memberID,
                                      authorName: "You", payload: payload, note: note)
            item.status = .sent
            store.context.insert(item)
        }
    }

    /// Erases the shared copy and keys from this phone.
    func leaveFamily() {
        store.eraseSharedCopy()
        ScopeKeyring.eraseAll()
        UserDefaults.standard.removeObject(forKey: "headSeqs")
        UserDefaults.standard.removeObject(forKey: "recordTypes")
        UserDefaults.standard.removeObject(forKey: "wasMember")
    }

    /// Learns the relay's current revs (from routing fields) so new writes continue the sequence.
    private func adoptRelayRevs(relay: RelayClient) async throws {
        var mine = Dictionary(syncRecords().map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for scope in Scope.allCases {
            for object in try await relay.records(scope) {
                guard let env = try? WireJSON.decode(RecordEnvelope.self, object.body) else { continue }
                let key = "\(scope.rawValue)/\(env.recordID)"
                if let r = mine[key] { r.rev = max(r.rev, env.rev); r.payloadHash = "" } else {
                    let r = SyncRecord(recordID: env.recordID, scope: scope, rev: env.rev, payloadHash: "")
                    store.context.insert(r)
                    mine[key] = r
                }
            }
        }
        try store.context.save()
    }

    // MARK: Keeper: recovery on a new phone

    /// After restoring the backup on a new phone, the recovery key signs a manifest that replaces the old keeper
    /// device, and every scope gets a new key (protocol 1.1, item 9).
    func reclaimKeeper() async {
        await run {
            guard let link, link.role == .keeper, let vault, var manifest = manifest() else { return }
            var relay = try client(link)
            let fresh = try await relay.chain()
            manifest = try ManifestChain.verify(fresh, familyID: link.familyID, pin: link.pin)
            link.chainData = try WireJSON.encode(fresh)
            link.manifestVersion = manifest.version
            guard manifest.member(identity.memberID) == nil else { return }
            manifest.members.removeAll { $0.role == .keeper }
            manifest.members.append(ManifestMember(memberID: identity.memberID, signPub: identity.signPub,
                                                   agreePub: identity.agreePub, role: .keeper, scopes: Scope.allCases))
            for scope in Scope.allCases {
                manifest.epochs[scope.rawValue] = manifest.epoch(scope) + 1
                try ScopeKeyring.store(SymmetricKey(size: .bits256), scope: scope, epoch: manifest.epoch(scope))
            }
            relay.signer = vault.recoverySigningKey
            try await writeManifest(manifest, relay: relay, link: link, signer: vault.recoverySigningKey)
            relay.signer = nil
            try await grantAll(scopes: Scope.allCases, manifest: manifest, relay: relay)
            try await adoptRelayRevs(relay: relay)
            try await publish(relay: relay, manifest: manifest)
        }
    }
}
