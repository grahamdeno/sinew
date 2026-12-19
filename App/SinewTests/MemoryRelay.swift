import CryptoKit
import Foundation
@testable import Sinew

/// An in-memory relay that follows relay/src/room.ts closely enough to test sharing end to end (CR-30).
/// One `MemoryRelayServer` per family; each phone talks to it through its own `MemoryRelay` connection.
final class MemoryRelayServer {
    var chain: [SignedObject] = []
    var records: [String: [String: (rev: Int, object: SignedObject)]] = [:]   // scope -> recordID
    var heads: [String: (seq: Int, object: SignedObject)] = [:]
    var grants: [String: SignedObject] = [:]   // "member/scope/epoch"
    var blobs: [String: Data] = [:]
    var inbox: [String: HPKESeal.Sealed] = [:]
    var joins: [String: [JoinRequest]] = [:]
    var closedInvites = Set<String>()
    /// Remote invitations: request bytes by invite, and answers and reveals by "invite/n" (change 40).
    var rawJoins: [String: [Data]] = [:]
    var keeperNonces: [String: Data] = [:]
    var reveals: [String: Data] = [:]
    /// Fault injection: return true to store the write and then fail as if the reply were lost.
    var loseReply: (String) -> Bool = { _ in false }
    /// Fault injection: return true to fail before storing anything.
    var failBefore: (String) -> Bool = { _ in false }
    var requests: [String] = []

    var manifest: Manifest? { chain.last.flatMap { try? WireJSON.decode(Manifest.self, $0.body) } }

    func no(_ code: Int, _ message: String = "") -> RelayError { .http(code, message) }
}

struct MemoryRelay: RelayAPI {
    let server: MemoryRelayServer
    let identity: DeviceIdentity

    private func who(_ signer: P256.Signing.PrivateKey? = nil) throws -> (id: String, role: Role?, scopes: [Scope], manifest: Manifest) {
        guard let m = server.manifest else { throw server.no(404) }
        let id = MemberID.of(signPub: (signer?.publicKey.x963Representation) ?? identity.signPub)
        if let member = m.member(id) { return (id, member.role, member.scopes, m) }
        if id == m.recoveryID { return (id, nil, [], m) }
        throw server.no(403)
    }

    private func gate(_ name: String) throws {
        server.requests.append(name)
        if server.failBefore(name) { throw RelayError.offline }
    }
    private func after(_ name: String) throws { if server.loseReply(name) { throw RelayError.offline } }

    private func canRead(_ scope: Scope) throws -> Manifest {
        let w = try who()
        guard w.manifest.isLive(scope), w.role == .keeper || (w.scopes.contains(scope) && scope != .private) else { throw server.no(403) }
        return w.manifest
    }

    func chain() async throws -> [SignedObject] {
        try gate("chain")
        guard !server.chain.isEmpty else { throw server.no(404) }
        return server.chain
    }

    func putManifest(_ o: SignedObject, version: Int, requestSigner: P256.Signing.PrivateKey?) async throws {
        try gate("manifest")
        let next = try WireJSON.decode(Manifest.self, o.body)
        guard next.version == version else { throw server.no(400) }
        do { try ManifestRules.checkShape(next) } catch { throw server.no(400) }
        if version == 1 {
            guard server.chain.isEmpty else { throw server.no(409) }
            do { try ManifestRules.checkFirst(next) } catch { throw server.no(400) }
            guard let founder = next.member(o.by), founder.role == .keeper,
                  (try? o.verified(Manifest.self, signPub: founder.signPub)) != nil else { throw server.no(403) }
        } else {
            guard let cur = server.manifest, let last = server.chain.last else { throw server.no(404) }
            guard version == cur.version + 1, next.prevHash == last.body.sha256.hex else { throw server.no(409) }
            let byRecovery: Bool
            if let k = cur.member(o.by), k.role == .keeper, (try? o.verified(Manifest.self, signPub: k.signPub)) != nil {
                byRecovery = false
            } else if o.by == cur.recoveryID, (try? o.verified(Manifest.self, signPub: cur.recoveryPub)) != nil {
                byRecovery = true
            } else { throw server.no(403) }
            guard (requestSigner != nil) == byRecovery else { throw server.no(403) }
            do { try ManifestRules.checkStep(from: cur, to: next, byRecovery: byRecovery) } catch { throw server.no(400) }
            // Grants for scopes a member no longer holds go; a retired line is emptied.
            server.grants = server.grants.filter { k, _ in
                let parts = k.split(separator: "/").map(String.init)
                guard let m = next.member(parts[0]), let s = Scope(rawValue: parts[1]) else { return false }
                return m.scopes.contains(s)
            }
            for s in next.retired where !cur.retired.contains(s) { server.records[s] = nil; server.heads[s] = nil }
        }
        server.chain.append(o)
        try after("manifest")
    }

