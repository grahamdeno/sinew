import CryptoKit
import Foundation

// Inviting a relative who isn't in the room (change 40). Design: docs/proposals/remote-invite.md, revision 3,
// reviewed by Fable ("ready to code"). Rule names (K1-K6, J1-J3) refer to that document.
//
// The relative commits to their keys and a nonce before the keeper's nonce exists; both phones then show or ask for
// a six-digit code read over a call. Every limit that matters is kept on the phones, never trusted to the relay.

// MARK: The safety code

enum SAS {
    static let requestLimit = 3

    static func u32(_ n: Int) -> Data { Data([UInt8((n >> 24) & 255), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)]) }
    /// Every field is length-prefixed with a 4-byte big-endian count.
    static func lp(_ d: Data) -> Data { u32(d.count) + d }
    static func lp(_ s: String) -> Data { lp(Data(s.utf8)) }
    static func cat(_ parts: [Data]) -> Data { parts.reduce(into: Data()) { $0.append($1) } }

    static func commit(joinerSignPub: Data, joinerAgreePub: Data, nonceJ: Data) -> Data {
        cat([Data("sinew-sas-commit-v1".utf8), lp(joinerSignPub), lp(joinerAgreePub), lp(nonceJ)]).sha256
    }

    /// What the keeper signs: the exact request, so the nonce can't be reused for a different one (X1).
    static func keeperInput(familyID: String, inviteID: String, n: Int, requestHash: Data, keeperNonce: Data) -> Data {
        cat([Data("sinew-sas-keeper-v1".utf8), lp(familyID), lp(inviteID), u32(n), lp(requestHash), lp(keeperNonce)])
    }

    static func revealMAC(secret: Data, inviteID: String, n: Int, nonceJ: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: revealInput(inviteID: inviteID, n: n, nonceJ: nonceJ),
                                             using: SymmetricKey(data: secret)))
    }

    static func revealIsValid(_ mac: Data, secret: Data, inviteID: String, n: Int, nonceJ: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: revealInput(inviteID: inviteID, n: n, nonceJ: nonceJ),
                                               using: SymmetricKey(data: secret))
    }

    private static func revealInput(inviteID: String, n: Int, nonceJ: Data) -> Data {
        cat([Data("sinew-sas-reveal-v1".utf8), lp(inviteID), u32(n), lp(nonceJ)])
    }

    /// Keyed with the invite secret, so the relay can't work the code out (R5).
    static func key(secret: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(),
                               info: Data("sinew-sas-v1".utf8), outputByteCount: 32)
    }

    struct Inputs {
        var invite: Invite
        var n: Int
        var commit: Data
        var keeperSignPub: Data
        var joinerSignPub: Data
        var joinerAgreePub: Data
        var keeperNonce: Data
        var nonceJ: Data
    }

    static func code(_ i: Inputs) -> Int {
        let scopes = i.invite.scopes.map(\.rawValue).sorted()
        var parts = [lp(i.invite.familyID), lp(i.invite.inviteID), u32(i.n), lp(i.commit), lp(i.invite.role.rawValue), u32(scopes.count)]
        parts += scopes.map { lp($0) }
        parts += [lp(i.keeperSignPub), lp(i.joinerSignPub), lp(i.joinerAgreePub), lp(i.keeperNonce), lp(i.nonceJ)]
        let d = cat(parts)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: d, using: key(secret: i.invite.secret)))
        return Int(mac.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000)
    }

    /// Two groups of three, with leading zeros: "042 917".
    static func format(_ n: Int) -> String { String(format: "%03d %03d", n / 1000, n % 1000) }

    /// Six digits typed by the keeper; spaces and dashes are allowed between them.
    static func parse(_ typed: String) -> Int? {
        let digits = typed.filter { !$0.isWhitespace && $0 != "-" }
        guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }
}

/// The keeper's answer to one request (protocol 1.3 draft, step 2). Carries the keeper's key because the relative
/// can't read the manifest as a member yet (J2); the relative checks it against the chain pinned by the link.
struct KeeperNonceObject: Codable, Equatable {
    var keeperNonce: Data
    var keeperSignPub: Data
    var sig: Data
}

/// The relative's reveal (step 3).
struct RevealObject: Codable, Equatable {
    var nonceJ: Data
    var mac: Data
}

