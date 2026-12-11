import Foundation

/// Which family line a person belongs to. Sides are the unit that will carry their own encryption key when
/// sharing arrives; `core` people (the keeper, siblings, spouse, children) appear on every side.
enum Side: String, Codable, CaseIterable, Identifiable {
    case core, sideA, sideB
    var id: String { rawValue }
}

enum RelationshipKind: String, Codable, CaseIterable {
    case parent   // `from` is a parent of `to`
    case spouse   // `from` and `to` are partners
}

enum RelationshipQualifier: String, Codable, CaseIterable, Identifiable {
    case biological, adoptive, step, foster
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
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
        case .birthMarriage: return "heart.text.square"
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
        case .automatic: return "Standard"
        case .shared: return "Share with family"
        case .keeperOnly: return "Only me"
        }
    }
}