    func putGrant(_ o: SignedObject, scope: Scope, epoch: Int, memberID: String) async throws {
        try gate("grant")
        let w = try who()
        guard w.role == .keeper else { throw server.no(403) }
        guard w.manifest.isLive(scope) else { throw server.no(400) }
        guard w.manifest.epoch(scope) == epoch else { throw server.no(409) }
        server.grants["\(memberID)/\(scope.rawValue)/\(epoch)"] = o
        try after("grant")
    }

    func myGrants() async throws -> [SignedObject] {
        try gate("grants")
        let w = try who()
        return server.grants.filter { k, _ in
            let parts = k.split(separator: "/").map(String.init)
            return parts[0] == w.id && Scope(rawValue: parts[1]).map { w.manifest.isLive($0) && w.scopes.contains($0) } == true
        }.map(\.value)
    }

    func records(_ scope: Scope) async throws -> [SignedObject] {
        try gate("records")
        _ = try canRead(scope)
        return (server.records[scope.rawValue] ?? [:]).values.map(\.object)
    }

    func revs(_ scope: Scope) async throws -> [String: Int] {
        try gate("revs")
        guard try who().role == .keeper else { throw server.no(403) }
        return (server.records[scope.rawValue] ?? [:]).mapValues(\.rev)
    }

    func putRecords(_ items: [RecordBatchItem], scope: Scope) async throws {
        try gate("batch")
        let w = try who()
        guard w.role == .keeper else { throw server.no(403) }
        guard w.manifest.isLive(scope), items.count <= 200 else { throw server.no(400) }
        let keeper = w.manifest.keepers[0]
        var stored = server.records[scope.rawValue] ?? [:]
        for it in items {
            guard let env = try? it.object.verified(RecordEnvelope.self, signPub: keeper.signPub),
                  env.scope == scope, env.recordID == it.recordID, env.rev == it.rev else { throw server.no(400) }
            guard env.epoch == w.manifest.epoch(scope) else { throw server.no(409) }
            guard it.rev > (stored[it.recordID]?.rev ?? 0) else { throw server.no(409) }
        }
        for it in items { stored[it.recordID] = (it.rev, it.object) }
        server.records[scope.rawValue] = stored
        try after("batch")
    }

    func head(_ scope: Scope) async throws -> SignedObject? {
        try gate("head")
        _ = try canRead(scope)
        return server.heads[scope.rawValue]?.object
    }

    func putHead(_ o: SignedObject, scope: Scope, seq: Int) async throws {
        try gate("putHead")
        let w = try who()
        guard w.role == .keeper, w.manifest.isLive(scope) else { throw server.no(403) }
        guard let h = try? o.verified(ScopeHead.self, signPub: w.manifest.keepers[0].signPub), h.seq == seq, h.scope == scope
        else { throw server.no(400) }
        guard h.epoch == w.manifest.epoch(scope) else { throw server.no(409) }
        guard seq > (server.heads[scope.rawValue]?.seq ?? 0) else { throw server.no(409) }
        server.heads[scope.rawValue] = (seq, o)
        try after("putHead")
    }

    func putBlob(_ sealed: Data, id: String) async throws {
        try gate("putBlob")
        let w = try who()
        guard w.role == .keeper || w.role == .contributor, sealed.sha256.hex == id else { throw server.no(400) }
        server.blobs[id] = sealed
    }

    func blob(_ id: String) async throws -> Data {
        try gate("blob")
        _ = try who()
        guard let d = server.blobs[id] else { throw server.no(404) }
        return d
    }

    func postSuggestion(_ sealed: HPKESeal.Sealed, id: String) async throws {
        try gate("suggest")
        let w = try who()
        guard w.role == .contributor || w.role == .keeper else { throw server.no(403) }
        guard server.inbox[id] == nil else { throw server.no(409) }
        server.inbox[id] = sealed
    }