/// A join request exactly as the relative's phone sent it, with the number the relay gave it.
struct NumberedJoin: Codable, Equatable {
    var n: Int
    var body: String
}

// MARK: The keeper's phone

/// Everything the keeper's phone remembers about one invitation sent as a link. Kept in the encrypted store; the
/// relay's view is never trusted over this (K1-K6).
struct RemoteInviteRecord: Codable, Equatable {
    struct Request: Codable, Equatable {
        var n: Int
        /// The request's exact bytes; the keys added are taken from here and nowhere else (K5).
        var body: Data
        var keeperNonce: Data
        /// The signed answer, made once with the nonce and sent as these same bytes on every retry (K2).
        var answer: Data
        var answerSent = false
        /// Set once the reveal matched the commitment.
        var nonceJ: Data?
    }

    var link: String
    var name: String
    var personID: UUID?
    var createdAt: Date
    /// Keyed by SHA-256 hex of the request bytes (X1).
    var requests: [String: Request] = [:]
    /// Request number to request hash: a different request under an answered number kills the invitation (X1).
    var numbers: [String: String] = [:]
    /// A request without a commitment arrived: an older Sinew, or someone holding the link (K1).
    var needsUpdate = false
    /// The request whose code the keeper typed correctly. Only this one can be added (K5, Fable C1).
    var checkedHash: String?
    var wrongTries = 0
    var dead = false
    var deadReason = ""
    var added = false

    var invite: Invite? { URL(string: link).flatMap(Invite.init(url:)) }
    var isExpired: Bool { Date().timeIntervalSince(createdAt) > 24 * 3600 }
    /// Requests whose reveal matched, ready for the code.
    var ready: [(hash: String, request: Request)] {
        requests.filter { $0.value.nonceJ != nil }.map { (hash: $0.key, request: $0.value) }.sorted { $0.request.n < $1.request.n }
    }
    /// More than one phone answered: the link may have been forwarded (K6).
    var severalPhones: Bool {
        Set(requests.values.compactMap { try? WireJSON.decode(JoinRequest.self, $0.body).signPub }).count > 1
    }

    mutating func kill(_ reason: String) {
        dead = true
        if deadReason.isEmpty { deadReason = reason }
        scrub()
    }

    mutating func markAdded() {
        added = true
        scrub()
    }

    /// Once an invitation is finished, the secret and the requests aren't needed on this phone (Fable C4).
    private mutating func scrub() {
        link = ""
        requests = [:]
        numbers = [:]
        checkedHash = nil
    }
}

struct RemoteInviteKeeper {
    let relay: RelayAPI
    let identity: DeviceIdentity

    enum CodeResult: Equatable { case match(hash: String), wrong, dead }

