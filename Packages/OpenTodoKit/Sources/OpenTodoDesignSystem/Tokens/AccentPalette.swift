import Foundation

#if canImport(SwiftUI)
import SwiftUI
#endif
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The accent colours the user can choose in Settings › Appearance (docs/ux-concept.md
/// §4.3, owner decision Q3 of 2026-12-07). Iris is the default. Pure, so the contrast
/// checks run on Linux (`AccentPaletteTests`).
///
/// Every accent has four variants (``AccentAppearance``) and passes the §4.3 checks
/// (``AccentPalette``):
/// - at least 4.5:1 as text on every background of its mode, in dark mode the elevated
///   grouped background of sheets included (owner decision of 2026-12-08);
/// - at least 3:1 as a fill behind white symbols;
/// - Increase Contrast is at least as strong as text as the standard variant;
/// - never a status hue (no red, orange, yellow or green accents).
///
/// The two dark-mode rules leave a narrow band: 4.5:1 on `#2C2C2E` needs a relative
/// luminance of at least 0.289, 3:1 behind white at most 0.300. Every dark variant sits in
/// it, so the standard and Increase Contrast dark variants are close.
///
/// The raw value is stored in `UserDefaults` (``AccentPreference``).
public enum AccentColorChoice: String, CaseIterable, Identifiable, Hashable, Sendable {
    case iris
    case ocean
    case teal
    case grape
    case graphite

    /// Iris.
    public static let `default`: AccentColorChoice = .iris

    public var id: String { rawValue }

    /// The name's key in the app's `Settings` String Catalog (App/Shared/Settings).
    public var nameKey: String {
        switch self {
        case .iris: "Iris"
        case .ocean: "Ocean"
        case .teal: "Teal"
        case .grape: "Grape"
        case .graphite: "Graphite"
        }
    }

    /// The colour in `appearance`. The ratios in the comments are as text on white (light)
    /// or on `#1C1C1E` and the elevated `#2C2C2E` (dark), and of white on the colour.
    public func color(_ appearance: AccentAppearance) -> SRGBColor {
        switch (self, appearance) {
        // Iris: light and dark are the owner's values (Q3). Text 6.38:1, white on it 6.38:1.
        case (.iris, .light): SRGBColor(hex: 0x4A4BD8)
        // Text 5.55:1 on #1C1C1E and 4.55:1 on #2C2C2E, white on it 3.06:1. Lightened from
        // the owner's #7577FA (3.83:1 on #2C2C2E) by the owner's decision of 2026-12-08.
        case (.iris, .dark): SRGBColor(hex: 0x8587FB)
        // Text 8.07:1, white on it 8.07:1.
        case (.iris, .lightIncreasedContrast): SRGBColor(hex: 0x3A3BC4)
        // Text 5.60:1 on #1C1C1E and 4.58:1 on #2C2C2E, white on it 3.04:1. Replaces the
        // concept's #9294FF, which had only 2.66:1 behind white symbols (owner decision of
        // 2026-12-08).
        case (.iris, .darkIncreasedContrast): SRGBColor(hex: 0x8587FF)

        // Ocean, a deep blue. Light 6.56:1, dark 5.54:1 / 4.54:1 (white 3.07:1), light IC
        // 7.83:1, dark IC 5.66:1 / 4.63:1 (white 3.01:1).
        case (.ocean, .light): SRGBColor(hex: 0x0A5BB8)
        case (.ocean, .dark): SRGBColor(hex: 0x4195F5)
        case (.ocean, .lightIncreasedContrast): SRGBColor(hex: 0x0950A2)
        case (.ocean, .darkIncreasedContrast): SRGBColor(hex: 0x4397F5)

        // Teal, cyan-leaning so it never reads as green. Light 6.48:1, dark 5.53:1 /
        // 4.53:1 (white 3.08:1), light IC 7.79:1, dark IC 5.61:1 / 4.60:1 (white 3.03:1).
        case (.teal, .light): SRGBColor(hex: 0x0D6872)
        case (.teal, .dark): SRGBColor(hex: 0x13A2B0)
        case (.teal, .lightIncreasedContrast): SRGBColor(hex: 0x0B5B64)
        case (.teal, .darkIncreasedContrast): SRGBColor(hex: 0x14A3B4)

        // Grape, a violet. Light 6.55:1, dark 5.52:1 / 4.52:1 (white 3.08:1), light IC
        // 7.80:1, dark IC 5.61:1 / 4.60:1 (white 3.03:1).
        case (.grape, .light): SRGBColor(hex: 0x8A1ED3)
        case (.grape, .dark): SRGBColor(hex: 0xBB74EB)
        case (.grape, .lightIncreasedContrast): SRGBColor(hex: 0x7A1BBA)
        case (.grape, .darkIncreasedContrast): SRGBColor(hex: 0xBC76EB)

        // Graphite, a cool grey. Light 6.53:1, dark 5.52:1 / 4.52:1 (white 3.08:1), light
        // IC 7.87:1, dark IC 5.65:1 / 4.62:1 (white 3.01:1).
        case (.graphite, .light): SRGBColor(hex: 0x5D5D64)
        case (.graphite, .dark): SRGBColor(hex: 0x92929C)
        case (.graphite, .lightIncreasedContrast): SRGBColor(hex: 0x515158)
        case (.graphite, .darkIncreasedContrast): SRGBColor(hex: 0x94949B)
        }
    }

    /// The colour for `colorScheme` light (`isDark == false`) or dark, with or without
    /// Increase Contrast.
    public func color(isDark: Bool, increasedContrast: Bool) -> SRGBColor {
        color(AccentAppearance(isDark: isDark, increasedContrast: increasedContrast))
    }

    /// The accent as text and symbols in a Mac window (issue #413).
    ///
    /// The Mac's dark window background, ``AccentPalette/macDarkWindowBackground``, is
    /// lighter than every dark background on iPhone, and ``color(_:)`` reaches only 4.16 to
    /// 4.26:1 on it. No colour reaches 4.5:1 there and keeps 3:1 behind white symbols, so
    /// in dark mode the Mac has a text variant of its own: the same hue, lightened until it
    /// reaches 4.6:1 on the window (4.8:1 with Increase Contrast). It is for text and
    /// symbols only (``AccentText``); the controls' tint and a fill behind white symbols
    /// stay ``color(_:)``, which keeps 3:1 behind white. In light mode the two are the same.
    public func macTextColor(_ appearance: AccentAppearance) -> SRGBColor {
        switch (self, appearance) {
        // On #323232: 4.65:1, with Increase Contrast 4.82:1.
        case (.iris, .dark): SRGBColor(hex: 0x8F91FB)
        case (.iris, .darkIncreasedContrast): SRGBColor(hex: 0x9294FF)
        // 4.62:1 and 4.82:1.
        case (.ocean, .dark): SRGBColor(hex: 0x519EF6)
        case (.ocean, .darkIncreasedContrast): SRGBColor(hex: 0x56A2F6)
        // 4.62:1 and 4.84:1.
        case (.teal, .dark): SRGBColor(hex: 0x14ABBA)
        case (.teal, .darkIncreasedContrast): SRGBColor(hex: 0x15AFC1)
        // 4.63:1 and 4.82:1.
        case (.grape, .dark): SRGBColor(hex: 0xC180ED)
        case (.grape, .darkIncreasedContrast): SRGBColor(hex: 0xC385ED)
        // 4.65:1 and 4.81:1.
        case (.graphite, .dark): SRGBColor(hex: 0x9B9BA4)
        case (.graphite, .darkIncreasedContrast): SRGBColor(hex: 0x9E9EA4)
        case (_, .light), (_, .lightIncreasedContrast): color(appearance)
        }
    }

    /// The original SF Symbol's foreground for a sheet's confirming button.
    public func confirmingForeground(_ appearance: AccentAppearance) -> SRGBColor {
        AccentPalette.foreground(on: color(appearance))
    }

}

/// The four variants every accent ships.
public enum AccentAppearance: CaseIterable, Hashable, Sendable {
    case light
    case dark
    case lightIncreasedContrast
    case darkIncreasedContrast

    public init(isDark: Bool, increasedContrast: Bool) {
        switch (isDark, increasedContrast) {
        case (false, false): self = .light
        case (true, false): self = .dark
        case (false, true): self = .lightIncreasedContrast
        case (true, true): self = .darkIncreasedContrast
        }
    }

    public var isDark: Bool { self == .dark || self == .darkIncreasedContrast }
    public var increasedContrast: Bool { self == .lightIncreasedContrast || self == .darkIncreasedContrast }
}

/// The checks of docs/ux-concept.md §4.3 that every accent passes, and the colour of
/// text and symbols on an accent fill.
public enum AccentPalette {
    public static let subtleOpacity = 0.14

    /// The light backgrounds accent text sits on: iOS `systemBackground` and
    /// `systemGroupedBackground`, the Mac window background (sRGB renderings; see
    /// ``SecondaryTextPalette/lightBackgrounds``).
    public static let lightBackgrounds: [SRGBColor] = [
        SRGBColor(hex: 0xFFFFFF),
        SRGBColor(hex: 0xF2F2F7),
        SRGBColor(hex: 0xECECEC),
    ]

    /// The dark backgrounds accent text sits on: iOS `systemBackground` and grouped rows
    /// (`#1C1C1E`, the background §4.3 names), the Mac list background, and
    /// ``elevatedDarkBackground``.
    public static let darkBackgrounds: [SRGBColor] = [
        SRGBColor(hex: 0x000000),
        SRGBColor(hex: 0x1C1C1E),
        SRGBColor(hex: 0x1E1E1E),
        elevatedDarkBackground,
    ]

    /// Grouped rows on an elevated surface in dark mode (a sheet such as Settings or
    /// Quick Add): the lightest dark background every accent reaches 4.5:1 on.
    public static let elevatedDarkBackground = SRGBColor(hex: 0x2C2C2E)

    /// The Mac window background in dark mode. No accent can reach 4.5:1 here and keep
    /// 3:1 behind white symbols (the first needs a relative luminance of at least 0.319,
    /// the second at most 0.300); the accents' ``AccentColorChoice/color(_:)`` reaches 4.16
    /// to 4.26:1. Text and symbols in a Mac window therefore use
    /// ``AccentColorChoice/macTextColor(_:)`` (``AccentText``), which reaches 4.5:1 here;
    /// the tint stays ``AccentColorChoice/color(_:)`` and keeps 3:1 behind white
    /// (issue #413).
    public static let macDarkWindowBackground = SRGBColor(hex: 0x323232)

    /// The dark backgrounds accent text sits on in a Mac window: ``darkBackgrounds`` and
    /// ``macDarkWindowBackground``.
    public static let macDarkBackgrounds: [SRGBColor] = darkBackgrounds + [macDarkWindowBackground]

    /// Text on its backgrounds (WCAG 2 AA, body text).
    public static let minimumTextContrast = 4.5
    /// A fill behind white symbols (WCAG 2 non-text contrast).
    public static let minimumSymbolContrast = 3.0
    /// The minimum symbol-to-fill contrast for confirming bar buttons (issue #307).
    public static let confirmingSymbolContrast = 4.5

    public static let white = SRGBColor(hex: 0xFFFFFF)
    public static let black = SRGBColor(hex: 0x000000)

    /// The backgrounds accent text sits on in `appearance`.
    public static func backgrounds(for appearance: AccentAppearance) -> [SRGBColor] {
        switch appearance {
        case .light, .lightIncreasedContrast: lightBackgrounds
        case .dark, .darkIncreasedContrast: darkBackgrounds
        }
    }

    /// Text and symbols on an accent fill: white where white reaches 4.5:1, otherwise
    /// black. Every colour reaches 4.5:1 with one of the two.
    ///
    /// White text cannot reach 4.5:1 on any dark-mode accent that also reaches 4.5:1 as
    /// text on `#1C1C1E` (the first needs a relative luminance of at most 0.183, the
    /// second at least 0.227), so labels on an accent fill in dark mode are black
    /// (issue #126: `.borderedProminent` in dark mode with Increase Contrast).
    public static func foreground(on fill: SRGBColor) -> SRGBColor {
        fill.contrastRatio(with: white) >= minimumTextContrast ? white : black
    }

    /// The hue bands of the status colours (docs/ux-concept.md §4.3: red = overdue and
    /// P1, orange = P2, deadlines and sync problems, green = Completed; yellow and brown
    /// sit between them). Degrees, lower bound inclusive.
    public static let statusHueBands: [ClosedRange<Double>] = [
        0...20,  // red
        20...65,  // orange, brown, yellow
        65...170,  // green
        330...360,  // red
    ]

    /// Below this saturation a colour is a grey and has no hue to confuse.
    public static let neutralSaturation = 0.15

    /// Whether `color` reads as a status colour.
    public static func readsAsStatus(_ color: SRGBColor) -> Bool {
        let (hue, saturation) = color.hueAndSaturation
        guard saturation >= neutralSaturation else { return false }
        return statusHueBands.contains { $0.contains(hue) }
    }
}

extension SRGBColor {
    /// HSL hue in degrees (0..<360) and saturation (0...1).
    public var hueAndSaturation: (hue: Double, saturation: Double) {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        guard delta > 0 else { return (0, 0) }
        let lightness = (maximum + minimum) / 2
        let saturation = delta / (1 - abs(2 * lightness - 1))
        var hue: Double
        if maximum == red {
            hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
        } else if maximum == green {
            hue = (blue - red) / delta + 2
        } else {
            hue = (red - green) / delta + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, saturation)
    }
}

/// The accent preference: stored in `UserDefaults` on this device only, key ``key``
/// (`"appearance.accent"`), holding ``AccentColorChoice/rawValue``. Missing or unknown
/// values read as Iris. Not synced and not a server field.
public struct AccentPreference {
    /// The `UserDefaults` key.
    public static let key = "appearance.accent"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The chosen accent; Iris until the user chooses another.
    public var accent: AccentColorChoice {
        get { defaults.string(forKey: Self.key).flatMap(AccentColorChoice.init(rawValue:)) ?? .default }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }
}

#if canImport(SwiftUI)
extension SRGBColor {
    /// The colour as a SwiftUI `Color` in the sRGB space.
    public var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue)
    }
}

