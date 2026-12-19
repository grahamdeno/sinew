import CryptoKit
import Foundation

/// Scopes are the unit of access, each with its own key per epoch: `core`, `private`, or one family line
/// (protocol 1.2, item 1). Anything not matching the pattern fails to decode.
struct Scope: RawRepresentable, Hashable, Codable, Comparable, Sendable {
    let rawValue: String
    init?(rawValue: String) {
        guard rawValue == "private" || Side.isValid(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    init(side: Side) { rawValue = side.rawValue }
    private init(unchecked: String) { rawValue = unchecked }

    static let core = Scope(unchecked: "core")
    static let `private` = Scope(unchecked: "private")
    static let sideA = Scope(unchecked: "sideA")
    static let sideB = Scope(unchecked: "sideB")
    /// The scopes every family starts with (protocol 1.2, item 1). Later lines are added as they are made.
    static let initial: [Scope] = [.core, .sideA, .sideB, .private]

    /// The family line this scope is, or nil for `core` and `private`.
    var line: Side? { self == .core || self == .private ? nil : Side(rawValue: rawValue) }

    static func < (a: Scope, b: Scope) -> Bool { (a.order, a.rawValue) < (b.order, b.rawValue) }
    private var order: Int { self == .core ? 0 : self == .private ? 2 : 1 }

    init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let v = Scope(rawValue: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad scope"))
        }
        self = v
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer(); try c.encode(rawValue)
    }
}

enum Role: String, Codable, CaseIterable, Identifiable {
    case keeper, contributor, viewer
    var id: String { rawValue }
    var label: String {
        switch self {
        case .keeper: return "Keeper"
        case .contributor: return "Can suggest"
        case .viewer: return "Can view"
        }
    }
}

enum WireError: Error, Equatable {
    case badSignature, unknownSigner, notKeeper, brokenChain, rollback, wrongFamily, malformed, badMAC, notForMe
}

/// Bytes plus a signature over exactly those bytes. Stored and sent as-is; never re-serialised.
struct SignedObject: Codable, Equatable {
    var body: Data
    var sig: Data
    var by: String

    static func make<T: Encodable>(_ value: T, signer: P256.Signing.PrivateKey) throws -> SignedObject {
        let body = try WireJSON.encode(value)
        let sig = try signer.signature(for: body).rawRepresentation
        return SignedObject(body: body, sig: sig, by: MemberID.of(signPub: signer.publicKey.x963Representation))
    }

    func verified<T: Decodable>(_ type: T.Type, signPub: Data) throws -> T {
        guard MemberID.of(signPub: signPub) == by, Signatures.verify(sig, over: body, signPub: signPub) else {
            throw WireError.badSignature
        }
        return try WireJSON.decode(type, body)
    }
}

// MARK: Manifest

struct ManifestMember: Codable, Equatable {
    var memberID: String
    var signPub: Data
    var agreePub: Data
    var role: Role
    var scopes: [Scope]
}

/// Membership only: IDs, keys, roles and scopes. No names (protocol 1.1, item 4). `retired` is always present
/// (protocol 1.2, item 1).
struct Manifest: Codable, Equatable {
    var familyID: String
    var version: Int
    var prevHash: String
    var members: [ManifestMember]
    var epochs: [String: Int]
    var recoveryPub: Data
    var retired: [String]

    func member(_ id: String) -> ManifestMember? { members.first { $0.memberID == id } }
    var keepers: [ManifestMember] { members.filter { $0.role == .keeper } }
    /// The scope's current epoch, or nil when the scope doesn't exist. There is no default (protocol 1.2, item 1).
    func epoch(_ scope: Scope) -> Int? { epochs[scope.rawValue] }
    /// A scope with an epoch that isn't retired.
    func isLive(_ scope: Scope) -> Bool { epochs[scope.rawValue] != nil && !retired.contains(scope.rawValue) }
    var liveScopes: [Scope] { epochs.keys.compactMap(Scope.init(rawValue:)).filter(isLive).sorted() }
    var liveLines: [Scope] { liveScopes.filter { $0.line != nil } }
    var recoveryID: String { MemberID.of(signPub: recoveryPub) }

    static let maxLiveLines = 12
    static let maxEpochs = 64