    /// One pass: reads requests, answers new ones, reads reveals. `save` must succeed before anything is sent, so a
    /// nonce is never made twice for the same request (K2).
    func poll(_ rec: inout RemoteInviteRecord, save: (RemoteInviteRecord) throws -> Void) async throws {
        guard !rec.dead, !rec.added, let invite = rec.invite else { return }
        if rec.isExpired { rec.kill("This invitation expired after 24 hours."); try save(rec); return }

        for item in try await relay.rawJoins(invite.inviteID).sorted(by: { $0.n < $1.n }) {
            let body = Data(item.body.utf8)
            let hash = body.sha256.hex
            if let known = rec.numbers[String(item.n)] {
                if known != hash { rec.kill("A request changed while it was being sent, so this invitation was stopped."); break }
                continue
            }
            if rec.requests[hash] != nil { continue }   // the same bytes again under another number: the first stands
            guard let j = try? WireJSON.decode(JoinRequest.self, body), (try? j.open(secret: invite.secret)) != nil else {
                continue   // not made with this invitation's secret: ignored and not counted
            }
            guard let commit = j.commit, commit.count == 32 else { rec.needsUpdate = true; continue }   // K1
            guard rec.requests.count < SAS.requestLimit else { continue }   // K3
            let nonce = Data.random(32)
            let input = SAS.keeperInput(familyID: invite.familyID, inviteID: invite.inviteID, n: item.n,
                                        requestHash: body.sha256, keeperNonce: nonce)
            let answer = KeeperNonceObject(keeperNonce: nonce, keeperSignPub: identity.signPub,
                                           sig: try identity.signing.signature(for: input).rawRepresentation)
            rec.numbers[String(item.n)] = hash
            rec.requests[hash] = .init(n: item.n, body: body, keeperNonce: nonce, answer: try WireJSON.encode(answer))
        }
        try save(rec)
        if rec.dead { return }

        for (hash, request) in rec.requests.sorted(by: { $0.value.n < $1.value.n }) where !request.answerSent {
            do {
                try await relay.putKeeperNonce(request.answer, inviteID: invite.inviteID, n: request.n)
            } catch let e as RelayError where e.isConflict {
                // The relay holds a different answer for this request. This phone never made one (K2).
                rec.kill("This invitation didn't match what this iPhone sent, so it was stopped.")
                try save(rec)
                return
            }
            rec.requests[hash]?.answerSent = true
        }
        try save(rec)

        for (hash, request) in rec.requests.sorted(by: { $0.value.n < $1.value.n }) where request.answerSent && request.nonceJ == nil {
            guard let data = try await relay.reveal(inviteID: invite.inviteID, n: request.n) else { continue }
            guard let r = try? WireJSON.decode(RevealObject.self, data), r.nonceJ.count == 32,
                  SAS.revealIsValid(r.mac, secret: invite.secret, inviteID: invite.inviteID, n: request.n, nonceJ: r.nonceJ),
                  let j = try? WireJSON.decode(JoinRequest.self, request.body),
                  SAS.commit(joinerSignPub: j.signPub, joinerAgreePub: j.agreePub, nonceJ: r.nonceJ) == j.commit else {
                rec.kill("The check didn't pass, so this invitation was stopped.")   // K4
                break
            }
            rec.requests[hash]?.nonceJ = r.nonceJ
        }
        try save(rec)
    }

    func code(for request: RemoteInviteRecord.Request, invite: Invite) -> Int? {
        guard let nonceJ = request.nonceJ, let j = try? WireJSON.decode(JoinRequest.self, request.body), let commit = j.commit else { return nil }
        return SAS.code(.init(invite: invite, n: request.n, commit: commit, keeperSignPub: identity.signPub,
                              joinerSignPub: j.signPub, joinerAgreePub: j.agreePub, keeperNonce: request.keeperNonce, nonceJ: nonceJ))
    }

    /// How many mistyped codes are allowed before the invitation stops. This phone counts them. The relay does not.
    static let maxWrongCodes = 5

    /// Compares the typed code with every request whose reveal matched (K5a). A few typing mistakes are allowed;
    /// more than that, or a code that matches two requests, stops the invitation.
    func check(_ typed: Int, _ rec: inout RemoteInviteRecord) -> CodeResult {
        guard !rec.dead, !rec.added, let invite = rec.invite else { return .dead }
        if rec.isExpired { rec.kill("This invitation expired after 24 hours."); return .dead }
        let matches = rec.ready.filter { code(for: $0.request, invite: invite) == typed }
        if matches.count == 1 { rec.checkedHash = matches[0].hash; return .match(hash: matches[0].hash) }
        if matches.count > 1 { rec.kill("The code matched more than one phone, so this invitation was stopped."); return .dead }
        rec.wrongTries += 1
        if rec.wrongTries >= Self.maxWrongCodes {
            rec.kill("The code didn't match \(Self.maxWrongCodes) times, so this invitation was stopped.")
            return .dead
        }
        return .wrong
    }

    /// The relative to add: only the request whose code was typed correctly, while the invitation is live, with the
    /// keys exactly as held on this phone (K5, Fable C1).
    static func candidate(_ rec: RemoteInviteRecord, hash: String) -> (request: JoinRequest, name: String, invite: Invite)? {
        guard !rec.dead, !rec.added, !rec.isExpired, rec.checkedHash == hash, let invite = rec.invite,
              let req = rec.requests[hash], req.nonceJ != nil,
              let j = try? WireJSON.decode(JoinRequest.self, req.body), let name = try? j.open(secret: invite.secret) else { return nil }
        return (j, name, invite)
    }
}

// MARK: The relative's phone

