import SwiftUI

/// Sinew's design tokens. Colors are Graham's palette (approved 11 December 2026).
/// Text colors are chosen to pass WCAG AA (4.5:1) on Heirloom Linen and on cards.
enum Palette {
    static let plumNoir = Color(hex: 0x3B1E36)      // brand, headers, icon
    static let nightPlum = Color(hex: 0x22111F)     // dark background, body text
    static let mulberry = Color(hex: 0x6E3A63)      // buttons and selected states
    static let orchidMist = Color(hex: 0xB89AB4)    // tints, chips and dividers (never text)
    static let heirloomLinen = Color(hex: 0xF5EFE8) // light background
    static let antiqueGold = Color(hex: 0xC9A14E)   // highlights and approvals (fill only)
    static let rosewood = Color(hex: 0xA5525E)      // first family line only (never errors)
    static let sage = Color(hex: 0x7F9478)          // second family line fills

    // Derived roles
    static let card = Color(hex: 0xFCF9F5)
    static let ink = nightPlum
    static let muted = Color(hex: 0x6B5867)         // 5.7:1 on linen
    static let plumTint = Color(hex: 0xEFE6EE)
    static let divider = Color(hex: 0xCDBBC9)
    static let segmentTrack = Color(hex: 0xE9DFE6)
    static let goldInk = Color(hex: 0x7D6320)       // gold as text, 5.0:1
    static let goldTint = Color(hex: 0xF4EAD2)
    static let sageInk = Color(hex: 0x5C6E55)       // sage as text, 4.8:1
    static let sageTint = Color(hex: 0xE6EDE3)
    static let rosewoodTint = Color(hex: 0xFAEEF0)

    /// Errors and failed actions only, kept apart from every family-line color (Graham, 12 December 2026).
    /// 6.0:1 on linen; always paired with an icon or words.
    static let error = Color(hex: 0xB3261E)

    /// Family line colors, cycled by a line's `colorIndex`: (text, tint). Each text color passes AA on its tint.
    static let lineColors: [(ink: Color, tint: Color)] = [
        (rosewood, rosewoodTint), (sageInk, sageTint), (goldInk, goldTint), (mulberry, plumTint),
    ]
    static func line(_ index: Int) -> (ink: Color, tint: Color) {
        lineColors[((index % lineColors.count) + lineColors.count) % lineColors.count]
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

enum Typeface {
    /// Newsreader for headings and names; it scales with Dynamic Type relative to the given text style.
    static func serif(_ size: CGFloat, weight: SerifWeight = .semibold, relativeTo style: Font.TextStyle = .title) -> Font {
        .custom(weight.fontName, size: size, relativeTo: style)
    }

    enum SerifWeight {
        case medium, semibold, italic
        var fontName: String {
            switch self {
            case .medium: return "Newsreader-Medium"
            case .semibold: return "Newsreader-SemiBold"
            case .italic: return "Newsreader-Italic"
            }
        }
    }
}

extension View {
    func cardStyle(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    func screenBackground() -> some View {
        self.background(Palette.heirloomLinen.ignoresSafeArea())
    }

    /// The screen's one primary action, pinned at the bottom where the thumb is (in place of a top-right Save).
    func bottomAction(_ title: String, systemImage: String? = nil, disabled: Bool = false,
                      action: @escaping () -> Void) -> some View {
        self.safeAreaInset(edge: .bottom, spacing: 0) {
            Button(action: action) {
                if let systemImage { Label(title, systemImage: systemImage) } else { Text(title) }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(disabled)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .background(.bar)
        }
    }
}

/// The primary action button: Mulberry with white text (8.6:1).
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.mulberry.opacity(configuration.isPressed ? 0.8 : 1),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// Approve-type actions: Antique Gold with Night Plum text (7.4:1).
struct GoldButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.nightPlum)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Palette.antiqueGold.opacity(configuration.isPressed ? 0.8 : 1),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(isEnabled ? 1 : 0.5)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Palette.divider, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A small label chip. Color is never the only signal: the chip always carries a word.
struct Tag: View {
    enum Kind { case line(Int), plum, gold, neutral }
    let text: String
    var kind: Kind = .neutral

    var body: some View {
        Text(text)
            .font(.caption.weight(.bold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(background, in: Capsule())
            .lineLimit(1)
    }

    private var foreground: Color {
        switch kind {
        case .line(let i): return Palette.line(i).ink
        case .plum: return Palette.plumNoir
        case .gold: return Palette.goldInk
        case .neutral: return Palette.muted
        }
    }

    private var background: Color {
        switch kind {
        case .line(let i): return Palette.line(i).tint
        case .plum: return Palette.plumTint
        case .gold: return Palette.goldTint
        case .neutral: return Color(hex: 0xEEE6E9)
        }
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct ScreenTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Typeface.serif(34, relativeTo: .largeTitle))
            .foregroundStyle(Palette.plumNoir)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