    /// The first manifest of a new family (protocol 1.2, item 1).
    static func first(familyID: String, keeper: ManifestMember, recoveryPub: Data) -> Manifest {
        Manifest(familyID: familyID, version: 1, prevHash: "", members: [keeper],
                 epochs: Dictionary(uniqueKeysWithValues: Scope.initial.map { ($0.rawValue, 1) }),
                 recoveryPub: recoveryPub, retired: [])
    }
}

/// The manifest rules both sides enforce (protocol 1.2, items 1, 5, 6, 7; 1.1 item 9). relay/src/room.ts
/// `checkShape` and `checkStep` are the same rules; keep them in step.
enum ManifestRules {
    static func checkShape(_ m: Manifest) throws {
        guard m.epochs.count <= Manifest.maxEpochs else { throw WireError.malformed }
        for (s, e) in m.epochs { guard Scope(rawValue: s) != nil, e >= 1 else { throw WireError.malformed } }
        for s in Scope.initial { guard m.epochs[s.rawValue] != nil else { throw WireError.malformed } }
        for s in m.retired {
            guard let scope = Scope(rawValue: s), scope.line != nil, m.epochs[s] != nil else { throw WireError.malformed }
        }
        guard m.liveLines.count <= Manifest.maxLiveLines else { throw WireError.malformed }
        guard m.keepers.count == 1 else { throw WireError.malformed }
        for member in m.members {
            for s in member.scopes {
                guard m.isLive(s) else { throw WireError.malformed }
                guard s != .private || member.role == .keeper else { throw WireError.malformed }
            }
            guard member.role == .keeper || member.scopes.contains(.core) else { throw WireError.malformed }
        }
    }

    static func checkFirst(_ m: Manifest) throws {
        guard m.version == 1, m.prevHash.isEmpty, m.retired.isEmpty, m.epochs.count == Scope.initial.count,
              Scope.initial.allSatisfy({ m.epochs[$0.rawValue] == 1 }) else { throw WireError.malformed }
    }

    static func checkStep(from cur: Manifest, to next: Manifest, byRecovery: Bool) throws {
        for (s, e) in cur.epochs {
            guard let n = next.epochs[s], n >= e else { throw WireError.rollback }
        }
        for s in cur.retired { guard next.retired.contains(s) else { throw WireError.rollback } }
        // Anyone who loses a scope (removed, or a line taken away) means a new key for that scope.
        for old in cur.members {
            let now = next.member(old.memberID)
            for s in old.scopes {
                let lost = now.map { !$0.scopes.contains(s) } ?? true
                let retiring = next.retired.contains(s.rawValue) && !cur.retired.contains(s.rawValue)
                if lost && !retiring && next.epochs[s.rawValue] == cur.epochs[s.rawValue] { throw WireError.malformed }
            }
        }
        if byRecovery {
            func others(_ m: Manifest) -> [ManifestMember] { m.members.filter { $0.role != .keeper }.sorted { $0.memberID < $1.memberID } }
            guard others(cur) == others(next), next.recoveryPub == cur.recoveryPub else { throw WireError.malformed }
            for (s, e) in cur.epochs where !cur.retired.contains(s) {
                guard let n = next.epochs[s], n > e else { throw WireError.malformed }
            }
        }
    }
}

/// Verifies a manifest chain from a pinned keeper key hash (protocol 1.1, item 1), applying the 1.2 rules to every
/// version and every step.
enum ManifestChain {
    /// - Parameters:
    ///   - pin: SHA-256 hex of the founding keeper's signing key, from the invite QR or this device.
    ///   - chain: every manifest version from 1, in order, as stored.
    static func verify(_ chain: [SignedObject], familyID: String, pin: String) throws -> Manifest {
        var previous: (Manifest, SignedObject)?
        for object in chain {
            let unverified = try WireJSON.decode(Manifest.self, object.body)
            guard unverified.familyID == familyID else { throw WireError.wrongFamily }
            if let (prev, prevObject) = previous {
                guard unverified.version == prev.version + 1, unverified.prevHash == prevObject.body.sha256.hex else {
                    throw WireError.brokenChain
                }
                let manifest: Manifest
                let byRecovery: Bool
                if let signer = prev.member(object.by), signer.role == .keeper {
                    manifest = try object.verified(Manifest.self, signPub: signer.signPub)
                    byRecovery = false
                } else if object.by == prev.recoveryID {
                    manifest = try object.verified(Manifest.self, signPub: prev.recoveryPub)
                    byRecovery = true
                } else {
                    throw WireError.unknownSigner
                }
                try ManifestRules.checkShape(manifest)
                try ManifestRules.checkStep(from: prev, to: manifest, byRecovery: byRecovery)
                previous = (manifest, object)
            } else {
                guard unverified.version == 1, unverified.prevHash.isEmpty,
                      let founder = unverified.member(object.by), founder.role == .keeper,
                      founder.signPub.sha256.hex == pin else { throw WireError.brokenChain }
                let manifest = try object.verified(Manifest.self, signPub: founder.signPub)
                try ManifestRules.checkShape(manifest)
                try ManifestRules.checkFirst(manifest)
                previous = (manifest, object)
            }
        }
        guard let last = previous?.0 else { throw WireError.malformed }
        return last
    }