/// What the relative's phone remembers while joining by link (J1, J1a).
struct JoinAttempt: Codable, Equatable {
    var link: String
    var nonceJ: Data
    /// The request's exact bytes as sent; the keeper's signature must cover their hash.
    var body: Data
    var n: Int?
    var keeperNonce: Data?
    var keeperSignPub: Data?
    var revealed = false
    var failed = ""

    var invite: Invite? { URL(string: link).flatMap(Invite.init(url:)) }
}

struct RemoteJoiner {
    let relay: RelayAPI
    let identity: DeviceIdentity

    /// Makes the request and its nonce once; saved before it is sent (J1).
    static func start(_ invite: Invite, me: DeviceIdentity, name: String) throws -> JoinAttempt {
        let nonceJ = Data.random(32)
        let commit = SAS.commit(joinerSignPub: me.signPub, joinerAgreePub: me.agreePub, nonceJ: nonceJ)
        let request = try JoinRequest.make(invite: invite, me: me, name: name, commit: commit)
        return JoinAttempt(link: invite.url.absoluteString, nonceJ: nonceJ, body: try WireJSON.encode(request))
    }

    static let cantCheck = "This invitation can't be checked. Ask for a new one."

    /// One pass: finds the keeper's answer to this request, checks it, and reveals. Returns the code once the reveal
    /// has been accepted (J3), or nil while waiting. Failures are written to `failed`.
    func advance(_ a: inout JoinAttempt, save: (JoinAttempt) throws -> Void) async throws -> Int? {
        guard a.failed.isEmpty, let invite = a.invite,
              let j = try? WireJSON.decode(JoinRequest.self, a.body), let commit = j.commit else { return nil }
        let hash = a.body.sha256

        if a.keeperNonce == nil {
            // The keeper's signing key, from the manifest chain verified against the pin in the link (J2). Network
            // errors are thrown and retried; a chain that fails the check stops here (Fable C3).
            let chain = try await relay.chain()
            if chain.isEmpty { return nil }
            guard let m = try? ManifestChain.verify(chain, familyID: invite.familyID, pin: invite.pin),
                  let keeperKey = ManifestChain.keeperSignPub(m) else {
                a.failed = Self.cantCheck
                try save(a)
                return nil
            }
            // The answer is signed over this request's hash and its number, so it can only be in one slot.
            for n in 1...5 {
                guard let data = try await relay.keeperNonce(inviteID: invite.inviteID, n: n),
                      let o = try? WireJSON.decode(KeeperNonceObject.self, data), o.keeperNonce.count == 32,
                      o.keeperSignPub == keeperKey,
                      Signatures.verify(o.sig, over: SAS.keeperInput(familyID: invite.familyID, inviteID: invite.inviteID, n: n,
                                                                     requestHash: hash, keeperNonce: o.keeperNonce),
                                        signPub: keeperKey) else { continue }
                a.n = n
                a.keeperNonce = o.keeperNonce
                a.keeperSignPub = o.keeperSignPub
                try save(a)
                break
            }
            if a.keeperNonce == nil { return nil }
        } else if let n = a.n, let data = try await relay.keeperNonce(inviteID: invite.inviteID, n: n),
                  let o = try? WireJSON.decode(KeeperNonceObject.self, data), o.keeperNonce != a.keeperNonce {
            a.failed = Self.cantCheck   // J1a
            try save(a)
            return nil
        }

        guard let n = a.n, let keeperNonce = a.keeperNonce, let keeperSignPub = a.keeperSignPub else { return nil }
        if !a.revealed {
            let reveal = RevealObject(nonceJ: a.nonceJ, mac: SAS.revealMAC(secret: invite.secret, inviteID: invite.inviteID,
                                                                           n: n, nonceJ: a.nonceJ))
            do {
                try await relay.putReveal(try WireJSON.encode(reveal), inviteID: invite.inviteID, n: n)
            } catch let e as RelayError where e.isConflict {
                a.failed = Self.cantCheck
                try save(a)
                return nil
            }
            a.revealed = true
            try save(a)
        }
        return SAS.code(.init(invite: invite, n: n, commit: commit, keeperSignPub: keeperSignPub,
                              joinerSignPub: j.signPub, joinerAgreePub: j.agreePub, keeperNonce: keeperNonce, nonceJ: a.nonceJ))
    }
}