extension EnvironmentValues {
    /// The accent the user chose (Settings › Appearance). The app sets it at the root
    /// together with `.tint`; ``AccentFill`` and ``OnAccent`` resolve from it.
    @Entry public var accentColorChoice: AccentColorChoice = .default
}

/// The chosen accent in the current light or dark mode and contrast setting.
public struct AccentFill: ShapeStyle {
    public init() {}

    public func resolve(in environment: EnvironmentValues) -> Color {
        environment.accentColorChoice.color(
            isDark: environment.colorScheme == .dark,
            increasedContrast: environment.colorSchemeContrast == .increased
        ).swiftUIColor
    }
}

/// Text and symbols on an ``AccentFill``: white, or black where white would fall below
/// 4.5:1 (``AccentPalette/foreground(on:)``). Use it for labels on accent fills,
/// `.borderedProminent` buttons included:
///
/// ```swift
/// Button { … } label: { Text("Sign In").foregroundStyle(.onAccent) }
///     .buttonStyle(.borderedProminent)
/// ```
public struct OnAccent: ShapeStyle {
    public init() {}

    public func resolve(in environment: EnvironmentValues) -> Color {
        let fill = environment.accentColorChoice.color(
            isDark: environment.colorScheme == .dark,
            increasedContrast: environment.colorSchemeContrast == .increased)
        return AccentPalette.foreground(on: fill).swiftUIColor
    }
}

