import Foundation
import OpenTodoModel

/// A task's priority as the task row shows and reads it (docs/design.md "Task row",
/// owner decision of 2026-12-07). Pure, so it is tested on Linux.
///
/// - Priority 1 tints the completion circle system red, priority 2 orange
///   (``PriorityPalette``); priority 3 uses the neutral colour (``tint`` is `nil`). An
///   open tinted circle has a light inner fill of its colour, as in Todoist.
/// - Colour is never the only signal: with Differentiate Without Color the metadata
///   line also shows ``shortText`` ("P1", "P2") for the tinted levels, and VoiceOver
///   always reads ``accessibilityLabel`` ("Priority 1" … "Priority 3").
/// - Priority 4 is the server's "no priority": no presentation at all.
///
/// Users can rename the levels in OpenTodo; where those names are stored is unknown
/// (docs/design.md "Information architecture"), so the app says "Priority 1" … "3".
public struct PriorityPresentation: Hashable, Sendable {
    /// The colour of the completion circle. Only an addition; the text says the same.
    public enum Tint: String, Hashable, Sendable {
        /// Priority 1: system red.
        case red
        /// Priority 2: #B34700 in light mode, system orange in dark (``PriorityPalette``).
        case orange

        /// `nil` for a neutral circle: priority 3, 4 and values outside 1...4. Without the
        /// texts of a whole ``PriorityPresentation``, whose formatting costs far more.
        init?(priority: Int) {
            switch priority {
            case 1: self = .red
            case 2: self = .orange
            default: return nil
            }
        }
    }

    /// 1 (highest) to 3.
    public var level: Int
    /// `nil` for priority 3: the circle stays neutral.
    public var tint: Tint?
    /// "P1", for the metadata line when colour cannot be relied on.
    public var shortText: String
    /// What VoiceOver reads: "Priority 1".
    public var accessibilityLabel: String

    /// `nil` for priority 4 ("no priority") and for values outside 1...4.
    public init?(priority: Int, locale: Locale = .current) {
        guard (1..<TaskItem.defaultPriority).contains(priority) else { return nil }
        let text = Localizer(locale: locale)
        level = priority
        tint = Tint(priority: priority)
        shortText = text(.priorityShort, priority)
        accessibilityLabel = text(.priorityAccessibility, priority)
    }

    /// The words that stand in for the circle's colour: ``shortText`` with Differentiate
    /// Without Color on a tinted level, else `nil` (P3 has no colour to miss).
    public func cueText(differentiateWithoutColor: Bool) -> String? {
        differentiateWithoutColor && tint != nil ? shortText : nil
    }
}

/// The priority colours that are not system colours (owner decision of 2026-12-10). Pure,
/// so their contrast is tested on Linux.
///
/// System orange is 2.31:1 on white, too light for the priority 2 circle, a graphical
/// object that needs 3:1. Light mode uses #B34700 instead (5.50:1 on white, 4.93:1 on
/// the grouped background), the same as the light ``StatusPalette`` attention tint.
/// Dark mode keeps system orange, which stays above 3:1 on the dark backgrounds.
public enum PriorityPalette {
    /// Priority 2 in light mode.
    public static let orangeLight = SRGBColor(hex: 0xB34700)
    /// System orange in dark mode, as the system draws it.
    public static let orangeDark = SRGBColor(hex: 0xFF9F0A)
    /// The opacity of an open tinted circle's inner fill.
    public static let innerFillOpacity = 0.15
    /// The dark backgrounds a circle sits on: system, secondary and tertiary background.
    public static let darkBackgrounds: [SRGBColor] = [
        SRGBColor(hex: 0x000000), SRGBColor(hex: 0x1C1C1E), SRGBColor(hex: 0x2C2C2E),
    ]
}
