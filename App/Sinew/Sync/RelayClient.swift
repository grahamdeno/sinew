import CryptoKit
import Foundation

/// The only file in the app allowed to use the network (enforced by scripts/privacy_guard.py). It talks to the
/// Sinew relay, which stores sealed objects and can't read them. Every request is signed by this device.
struct RelayClient {
    let baseURL: URL
    let familyID: String
    let identity: DeviceIdentity
    /// Sign as the recovery key instead of this device (used only when restoring a keeper).
    var signer: P256.Signing.PrivateKey?

    enum RelayError: LocalizedError {
        case notConfigured, http(Int, String), offline
        var errorDescription: String? {
            switch self {
            case .notConfigured: return "Family sharing isn't switched on in this test build yet."
            case .http(let code, let message): return message.isEmpty ? "The family server said no (\(code))." : message
            case .offline: return "Couldn't reach the family server. Check your connection and try again."
            }
        }
    }

    /// Set in Info.plist as SinewRelayURL. Empty means sharing is not available in this build.
    static var configuredURL: URL? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "SinewRelayURL") as? String, !s.isEmpty,
              let url = URL(string: s), url.scheme == "https" else { return nil }
        return url
    }

    static func make(familyID: String, identity: DeviceIdentity) throws -> RelayClient {
        guard let url = configuredURL else { throw RelayError.notConfigured }
        return RelayClient(baseURL: url, familyID: familyID, identity: identity)
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    func send(_ method: String, _ path: String, body: Data = Data(), signed: Bool = true) async throws -> Data {
        let pathAndQuery = "/v1/families/\(familyID)\(path)"
        guard let url = URL(string: pathAndQuery, relativeTo: baseURL) else { throw RelayError.notConfigured }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !body.isEmpty { req.httpBody = body }
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if signed {
            let key = signer ?? identity.signing
            let time = String(Int(Date().timeIntervalSince1970))
            let nonce = Data.random(16).hex
            let sig = try key.signature(for: RequestSigning.string(method: method, pathAndQuery: pathAndQuery, time: time,
                                                                nonce: nonce, body: body)).rawRepresentation
            req.setValue(MemberID.of(signPub: key.publicKey.x963Representation), forHTTPHeaderField: "X-Kin-Member")
            req.setValue(time, forHTTPHeaderField: "X-Kin-Time")
            req.setValue(nonce, forHTTPHeaderField: "X-Kin-Nonce")
            req.setValue(sig.base64EncodedString(), forHTTPHeaderField: "X-Kin-Signature")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await Self.session.data(for: req) } catch { throw RelayError.offline }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let message = (try? JSONDecoder().decode([String: String].self, from: data))?["message"] ?? ""
            throw RelayError.http(code, message)
        }
        return data
    }

    func json<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, body: Data = Data()) async throws -> T {
        try WireJSON.decode(type, try await send(method, path, body: body))
    }

    // MARK: Endpoints

    func chain() async throws -> [SignedObject] { try await json([SignedObject].self, "GET", "/manifest") }
    func putManifest(_ o: SignedObject, version: Int) async throws {
        _ = try await send("PUT", "/manifest/\(version)", body: try WireJSON.encode(o))
    }
    func putGrant(_ o: SignedObject, scope: Scope, epoch: Int, memberID: String) async throws {
        _ = try await send("PUT", "/grants/\(scope.rawValue)/\(epoch)/\(memberID)", body: try WireJSON.encode(o))
    }
    func myGrants() async throws -> [SignedObject] { try await json([SignedObject].self, "GET", "/grants") }
    func putRecord(_ o: SignedObject, scope: Scope, recordID: String, rev: Int) async throws {
        _ = try await send("PUT", "/records/\(scope.rawValue)/\(recordID)?rev=\(rev)", body: try WireJSON.encode(o))
    }
    func records(_ scope: Scope) async throws -> [SignedObject] { try await json([SignedObject].self, "GET", "/records/\(scope.rawValue)") }
    func putHead(_ o: SignedObject, scope: Scope, seq: Int) async throws {
        _ = try await send("PUT", "/heads/\(scope.rawValue)?seq=\(seq)", body: try WireJSON.encode(o))
    }
    func head(_ scope: Scope) async throws -> SignedObject? {
        let d = try await send("GET", "/heads/\(scope.rawValue)")
        return d.isEmpty ? nil : try WireJSON.decode(SignedObject.self, d)
    }
    func putBlob(_ sealed: Data, id: String) async throws { _ = try await send("PUT", "/blobs/\(id)", body: sealed) }
    func blob(_ id: String) async throws -> Data { try await send("GET", "/blobs/\(id)") }

    struct InboxItem: Codable { var id: String; var sealed: HPKESeal.Sealed }
    func postSuggestion(_ sealed: HPKESeal.Sealed, id: String) async throws {
        _ = try await send("PUT", "/inbox/\(id)", body: try WireJSON.encode(sealed))
    }
    func inbox() async throws -> [InboxItem] { try await json([InboxItem].self, "GET", "/inbox") }
    func deleteSuggestion(_ id: String) async throws { _ = try await send("DELETE", "/inbox/\(id)") }

    func postJoin(_ j: JoinRequest, inviteID: String) async throws {
        _ = try await send("POST", "/joins/\(inviteID)", body: try WireJSON.encode(j), signed: false)
    }
    func joins(_ inviteID: String) async throws -> [JoinRequest] { try await json([JoinRequest].self, "GET", "/joins/\(inviteID)") }
    func closeInvite(_ inviteID: String) async throws { _ = try await send("DELETE", "/joins/\(inviteID)") }
}