    func inbox() async throws -> [InboxItem] {
        try gate("inbox")
        guard try who().role == .keeper else { throw server.no(403) }
        return server.inbox.map { InboxItem(id: $0.key, sealed: $0.value) }.sorted { $0.id < $1.id }
    }

    func deleteSuggestion(_ id: String) async throws {
        try gate("deleteSuggestion")
        guard try who().role == .keeper else { throw server.no(403) }
        server.inbox[id] = nil
    }

    func postJoin(_ j: JoinRequest, inviteID: String) async throws {
        try gate("join")
        guard !server.chain.isEmpty else { throw server.no(404) }
        guard !server.closedInvites.contains(inviteID) else { throw server.no(410) }
        guard (server.joins[inviteID]?.count ?? 0) < 5 else { throw server.no(429) }
        server.joins[inviteID, default: []].append(j)
    }

    func joins(_ inviteID: String) async throws -> [JoinRequest] {
        try gate("joins")
        guard try who().role == .keeper else { throw server.no(403) }
        return server.joins[inviteID] ?? []
    }

    func closeInvite(_ inviteID: String) async throws {
        try gate("closeInvite")
        guard try who().role == .keeper else { throw server.no(403) }
        server.joins[inviteID] = nil
        server.rawJoins[inviteID] = nil
        server.closedInvites.insert(inviteID)
    }

    func postRemoteJoin(_ body: Data, inviteID: String) async throws {
        try gate("remoteJoin")
        guard !server.chain.isEmpty else { throw server.no(404) }
        guard !server.closedInvites.contains(inviteID) else { throw server.no(410) }
        let count = server.rawJoins[inviteID]?.count ?? 0
        guard count < 5, !(count >= 3 && (try? WireJSON.decode(JoinRequest.self, body))?.commit != nil) else { throw server.no(429) }
        server.rawJoins[inviteID, default: []].append(body)
        if let j = try? WireJSON.decode(JoinRequest.self, body) { server.joins[inviteID, default: []].append(j) }
    }

    func rawJoins(_ inviteID: String) async throws -> [NumberedJoin] {
        try gate("rawJoins")
        guard try who().role == .keeper else { throw server.no(403) }
        return (server.rawJoins[inviteID] ?? []).enumerated().map { NumberedJoin(n: $0.offset + 1, body: String(decoding: $0.element, as: UTF8.self)) }
    }

    private func open(_ inviteID: String, _ n: Int) throws {
        guard !server.closedInvites.contains(inviteID) else { throw server.no(410) }
        guard (1...(server.rawJoins[inviteID]?.count ?? 0)).contains(n) else { throw server.no(404) }
    }

    func putKeeperNonce(_ body: Data, inviteID: String, n: Int) async throws {
        try gate("putKeeperNonce")
        guard try who().role == .keeper else { throw server.no(403) }
        try open(inviteID, n)
        let k = "\(inviteID)/\(n)"
        if let existing = server.keeperNonces[k] { if existing == body { return }; throw server.no(409) }
        server.keeperNonces[k] = body
        try after("putKeeperNonce")
    }

    func keeperNonce(inviteID: String, n: Int) async throws -> Data? {
        try gate("keeperNonce")
        guard !server.chain.isEmpty else { throw server.no(404) }
        guard !server.closedInvites.contains(inviteID) else { throw server.no(410) }
        return server.keeperNonces["\(inviteID)/\(n)"]
    }

    func putReveal(_ body: Data, inviteID: String, n: Int) async throws {
        try gate("putReveal")
        try open(inviteID, n)
        let k = "\(inviteID)/\(n)"
        guard server.keeperNonces[k] != nil else { throw server.no(409) }
        if let existing = server.reveals[k] { if existing == body { return }; throw server.no(409) }
        server.reveals[k] = body
    }

    func reveal(inviteID: String, n: Int) async throws -> Data? {
        try gate("reveal")
        guard try who().role == .keeper else { throw server.no(403) }
        try open(inviteID, n)
        return server.reveals["\(inviteID)/\(n)"]
    }

    func deleteFamily() async throws {
        try gate("deleteFamily")
        guard try who().role == .keeper else { throw server.no(403) }
        server.chain = []; server.records = [:]; server.heads = [:]; server.grants = [:]; server.blobs = [:]; server.inbox = [:]
    }
}
