import Foundation

/// Which family line a person belongs to: `core` (the keeper, partners, brothers and sisters, children, shown on
/// every line) or one family line. Each line will carry its own sharing key (protocol 1.2). The first two lines keep
/// the IDs `sideA` and `sideB`; later lines are `ln-` plus 16 lowercase hex characters.
struct Side: RawRepresentable, Hashable, Codable, Identifiable, Sendable {
    let rawValue: String
    init?(rawValue: String) {
        guard Self.isValid(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    private init(unchecked: String) { rawValue = unchecked }
    var id: String { rawValue }

    static let core = Side(unchecked: "core")
    static let sideA = Side(unchecked: "sideA")
    static let sideB = Side(unchecked: "sideB")

    /// A new line with 64 random bits.
    static func newLine() -> Side {
        var g = SystemRandomNumberGenerator()
        return Side(unchecked: "ln-" + String(format: "%016llx", g.next() as UInt64))
    }

    var isLine: Bool { self != .core }

    static func isValid(_ s: String) -> Bool {
        if s == "core" || s == "sideA" || s == "sideB" { return true }
        guard s.hasPrefix("ln-"), s.count == 19 else { return false }
        return s.dropFirst(3).allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let v = Side(rawValue: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad family line"))
        }
        self = v
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer(); try c.encode(rawValue)
    }
}

/// A family line's name and look. Sealed under the line's own scope as record `line` (protocol 1.2, item 4).
struct LineData: Codable, Equatable, Identifiable, Sendable {
    var id: Side
    var name: String
    var colorIndex: Int = 0
    var sortIndex: Int = 0

    static let maxNameLength = 40
    static let maxLines = 12
    static let colorCount = 4

    /// Names are capped and colors clamped, whoever wrote the record.
    var cleaned: LineData {
        var c = self
        c.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength))
        if c.name.isEmpty { c.name = "Family line" }
        c.colorIndex = ((colorIndex % Self.colorCount) + Self.colorCount) % Self.colorCount
        return c
    }
}

enum RelationshipKind: String, Codable, CaseIterable {
    case parent   // `from` is a parent of `to`
    case spouse   // `from` and `to` are partners
}

enum RelationshipQualifier: String, Codable, CaseIterable, Identifiable {
    case biological, adoptive, step, foster
    var id: String { rawValue }
    /// Shown to people; the stored raw value stays "biological".
    var label: String { self == .biological ? "Biological" : rawValue.capitalized }
    /// Only biological links count toward family health patterns.
    var countsForHealth: Bool { self == .biological }
}

enum Confidence: String, Codable, CaseIterable, Identifiable {
    case confirmed, reported, suspected
    var id: String { rawValue }
    var label: String {
        switch self {
        case .confirmed: return "Confirmed"
        case .reported: return "Reported"
        case .suspected: return "Suspected"
        }
    }
    var question: String {
        switch self {
        case .confirmed: return "I have records"
        case .reported: return "I remember"
        case .suspected: return "I think so"
        }
    }
}

enum ConditionCategory: String, Codable, CaseIterable, Identifiable {
    case heart, cancer, diabetes, bloodPressure, mentalHealth, neurological, respiratory, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .heart: return "Heart"
        case .cancer: return "Cancer"
        case .diabetes: return "Diabetes"
        case .bloodPressure: return "Blood pressure"
        case .mentalHealth: return "Mental health"
        case .neurological: return "Neurological"
        case .respiratory: return "Breathing and lungs"
        case .other: return "Other"
        }
    }
}

enum StoryKind: String, Codable { case written, voice }

enum DocumentCategory: String, Codable, CaseIterable, Identifiable {
    case birthMarriage, military, property, medical, legal, immigration, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .birthMarriage: return "Birth and marriage"
        case .military: return "Military"
        case .property: return "Deeds and property"
        case .medical: return "Medical"
        case .legal: return "Wills and legal"
        case .immigration: return "Immigration"
        case .other: return "Other"
        }
    }
    var symbol: String {
        switch self {
        case .birthMarriage: return "figure.2.and.child.holdinghands"
        case .military: return "star.square"
        case .property: return "house"
        case .medical: return "cross.case"
        case .legal: return "scroll"
        case .immigration: return "globe.americas"
        case .other: return "doc"
        }
    }
}

enum HealthSharing: String, Codable, CaseIterable, Identifiable {
    /// Private for core people and minors; otherwise shared with that person's side.
    case automatic
    /// Shared with that person's side even for core people and minors.
    case shared
    /// Keeper only.
    case keeperOnly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: return "Usual rule"
        case .shared: return "Share with family"
        case .keeperOnly: return "Only me"
        }
    }

    /// Plain words for the choice on screen. The stored value stays `automatic`, `shared` or `keeperOnly`.
    var detail: String {
        switch self {
        case .automatic: return "Private for your immediate family and anyone under 18. For other relatives, their side of the family can see it."
        case .shared: return "Their side of the family can see it, including your immediate family and children."
        case .keeperOnly: return "Only you can see it. It is not shared."
        }
    }
}