    /// The keeper's signing key in a verified manifest: the safety code uses the current keeper on both phones (CR-22).
    static func keeperSignPub(_ manifest: Manifest) -> Data? { manifest.keepers.first?.signPub }
}

// MARK: Scope keys

struct ScopeGrant: Codable, Equatable {
    var familyID: String
    var scope: Scope
    var epoch: Int
    var memberID: String
    var sealed: HPKESeal.Sealed

    static func info(familyID: String, scope: Scope, epoch: Int, memberID: String) -> Data {
        Data("kin-grant-v1|\(familyID)|\(scope.rawValue)|\(epoch)|\(memberID)".utf8)
    }

    static func make(key: SymmetricKey, familyID: String, scope: Scope, epoch: Int, to member: ManifestMember,
                     keeper: P256.Signing.PrivateKey) throws -> SignedObject {
        let info = info(familyID: familyID, scope: scope, epoch: epoch, memberID: member.memberID)
        let sealed = try HPKESeal.seal(key.data, to: member.agreePub, info: info)
        let grant = ScopeGrant(familyID: familyID, scope: scope, epoch: epoch, memberID: member.memberID, sealed: sealed)
        return try SignedObject.make(grant, signer: keeper)
    }

    /// Checks the keeper's signature and that the grant is for this member, then opens the key.
    static func open(_ object: SignedObject, manifest: Manifest, me: DeviceIdentity) throws -> (Scope, Int, SymmetricKey) {
        guard let signer = manifest.member(object.by), signer.role == .keeper else { throw WireError.notKeeper }
        let grant = try object.verified(ScopeGrant.self, signPub: signer.signPub)
        guard grant.familyID == manifest.familyID else { throw WireError.wrongFamily }
        guard grant.memberID == me.memberID else { throw WireError.notForMe }
        guard manifest.isLive(grant.scope), let current = manifest.epoch(grant.scope), grant.epoch >= 1,
              grant.epoch <= current else { throw WireError.malformed }
        let raw = try HPKESeal.open(grant.sealed, with: me.agreement,
                                    info: info(familyID: grant.familyID, scope: grant.scope, epoch: grant.epoch,
                                               memberID: grant.memberID))
        guard raw.count == 32 else { throw WireError.malformed }
        return (grant.scope, grant.epoch, SymmetricKey(data: raw))
    }
}

// MARK: Records

/// A keeper-signed, encrypted record. The relay sees only the routing fields.
struct RecordEnvelope: Codable, Equatable {
    var familyID: String
    var scope: Scope
    var epoch: Int
    var recordID: String
    var rev: Int
    var ct: Data

    static func aad(familyID: String, scope: Scope, epoch: Int, recordID: String, rev: Int) -> Data {
        Data("kin-rec-v1|\(familyID)|\(scope.rawValue)|\(epoch)|\(recordID)|\(rev)".utf8)
    }

    static func seal(_ payload: RecordPayload, familyID: String, scope: Scope, epoch: Int, rev: Int,
                     key: SymmetricKey, keeper: P256.Signing.PrivateKey) throws -> SignedObject {
        let plain = try WireJSON.encode(payload)
        let aad = aad(familyID: familyID, scope: scope, epoch: epoch, recordID: payload.recordID, rev: rev)
        guard let ct = try AES.GCM.seal(plain, using: key, authenticating: aad).combined else { throw WireError.malformed }
        let env = RecordEnvelope(familyID: familyID, scope: scope, epoch: epoch, recordID: payload.recordID, rev: rev, ct: ct)
        return try SignedObject.make(env, signer: keeper)
    }

