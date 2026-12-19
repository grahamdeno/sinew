#!/bin/bash
# Compiles and tests the app's platform-neutral code (crypto, sharing formats, family logic) on Linux with
# swift-crypto, which mirrors CryptoKit's API. The full app still builds only on macOS (CI).
# Usage: scripts/linux_check.sh [work-dir]   (needs a Swift 5.9+ toolchain on PATH)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:-/tmp/sinew-linux-check}"
mkdir -p "$WORK/Sources/Sinew" "$WORK/Tests/SinewTests"
FILES="Crypto/Bytes.swift Crypto/DeviceIdentity.swift Crypto/RecoveryCode.swift Crypto/Vault.swift
Sharing/Wire.swift Sharing/Payloads.swift Sharing/SyncCore.swift Sharing/RemoteInvite.swift Model/Enums.swift Logic/ScopePolicy.swift Logic/FamilyGraph.swift Logic/FamilyBuilder.swift Logic/PersonNames.swift"
for f in $FILES; do sed 's/^import CryptoKit$/import Crypto/' "$ROOT/App/Sinew/$f" > "$WORK/Sources/Sinew/$(basename "$f")"; done
for f in "$ROOT"/App/SinewTests/{CryptoTests,SharingTests,LogicTests,VectorTests,FamilyBuilderTests,PersonNamesTests,MemoryRelay,SyncCoreTests,RemoteInviteTests}.swift; do
  sed 's/^import CryptoKit$/import Crypto/' "$f" > "$WORK/Tests/SinewTests/$(basename "$f")"
done
# The shared vectors, where VectorTests looks for them, so the iOS side is checked here too (SR-13).
mkdir -p "$WORK/relay/test" && cp "$ROOT/relay/test/vectors.json" "$ROOT/relay/test/sas-vectors.json" "$WORK/relay/test/"
cat > "$WORK/Sources/Sinew/LinuxShim.swift" <<'SWIFT'
import Foundation
let kSecRandomDefault: Int? = nil
let errSecSuccess: Int32 = 0
func SecRandomCopyBytes(_ r: Int?, _ count: Int, _ bytes: UnsafeMutableRawPointer) -> Int32 {
    var g = SystemRandomNumberGenerator()
    for i in 0..<count { bytes.storeBytes(of: UInt8.random(in: 0...255, using: &g), toByteOffset: i, as: UInt8.self) }
    return 0
}
enum Keychain {
    nonisolated(unsafe) static var store: [String: Data] = [:]
    static func set(_ d: Data, for a: String) throws { store[a] = d }
    static func get(_ a: String) -> Data? { store[a] }
    static func delete(_ a: String) { store[a] = nil }
    enum Lookup { case found(Data), notFound, unavailable(Int32) }
    static func lookup(_ a: String) -> Lookup { store[a].map(Lookup.found) ?? .notFound }
    static func add(_ d: Data, for a: String) throws { if store[a] == nil { store[a] = d } else { throw NSError(domain: "dup", code: -25299) } }
}
SWIFT
cat > "$WORK/Package.swift" <<'SWIFT'
// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "Sinew",
    dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", from: "3.10.0")],
    targets: [
        .target(name: "Sinew", dependencies: [.product(name: "Crypto", package: "swift-crypto")]),
        .testTarget(name: "SinewTests", dependencies: ["Sinew", .product(name: "Crypto", package: "swift-crypto")]),
    ]
)
SWIFT
cd "$WORK" && swift test 2>&1 | tail -60
