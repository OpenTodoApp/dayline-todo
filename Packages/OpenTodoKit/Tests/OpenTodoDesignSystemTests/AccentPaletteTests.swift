import Foundation
import Testing
@testable import OpenTodoDesignSystem

/// The checks of docs/ux-concept.md §4.3 over every accent the user can choose
/// (WP-42, #87), in light, dark and Increase Contrast.
@Suite("Accent palette")
struct AccentPaletteTests {
    static let variants: [(AccentColorChoice, AccentAppearance)] = AccentColorChoice.allCases.flatMap { accent in
        AccentAppearance.allCases.map { (accent, $0) }
    }

    @Test("Iris is the default, with the owner's values")
    func irisIsDefault() {
        #expect(AccentColorChoice.default == .iris)
        #expect(AccentColorChoice.iris.color(.light) == SRGBColor(hex: 0x4A4BD8))
        // Owner decisions of 2026-12-08: dark lightened from #7577FA for sheets, and
        // #8587FF for dark with Increase Contrast.
        #expect(AccentColorChoice.iris.color(.dark) == SRGBColor(hex: 0x8587FB))
        #expect(AccentColorChoice.iris.color(.darkIncreasedContrast) == SRGBColor(hex: 0x8587FF))
        #expect(AccentColorChoice.allCases.first == .iris, "Iris is listed first")
    }

    @Test("Dark variants reach 4.5:1 on sheets (#2C2C2E)", arguments: AccentColorChoice.allCases)
    func elevatedDarkBackground(accent: AccentColorChoice) {
        for appearance in [AccentAppearance.dark, .darkIncreasedContrast] {
            let ratio = accent.color(appearance).contrastRatio(with: AccentPalette.elevatedDarkBackground)
            #expect(ratio >= AccentPalette.minimumTextContrast, "\(accent) \(appearance): \(ratio)")
        }
    }

    @Test("On the Mac dark window, 4.5:1 text and 3:1 behind white exclude each other")
    func macDarkWindowLimit() {
        // The lightest accent that keeps 3:1 behind white, and the darkest that reaches
        // 4.5:1 on the window, as relative luminances.
        let lightestForWhite = 1.05 / AccentPalette.minimumSymbolContrast - 0.05
        let window = AccentPalette.macDarkWindowBackground.relativeLuminance
        let darkestForText = AccentPalette.minimumTextContrast * (window + 0.05) - 0.05
        #expect(darkestForText > lightestForWhite)
        for accent in AccentColorChoice.allCases {
            for appearance in [AccentAppearance.dark, .darkIncreasedContrast] {
                let ratio = accent.color(appearance).contrastRatio(with: AccentPalette.macDarkWindowBackground)
                #expect(ratio >= 4.15, "\(accent) \(appearance): \(ratio)")
            }
        }
    }

    // MARK: Text in a Mac window (issue #413)