extension View {
    /// Text and symbols of a label on the accent fill of a prominent button
    /// (`.borderedProminent`, `.glassProminent`) or an accent disc, in ``OnAccent``: white
    /// in light mode, black in dark mode, where white stays below 4.5:1 on every accent
    /// (owner decision of 2026-12-08, issue #126). The accent itself is unchanged. Apply it
    /// to the button's label content; while the button is disabled the system's own
    /// (dimmed) label colour stays.
    public func onAccentLabel() -> some View {
        modifier(OnAccentLabel())
    }
}

/// Implements ``SwiftUI/View/onAccentLabel()``.
private struct OnAccentLabel: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isEnabled {
            content.foregroundStyle(.onAccent)
        } else {
            content
        }
    }
}

/// The chosen accent as the colour of text, symbols and links (issue #413).
///
/// On the Mac it is ``AccentColorChoice/macTextColor(_:)``: in dark mode a lighter variant
/// of the accent that reaches 4.5:1 on the window background, where the tint itself reaches
/// only 4.16 to 4.26:1. The tint is unchanged, so controls the system draws with white on
/// the tint keep 3:1. Everywhere else it is the tint.
///
/// Use it instead of `.tint` wherever the accent colours text or a symbol that stands for
/// text; a border, a fill and a control's own tint stay `.tint`.
///
/// ```swift
/// Image(systemName: "tray").foregroundStyle(.accentText)
/// ```
public struct AccentText: ShapeStyle {
    public init() {}