    static func open(_ object: SignedObject, manifest: Manifest, keys: (Scope, Int) -> SymmetricKey?) throws -> (RecordEnvelope, RecordPayload) {
        guard let signer = manifest.member(object.by), signer.role == .keeper else { throw WireError.notKeeper }
        let env = try object.verified(RecordEnvelope.self, signPub: signer.signPub)
        guard env.familyID == manifest.familyID else { throw WireError.wrongFamily }
        guard manifest.isLive(env.scope), let current = manifest.epoch(env.scope), env.epoch >= 1, env.epoch <= current
        else { throw WireError.malformed }
        guard let key = keys(env.scope, env.epoch) else { throw WireError.notForMe }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: env.ct), using: key,
                                     authenticating: aad(familyID: env.familyID, scope: env.scope, epoch: env.epoch,
                                                         recordID: env.recordID, rev: env.rev))
        let payload = try WireJSON.decode(RecordPayload.self, plain)
        guard payload.recordID == env.recordID else { throw WireError.malformed }
        // A line record names only the line it is sealed in (protocol 1.2, item 4).
        if case .line(let d) = payload, Scope(side: d.id) != env.scope { throw WireError.malformed }
        return (env, payload)
    }
}

/// A keeper-signed summary of one scope, so a relay can't hide or roll back records (protocol 1.1, item 5).
struct ScopeHead: Codable, Equatable {
    var familyID: String
    var scope: Scope
    var seq: Int
    var epoch: Int
    var ct: Data

    struct Contents: Codable, Equatable {
        var digest: String
        var count: Int
    }

    static func digest(_ revs: [String: Int]) -> String {
        let lines = revs.keys.sorted().map { "\($0):\(revs[$0]!)\n" }.joined()
        return Data(lines.utf8).sha256.hex
    }

    static func aad(familyID: String, scope: Scope, seq: Int, epoch: Int) -> Data {
        Data("kin-head-v1|\(familyID)|\(scope.rawValue)|\(seq)|\(epoch)".utf8)
    }

    static func make(revs: [String: Int], familyID: String, scope: Scope, seq: Int, epoch: Int, key: SymmetricKey,
                     keeper: P256.Signing.PrivateKey) throws -> SignedObject {
        let plain = try WireJSON.encode(Contents(digest: digest(revs), count: revs.count))
        guard let ct = try AES.GCM.seal(plain, using: key, authenticating: aad(familyID: familyID, scope: scope, seq: seq, epoch: epoch)).combined
        else { throw WireError.malformed }
        return try SignedObject.make(ScopeHead(familyID: familyID, scope: scope, seq: seq, epoch: epoch, ct: ct), signer: keeper)
    }

    static func open(_ object: SignedObject, manifest: Manifest, key: (Scope, Int) -> SymmetricKey?) throws -> (ScopeHead, Contents) {
        guard let signer = manifest.member(object.by), signer.role == .keeper else { throw WireError.notKeeper }
        let head = try object.verified(ScopeHead.self, signPub: signer.signPub)
        guard head.familyID == manifest.familyID else { throw WireError.wrongFamily }
        // A head's epoch must equal the manifest's epoch for that scope (protocol 1.2, item 2).
        guard manifest.isLive(head.scope), head.epoch == manifest.epoch(head.scope) else { throw WireError.malformed }
        guard let k = key(head.scope, head.epoch) else { throw WireError.notForMe }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: head.ct), using: k,
                                     authenticating: aad(familyID: head.familyID, scope: head.scope, seq: head.seq, epoch: head.epoch))
        return (head, try WireJSON.decode(Contents.self, plain))
    }
}

// MARK: Suggestions

/// What a contributor proposes. Signed by the author inside the seal, bound to the family, the ID and recipients.
struct Suggestion: Codable, Equatable {
    var familyID: String
    var suggestionID: String
    var recipients: [String]
    var author: String
    var payload: RecordPayload
    var note: String
    var createdAt: Date

    static func info(familyID: String, suggestionID: String) -> Data {
        Data("kin-sug-v1|\(familyID)|\(suggestionID)".utf8)
    }

    /// One sealed copy per keeper; build 1 has exactly one keeper.
    static func seal(_ suggestion: Suggestion, author: P256.Signing.PrivateKey, to keeper: ManifestMember) throws -> HPKESeal.Sealed {
        let signed = try WireJSON.encode(SignedObject.make(suggestion, signer: author))
        return try HPKESeal.seal(signed, to: keeper.agreePub,
                                 info: info(familyID: suggestion.familyID, suggestionID: suggestion.suggestionID))
    }

