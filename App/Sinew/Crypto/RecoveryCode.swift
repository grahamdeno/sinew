import Foundation

/// The recovery code: 32 random bytes written as Crockford base32 (52 characters) in groups of four.
/// It is the vault seed itself, so anyone holding it can restore the family record. Shown once at setup.
enum RecoveryCode {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func encode(_ bytes: Data) -> String {
        var bits = 0
        var value = 0
        var out: [Character] = []
        for byte in bytes {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return String(out)
    }

    /// Groups of four separated by spaces, for display and printing.
    static func formatted(_ bytes: Data) -> String {
        let raw = Array(encode(bytes))
        return stride(from: 0, to: raw.count, by: 4)
            .map { String(raw[$0..<min($0 + 4, raw.count)]) }
            .joined(separator: " ")
    }

    /// Accepts any spacing, dashes and letter case; reads O as 0 and I or L as 1, as Crockford base32 does.
    static func decode(_ text: String, byteCount: Int = 32) -> Data? {
        var bits = 0
        var value = 0
        var out = Data()
        for ch in text.uppercased() {
            if ch == " " || ch == "-" || ch == "\n" { continue }
            let mapped: Character
            switch ch {
            case "O": mapped = "0"
            case "I", "L": mapped = "1"
            default: mapped = ch
            }
            guard let index = alphabet.firstIndex(of: mapped) else { return nil }
            value = ((value << 5) | index) & 0xFFFF
            bits += 5
            if bits >= 8 {
                out.append(UInt8((value >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        return out.count == byteCount ? out : nil
    }
}