    #if os(macOS)
    public func resolve(in environment: EnvironmentValues) -> Color {
        environment.accentColorChoice.macTextColor(
            AccentAppearance(
                isDark: environment.colorScheme == .dark,
                increasedContrast: environment.colorSchemeContrast == .increased)
        ).swiftUIColor
    }
    #else
    public func resolve(in environment: EnvironmentValues) -> TintShapeStyle {
        TintShapeStyle()
    }
    #endif
}

extension ShapeStyle where Self == AccentText {
    /// The chosen accent for text, symbols and links (``AccentText``).
    public static var accentText: AccentText { AccentText() }
}

extension ShapeStyle where Self == AccentFill {
    /// The chosen accent (``AccentFill``).
    public static var accentFill: AccentFill { AccentFill() }
}

extension ShapeStyle where Self == OnAccent {
    /// Text and symbols on the accent (``OnAccent``).
    public static var onAccent: OnAccent { OnAccent() }
}

/// The chosen accent at 14 % behind content, in the current light or dark mode and
/// contrast setting: a selected tile's fill (design review W-3, token `accentSubtle`).
/// Text and symbols on it stay `.primary`.
public struct AccentSubtle: ShapeStyle {
    /// The accent's share of the fill.
    public static let opacity = AccentPalette.subtleOpacity