    static func open(_ sealed: HPKESeal.Sealed, suggestionID: String, manifest: Manifest, me: DeviceIdentity) throws -> Suggestion {
        let plain = try HPKESeal.open(sealed, with: me.agreement,
                                      info: info(familyID: manifest.familyID, suggestionID: suggestionID))
        let object = try WireJSON.decode(SignedObject.self, plain)
        guard let author = manifest.member(object.by), author.role != .viewer else { throw WireError.unknownSigner }
        let suggestion = try object.verified(Suggestion.self, signPub: author.signPub)
        guard suggestion.familyID == manifest.familyID, suggestion.suggestionID == suggestionID,
              suggestion.author == object.by, suggestion.recipients.contains(me.memberID) else { throw WireError.malformed }
        return suggestion
    }
}

// MARK: Invites and joins

/// What the keeper's invite QR code or link carries. `remote` marks an invitation sent as a link, which needs the
/// safety-code check (proposal 1.3 draft, change 40). It only changes what the relative's phone shows: the keeper's
/// phone keeps its own record of which invitations went out as links (K1), so removing it from a link gains nothing.
struct Invite: Equatable {
    var familyID: String
    var pin: String
    var secret: Data
    var role: Role
    var scopes: [Scope]
    var remote = false
    /// The inviter's first name, for the relative's screen only. Not signed, not sent to the relay, and ignored by
    /// older apps. A missing or unusable name is shown as "the person who invited you".
    var hostName: String?

    var inviteID: String { Data(secret.sha256.prefix(16)).hex }

    var url: URL {
        var c = URLComponents()
        c.scheme = "sinew"
        c.host = "join"
        var items = [
            URLQueryItem(name: "f", value: familyID),
            URLQueryItem(name: "p", value: pin),
            URLQueryItem(name: "s", value: secret.base64URL),
            URLQueryItem(name: "r", value: role.rawValue),
            URLQueryItem(name: "c", value: scopes.map(\.rawValue).joined(separator: ",")),
        ]
        if remote { items.append(URLQueryItem(name: "m", value: "1")) }
        if let hostName = Self.displayName(hostName ?? "") { items.append(URLQueryItem(name: "n", value: hostName)) }
        c.queryItems = items
        return c.url!
    }

    init(familyID: String, pin: String, secret: Data, role: Role, scopes: [Scope], remote: Bool = false, hostName: String? = nil) {
        self.familyID = familyID
        self.pin = pin
        self.secret = secret
        self.role = role
        self.scopes = scopes
        self.remote = remote
        self.hostName = hostName.flatMap(Self.displayName)
    }

    /// A name safe to show, for the inviter's name in a link and the name in a join request (Fable S1): letters,
    /// spaces, hyphens, apostrophes and full stops only, so no phone number or instruction can ride along; runs of
    /// spaces collapse; at most 30 characters. nil when nothing is left, so callers use their usual fallback.
    static let maxDisplayName = 30
    static func displayName(_ raw: String) -> String? {
        var allowed = CharacterSet.letters
        allowed.insert(charactersIn: " -'’.")
        let spaced = raw.unicodeScalars.map { (s: Unicode.Scalar) -> Unicode.Scalar in
            CharacterSet.whitespacesAndNewlines.contains(s) ? Unicode.Scalar(UInt8(32)) : s
        }
        let kept = spaced.filter { allowed.contains($0) }
        let cleaned = String(String.UnicodeScalarView(kept)).split(separator: " ").joined(separator: " ")
        let cut = String(cleaned.prefix(maxDisplayName)).trimmingCharacters(in: .whitespaces)
        return cut.contains { $0.isLetter } ? cut : nil
    }

    /// Finds an invitation link inside pasted text, such as a whole Messages message (proposal 1.3, Q4).
    init?(pasted text: String) {
        guard text.count <= 4000, let range = text.range(of: "sinew://join?") else { return nil }
        let rest = text[range.lowerBound...]
        let end = rest.firstIndex { $0.isWhitespace || $0 == "\"" || $0 == ">" || $0 == ")" } ?? rest.endIndex
        guard let url = URL(string: String(rest[..<end])) else { return nil }
        self.init(url: url)
    }