    @Test("Mac text variants reach 4.5:1 on the dark window and every other dark background", arguments: variants)
    func macTextContrast(accent: AccentColorChoice, appearance: AccentAppearance) {
        let color = accent.macTextColor(appearance)
        guard appearance.isDark else {
            #expect(color == accent.color(appearance), "Light mode has one accent")
            return
        }
        for background in AccentPalette.macDarkBackgrounds {
            let ratio = color.contrastRatio(with: background)
            #expect(
                ratio >= AccentPalette.minimumTextContrast,
                "\(accent) \(appearance) \(color) on \(background): \(ratio)")
        }
        // Lighter than the fill, the same hue, and no status colour.
        #expect(color.relativeLuminance > accent.color(appearance).relativeLuminance)
        #expect(!AccentPalette.readsAsStatus(color), "\(accent) \(appearance) \(color)")
        let hue = color.hueAndSaturation.hue
        let fillHue = accent.color(appearance).hueAndSaturation.hue
        #expect(abs(hue - fillHue) < 3, "\(accent) \(appearance): hue \(hue) against \(fillHue)")
    }

    @Test(
        "On the Mac dark window each accent's text variant reaches 4.5:1 and its tint keeps 3:1 behind white",
        arguments: AccentColorChoice.allCases)
    func macTextAndTint(accent: AccentColorChoice) {
        for appearance in [AccentAppearance.dark, .darkIncreasedContrast] {
            let text = accent.macTextColor(appearance).contrastRatio(with: AccentPalette.macDarkWindowBackground)
            #expect(text >= AccentPalette.minimumTextContrast, "\(accent) \(appearance) text: \(text)")
            // The tint at the app's root is `color(_:)`, not the text variant.
            let tint = accent.color(appearance)
            let behindWhite = tint.contrastRatio(with: AccentPalette.white)
            #expect(behindWhite >= AccentPalette.minimumSymbolContrast, "\(accent) \(appearance) tint: \(behindWhite)")
            #expect(tint != accent.macTextColor(appearance), "\(accent) \(appearance): one colour cannot do both")
        }
    }

    @Test("Mac text variants: Increase Contrast is stronger, and every accent is distinct")
    func macTextVariants() {
        for accent in AccentColorChoice.allCases {
            let standard = accent.macTextColor(.dark)
            let increased = accent.macTextColor(.darkIncreasedContrast)
            for background in AccentPalette.macDarkBackgrounds {
                #expect(
                    increased.contrastRatio(with: background) >= standard.contrastRatio(with: background),
                    "\(accent) on \(background)")
            }
        }
        for appearance in AccentAppearance.allCases {
            let colors = AccentColorChoice.allCases.map { $0.macTextColor(appearance) }
            #expect(Set(colors).count == colors.count)
        }
    }

    @Test("Every accent reaches 4.5:1 as text on every background of its mode", arguments: variants)
    func textContrast(accent: AccentColorChoice, appearance: AccentAppearance) {
        let color = accent.color(appearance)
        for background in AccentPalette.backgrounds(for: appearance) {
            let ratio = color.contrastRatio(with: background)
            #expect(
                ratio >= AccentPalette.minimumTextContrast,
                "\(accent) \(appearance) \(color) on \(background): \(ratio)")
        }
    }

    @Test("Every accent reaches 3:1 as a fill behind white symbols", arguments: variants)
    func symbolContrast(accent: AccentColorChoice, appearance: AccentAppearance) {
        let color = accent.color(appearance)
        let ratio = color.contrastRatio(with: AccentPalette.white)
        #expect(ratio >= AccentPalette.minimumSymbolContrast, "\(accent) \(appearance) \(color): \(ratio)")
    }

    @Test("Text on an accent fill reaches 4.5:1 (issue #126)", arguments: variants)
    func foregroundOnFill(accent: AccentColorChoice, appearance: AccentAppearance) {
        let fill = accent.color(appearance)
        let foreground = AccentPalette.foreground(on: fill)
        #expect(foreground.contrastRatio(with: fill) >= AccentPalette.minimumTextContrast, "\(accent) \(appearance)")
        if !appearance.isDark {
            #expect(foreground == AccentPalette.white, "White labels on every light-mode accent")
        }
    }

    /// Quick Add's recognised words (design review Q-4): the title's primary colour on the
    /// accent at 14 % (`accentSubtle`) over the sheet, never accent text on its own tint.
    @Test("Primary text on the accent at 14 % reaches 4.5:1 (Quick Add highlight)", arguments: variants)
    func primaryTextOnSubtleAccent(accent: AccentColorChoice, appearance: AccentAppearance) {
        let primary = appearance.isDark ? AccentPalette.white : AccentPalette.black
        for background in AccentPalette.backgrounds(for: appearance) {
            let fill = Self.composite(accent.color(appearance), opacity: AccentPalette.subtleOpacity, over: background)
            let ratio = primary.contrastRatio(with: fill)
            #expect(ratio >= AccentPalette.minimumTextContrast, "\(accent) \(appearance) on \(background): \(ratio)")
        }
    }

    /// `color` at `opacity` over `background`, rounded to 8 bits per channel as drawn.
    static func composite(_ color: SRGBColor, opacity: Double, over background: SRGBColor) -> SRGBColor {
        func channel(_ top: Double, _ bottom: Double) -> UInt32 {
            UInt32(((top * opacity + bottom * (1 - opacity)) * 255).rounded())
        }
        return SRGBColor(
            hex: channel(color.red, background.red) << 16 | channel(color.green, background.green) << 8
                | channel(color.blue, background.blue))
    }

    @Test(
        "Increase Contrast is at least as strong as text as the standard variant",
        arguments: AccentColorChoice.allCases)
    func increasedContrastIsStronger(accent: AccentColorChoice) {
        for isDark in [false, true] {
            let standard = accent.color(isDark: isDark, increasedContrast: false)
            let increased = accent.color(isDark: isDark, increasedContrast: true)
            let backgrounds = isDark ? AccentPalette.darkBackgrounds : AccentPalette.lightBackgrounds
            for background in backgrounds {
                #expect(
                    increased.contrastRatio(with: background) >= standard.contrastRatio(with: background),
                    "\(accent) isDark \(isDark) on \(background)")
            }
        }
    }

    @Test("No accent reads as a status colour", arguments: variants)
    func noStatusHue(accent: AccentColorChoice, appearance: AccentAppearance) {
        let color = accent.color(appearance)
        #expect(!AccentPalette.readsAsStatus(color), "\(accent) \(appearance) \(color): \(color.hueAndSaturation)")
    }

    @Test("The status check catches the status colours")
    func statusCheckCatchesStatusColours() {
        // System red, orange, green and yellow; the light status tints of StatusPalette.
        for hex: UInt32 in [0xFF3B30, 0xFF9500, 0x34C759, 0xFFCC00, 0xD70015, 0xB34700, 0xA2845E] {
            #expect(AccentPalette.readsAsStatus(SRGBColor(hex: hex)), "\(SRGBColor(hex: hex))")
        }
        // Greys have no hue; blue and violet are free.
        #expect(!AccentPalette.readsAsStatus(SRGBColor(hex: 0x8E8E93)))
        #expect(!AccentPalette.readsAsStatus(SRGBColor(hex: 0x007AFF)))
        #expect(!AccentPalette.readsAsStatus(SRGBColor(hex: 0xAF52DE)))
    }

    @Test("Hue and saturation")
    func hueAndSaturation() {
        #expect(SRGBColor(hex: 0xFF0000).hueAndSaturation.hue == 0)
        #expect(abs(SRGBColor(hex: 0x00FF00).hueAndSaturation.hue - 120) < 0.001)
        #expect(abs(SRGBColor(hex: 0x0000FF).hueAndSaturation.hue - 240) < 0.001)
        #expect(abs(SRGBColor(hex: 0xFF00FF).hueAndSaturation.hue - 300) < 0.001)
        #expect(SRGBColor(hex: 0x808080).hueAndSaturation.saturation == 0)
    }

    @Test("Every accent is distinct in every variant")
    func distinct() {
        for appearance in AccentAppearance.allCases {
            let colors = AccentColorChoice.allCases.map { $0.color(appearance) }
            #expect(Set(colors).count == colors.count)
        }
    }

    #if canImport(SwiftUI)
    /// The root sets its tint again whenever the system reads the preferences again. Another colour
    /// would update the whole app and start an open menu over (issue #57).
    @Test("A choice's dynamic colour is always the same one", arguments: AccentColorChoice.allCases)
    func dynamicColorIsStable(_ choice: AccentColorChoice) {
        #expect(choice.dynamicColor == choice.dynamicColor)
        #expect(AccentColorChoice.allCases.count { $0.dynamicColor == choice.dynamicColor } == 1)
    }
    #endif

    @Test("The preference defaults to Iris and stores the raw value")
    func preference() throws {
        let suite = "AccentPaletteTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = AccentPreference(defaults: defaults)
        #expect(preference.accent == .iris)
        preference.accent = .teal
        #expect(defaults.string(forKey: "appearance.accent") == "teal")
        #expect(AccentPreference(defaults: defaults).accent == .teal)
        defaults.set("crimson", forKey: AccentPreference.key)
        #expect(preference.accent == .iris, "Unknown values read as Iris")
    }

    // MARK: Confirming bar buttons (issue #307)

    @Test("Confirming symbols use the contrasting foreground on the unmodified accent", arguments: variants)
    func confirmingSymbolContrast(accent: AccentColorChoice, appearance: AccentAppearance) {
        let foreground = accent.confirmingForeground(appearance)
        #expect(foreground == (appearance.isDark ? AccentPalette.black : AccentPalette.white))
        #expect(foreground.contrastRatio(with: accent.color(appearance)) >= AccentPalette.confirmingSymbolContrast)
    }

    @Test("The When date colour passes on the audited tile and modelled selected fills", arguments: variants)
    func whenTileDateContrast(accent: AccentColorChoice, appearance: AccentAppearance) {
        let dark = appearance.isDark
        let date = SecondaryTextPalette.color(isDark: dark, increasedContrast: true)
        let audited = SRGBColor(hex: dark ? 0x3C3C3C : 0xC8C7C8)
        let selected = Self.composite(accent.color(appearance), opacity: AccentPalette.subtleOpacity, over: audited)
        for fill in [audited, selected] {
            #expect(date.contrastRatio(with: fill) >= 4.5)
        }
    }
}