    public init() {}

    public func resolve(in environment: EnvironmentValues) -> Color {
        environment.accentColorChoice.color(
            isDark: environment.colorScheme == .dark,
            increasedContrast: environment.colorSchemeContrast == .increased
        ).swiftUIColor.opacity(Self.opacity)
    }
}

extension ShapeStyle where Self == AccentSubtle {
    /// The chosen accent at 14 % (``AccentSubtle``).
    public static var accentSubtle: AccentSubtle { AccentSubtle() }
}

extension AccentColorChoice {
    /// The accent as a dynamic colour that follows light and dark mode and Increase
    /// Contrast, for `.tint` at the app's root (system controls need a `Color`).
    ///
    /// Always the same colour for a choice: a dynamic platform colour made again counts as another
    /// one. The root sets its tint whenever the system reads the preferences again, and a new tint
    /// updates the whole app. iOS then starts an open menu over at its first item.
    public var dynamicColor: Color { Self.dynamicColors[self] ?? dynamicColor(opacity: 1) }

    private static let dynamicColors = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, $0.dynamicColor(opacity: 1)) })

    /// The accent as a dynamic colour with `opacity` in the platform colour itself, for
    /// text views that draw an `AttributedString`'s colours (Quick Add's recognised
    /// words, issue #291). They resolve a dynamic platform colour for the appearance as
    /// they draw. SwiftUI's own colours, and colours made with `opacity(_:)`, are not
    /// platform colours: the text view may resolve them once, without the dark
    /// appearance, as it did with `.primary` (PR #290). `.accentColor` is also not the
    /// chosen accent but the asset catalog's (the system blue).
    public func dynamicColor(opacity: Double) -> Color {
        dynamicColor(opacity: opacity) { appearance in color(appearance) }
    }

    /// The accent for text and symbols as a dynamic colour, where a `Color` is needed
    /// instead of ``AccentText``: on the Mac ``macTextColor(_:)``, which stays readable on
    /// the dark window background (issue #413); elsewhere the same as ``dynamicColor``. The
    /// tint at the app's root, and fills behind white symbols, stay ``dynamicColor``.
    public var textDynamicColor: Color {
        #if os(macOS)
        dynamicColor(opacity: 1) { appearance in macTextColor(appearance) }
        #else
        dynamicColor
        #endif
    }

    /// The colour `variant` gives for each appearance, as a dynamic platform colour.
    private func dynamicColor(
        opacity: Double, _ variant: @escaping @Sendable (AccentAppearance) -> SRGBColor
    ) -> Color {
        #if os(iOS)
        Color(
            UIColor { traits in
                let color = variant(
                    AccentAppearance(
                        isDark: traits.userInterfaceStyle == .dark,
                        increasedContrast: traits.accessibilityContrast == .high))
                return UIColor(red: color.red, green: color.green, blue: color.blue, alpha: opacity)
            })
        #elseif os(macOS)
        Color(
            NSColor(name: nil) { appearance in
                let match = appearance.bestMatch(from: [
                    .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                ])
                let color = variant(
                    AccentAppearance(
                        isDark: match == .darkAqua || match == .accessibilityHighContrastDarkAqua,
                        increasedContrast: match == .accessibilityHighContrastAqua
                            || match == .accessibilityHighContrastDarkAqua))
                return NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: opacity)
            })
        #else
        // watchOS is always dark.
        variant(.dark).swiftUIColor.opacity(opacity)
        #endif
    }
}
#endif
