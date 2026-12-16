import SwiftUI

/// Sinew's design tokens. Colors are Graham's palette (approved 11 December 2026).
/// Text colors are chosen to pass WCAG AA (4.5:1) on Heirloom Linen and on cards.
enum Palette {
    // Fixed brand colors: the same in light and dark.
    static let nightPlum = Color(hex: 0x22111F)     // dark background; text on gold buttons (7.4:1)
    static let orchidMist = Color(hex: 0xB89AB4)    // tints, chips, dividers and empty-state symbols (never text)
    static let antiqueGold = Color(hex: 0xC9A14E)   // highlights and approvals (fill only)
    static let sage = Color(hex: 0x7F9478)          // second family line fills

    // Adaptive roles: light value first (Heirloom Linen), then dark (Night Plum, 16 December 2026).
    // Every text role passes AA (4.5:1) on its background and on cards in both modes.
    static let plumNoir = Color(light: 0x3B1E36, dark: 0xEBDCE8)      // headings and names
    static let mulberry = Color(light: 0x6E3A63, dark: 0x8E4E80)      // button fill and selected states (white text 5.6:1 in dark)
    static let heirloomLinen = Color(light: 0xF5EFE8, dark: 0x22111F) // screen background
    static let rosewood = Color(light: 0xA5525E, dark: 0xE7A0AA)      // first family line text (never errors)
    static let card = Color(light: 0xFCF9F5, dark: 0x2F1C2B)
    static let ink = Color(light: 0x22111F, dark: 0xF5EFE8)           // body text
    static let muted = Color(light: 0x6B5867, dark: 0xBFAEBB)         // 5.7:1 on linen; 8.6:1 on Night Plum
    static let plumTint = Color(light: 0xEFE6EE, dark: 0x3D2639)
    static let neutralTint = Color(light: 0xEEE6E9, dark: 0x382634)
    static let divider = Color(light: 0xCDBBC9, dark: 0x4E3749)
    static let segmentTrack = Color(light: 0xE9DFE6, dark: 0x3D2639)
    static let goldInk = Color(light: 0x7D6320, dark: 0xE2C47A)       // gold as text
    static let goldTint = Color(light: 0xF4EAD2, dark: 0x3E3220)
    static let sageInk = Color(light: 0x5C6E55, dark: 0xB2C6AA)       // sage as text
    static let sageTint = Color(light: 0xE6EDE3, dark: 0x27322A)
    static let rosewoodTint = Color(light: 0xFAEEF0, dark: 0x40232A)
    static let lineMulberryInk = Color(light: 0x6E3A63, dark: 0xD7A9CC)
    /// Mulberry as text, icons and the app tint. `mulberry` is for fills under white text only.
    static let mulberryInk = Color(light: 0x6E3A63, dark: 0xD7A9CC)       // 8.9:1 on Night Plum
    /// The error banner's fill: the same red in both modes, with white text (6.5:1).
    static let errorSurface = Color(hex: 0xB3261E)

    /// Plum panels with white text (banners, the Vault scan card, the family card). Same hue in both modes,
    /// a step lighter in dark so the panel still stands off the background.
    static let brandSurface = Color(light: 0x3B1E36, dark: 0x4D2A47)

    /// Errors and failed actions only, kept apart from every family-line color (Graham, 12 December 2026).
    /// 6.0:1 on linen; always paired with an icon or words.
    static let error = Color(light: 0xB3261E, dark: 0xF2B8B5)

    /// Family line colors, cycled by a line's `colorIndex`: (text, tint). Each text color passes AA on its tint.
    static let lineColors: [(ink: Color, tint: Color)] = [
        (rosewood, rosewoodTint), (sageInk, sageTint), (goldInk, goldTint), (lineMulberryInk, plumTint),
    ]
    static func line(_ index: Int) -> (ink: Color, tint: Color) {
        lineColors[((index % lineColors.count) + lineColors.count) % lineColors.count]
    }
}

/// Spacing steps. Use these instead of loose numbers.
enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

/// Corner radii: controls, cards and panels.
enum Radius {
    static let control: CGFloat = 12
    static let card: CGFloat = 16
    static let panel: CGFloat = 18
}

/// The type ramp (16 December 2026). Newsreader for screen titles and headings, the system font for everything else.
enum TypeRamp {
    static let display = Typeface.serif(34, relativeTo: .largeTitle) // screen titles
    static let title = Typeface.serif(28, relativeTo: .title)        // sheet titles
    static let heading = Typeface.serif(22, relativeTo: .title2)     // section headings, names on cards
    static let body = Font.body
    static let label = Font.subheadline.weight(.semibold)
    static let caption = Font.caption
}

/// One button size everywhere: 50 pt tall, 12 pt corners.
enum ButtonMetrics {
    static let height: CGFloat = 50
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }

    /// A color that follows light and dark mode.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: 1)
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
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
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
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s)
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
            .frame(maxWidth: .infinity, minHeight: ButtonMetrics.height)
            .background(Palette.mulberry.opacity(configuration.isPressed ? 0.8 : 1),
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// Approve-type actions: Antique Gold with Night Plum text (7.4:1).
struct GoldButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Palette.nightPlum)
            .frame(maxWidth: .infinity, minHeight: ButtonMetrics.height)
            .background(Palette.antiqueGold.opacity(configuration.isPressed ? 0.8 : 1),
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .opacity(isEnabled ? 1 : 0.5)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, minHeight: ButtonMetrics.height)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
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
        case .neutral: return Palette.neutralTint
        }
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct ScreenTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(TypeRamp.display)
            .foregroundStyle(Palette.plumNoir)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
