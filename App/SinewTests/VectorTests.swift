import CryptoKit
import XCTest
@testable import Sinew

/// Shared test vectors (protocol 1.1, item 7): the relay's tests check that signatures and IDs made here verify
/// there. Set SINEW_VECTORS_OUT to regenerate relay/test/vectors.json; otherwise this checks the stored file.
final class VectorTests: XCTestCase {
    struct Vectors: Codable {
        var familyID: String
        var keeperSignPub: Data
        var keeperMemberID: String
        var manifest: SignedObject
        var record: SignedObject
        /// Protocol 1.2, item 7: an envelope and a grant in a line scope.
        var lineScope: String
        var lineRecord: SignedObject
        var lineGrant: SignedObject
        var request: Request
        struct Request: Codable {
            var method: String; var pathAndQuery: String; var time: String; var nonce: String; var body: Data; var sig: Data
        }
    }

    func testVectors() throws {
        if let out = ProcessInfo.processInfo.environment["SINEW_VECTORS_OUT"] {
            let f = TestFamily()
            let chain = try f.twoVersionChain()
            let record = try RecordEnvelope.seal(.person(PersonData(givenName: "Carol")), familyID: f.familyID, scope: .core,
                                                 epoch: 1, rev: 1, key: f.keys[.core]!, keeper: f.keeper.signing)
            let line = Scope(side: Side(rawValue: "ln-0123456789abcdef")!)
            let lineKey = SymmetricKey(size: .bits256)
            let lineRecord = try RecordEnvelope.seal(.line(LineData(id: line.line!, name: "Line")), familyID: f.familyID, scope: line,
                                                     epoch: 1, rev: 1, key: lineKey, keeper: f.keeper.signing)
            let lineGrant = try ScopeGrant.make(key: lineKey, familyID: f.familyID, scope: line, epoch: 1,
                                                to: f.member(f.relative, .contributor, [.core, line]), keeper: f.keeper.signing)
            let body = Data("{}".utf8)
            let path = "/v1/families/\(f.familyID)/records/core?x=1"
            let sig = try f.keeper.signing.signature(for: RequestSigning.string(method: "GET", pathAndQuery: path, time: "1700000000",
                                                                                nonce: String(repeating: "a", count: 32), body: body)).rawRepresentation
            let v = Vectors(familyID: f.familyID, keeperSignPub: f.keeper.signPub, keeperMemberID: f.keeper.memberID,
                            manifest: chain[0], record: record, lineScope: line.rawValue,
                            lineRecord: lineRecord, lineGrant: lineGrant,
                            request: .init(method: "GET", pathAndQuery: path, time: "1700000000",
                                           nonce: String(repeating: "a", count: 32), body: body, sig: sig))
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(v).write(to: URL(fileURLWithPath: out))
            return
        }
        // Check the committed vectors still verify on this side.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("relay/test/vectors.json")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("vectors.json not reachable from the test bundle") }
        let v = try JSONDecoder().decode(Vectors.self, from: data)
        XCTAssertEqual(MemberID.of(signPub: v.keeperSignPub), v.keeperMemberID)
        let m = try ManifestChain.verify([v.manifest], familyID: v.familyID, pin: v.keeperSignPub.sha256.hex)
        XCTAssertEqual(m.version, 1)
        XCTAssertNotNil(Scope(rawValue: v.lineScope))
        XCTAssertEqual(try WireJSON.decode(RecordEnvelope.self, v.lineRecord.body).scope.rawValue, v.lineScope)
        XCTAssertTrue(Signatures.verify(v.request.sig, over: RequestSigning.string(method: v.request.method, pathAndQuery: v.request.pathAndQuery,
                                                                                   time: v.request.time, nonce: v.request.nonce, body: v.request.body),
                                        signPub: v.keeperSignPub))
    }
}