    init?(url: URL) {
        guard url.scheme == "sinew", url.host == "join",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let f = value("f"), f.count == 32, Data(hex: f) != nil,
              let p = value("p"), p.count == 64, Data(hex: p) != nil,
              let s = value("s").flatMap(Data.init(base64URL:)), s.count == 32,
              let role = value("r").flatMap(Role.init(rawValue:)), role != .keeper else { return nil }
        // An invalid scope refuses the whole invitation; nothing is silently dropped (protocol 1.2, item 7).
        let parts = (value("c") ?? "").split(separator: ",").map(String.init)
        let scopes = parts.compactMap { Scope(rawValue: $0) }
        guard scopes.count == parts.count, scopes.contains(.core), !scopes.contains(.private) else { return nil }
        self.init(familyID: f, pin: p, secret: s, role: role, scopes: scopes, remote: value("m") == "1",
                  hostName: value("n"))
    }
}

/// Posted by the relative's phone. The name is sealed with a key from the invite secret, so the relay never sees it.
struct JoinRequest: Codable, Equatable {
    var signPub: Data
    var agreePub: Data
    var sealedName: Data
    var mac: Data
    /// Remote invitations only: the commitment to this phone's keys and nonce (proposal 1.3, step 1). Left out of
    /// the JSON when absent, so in-person requests are byte for byte what they were.
    var commit: Data?

    static func nameKey(_ secret: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data("sinew".utf8),
                               info: Data("join-name-v1".utf8), outputByteCount: 32)
    }

    private static func macInput(_ signPub: Data, _ agreePub: Data, _ sealedName: Data, _ commit: Data?) -> Data {
        var d = Data(commit == nil ? "kin-join-v1".utf8 : "kin-join-v2".utf8)
        d.append(signPub)
        d.append(agreePub)
        d.append(sealedName)
        if let commit { d.append(commit) }
        return d
    }

    static func make(invite: Invite, me: DeviceIdentity, name: String, commit: Data? = nil) throws -> JoinRequest {
        guard let sealed = try AES.GCM.seal(Data(name.utf8), using: nameKey(invite.secret),
                                            authenticating: Data(invite.inviteID.utf8)).combined else { throw WireError.malformed }
        let mac = HMAC<SHA256>.authenticationCode(for: macInput(me.signPub, me.agreePub, sealed, commit),
                                                  using: SymmetricKey(data: invite.secret))
        return JoinRequest(signPub: me.signPub, agreePub: me.agreePub, sealedName: sealed, mac: Data(mac), commit: commit)
    }

    /// Checks the MAC and returns the relative's name.
    func open(secret: Data) throws -> String {
        guard HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Self.macInput(signPub, agreePub, sealedName, commit),
                                                     using: SymmetricKey(data: secret)) else { throw WireError.badMAC }
        let inviteID = Data(secret.sha256.prefix(16)).hex
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: sealedName), using: Self.nameKey(secret),
                                     authenticating: Data(inviteID.utf8))
        return String(decoding: plain, as: UTF8.self)
    }

    /// Six digits both phones show, from both signing keys.
    static func safetyCode(keeperSignPub: Data, memberSignPub: Data) -> String {
        var d = Data("kin-safety-v1".utf8)
        d.append(keeperSignPub)
        d.append(memberSignPub)
        let n = d.sha256.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
        return String(format: "%03d %03d", n / 1000, n % 1000)
    }
}

/// A blob on the relay: write-once, named by the hash of its ciphertext (protocol 1.1, item 6).
struct BlobRef: Codable, Equatable, Hashable {
    var blobID: String
    var fileKey: Data
    var size: Int

    static let context = Data("kin-blob-v1".utf8)

    static func seal(_ data: Data) throws -> (BlobRef, Data) {
        let key = SymmetricKey(size: .bits256)
        let sealed = try Sealer.seal(data, key: key, context: context)
        return (BlobRef(blobID: sealed.sha256.hex, fileKey: key.data, size: data.count), sealed)
    }

    func open(_ sealed: Data) throws -> Data {
        guard sealed.sha256.hex == blobID else { throw WireError.malformed }
        return try Sealer.open(sealed, key: SymmetricKey(data: fileKey), context: Self.context)
    }
}

/// What each relay request signs: method, path with query, time, nonce and the body's hash.
enum RequestSigning {
    static func string(method: String, pathAndQuery: String, time: String, nonce: String, body: Data) -> Data {
        Data("kin-req-v1\n\(method)\n\(pathAndQuery)\n\(time)\n\(nonce)\n\(body.sha256.hex)".utf8)
    }
}
