import Foundation

#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

/// A task's notes, formatted for reading (issue #391): headings, bold and italic text,
/// code, links, bullet and numbered lists, checklists, quotes, code blocks and rules
/// (``NotesMarkdown``). The task detail shows this while the notes are not being edited;
/// the editor shows the raw text.
///
/// - Text takes the surrounding font and foreground style, and every text size.
/// - A word wider than its line (a heading at the largest text size) is hyphenated by the
///   rules of the environment's language, as the other components' texts are
///   (issue #428: a German heading was broken by another language's rules,
///   "Wochenen-dausflug").
/// - Links open in the browser (or Mail). A link to another app is a link only when the
///   account's list allows it, and opens through ``AppLinkActions``, which asks first (issue
///   #120). Nothing else is a link, and nothing else is ever opened from here.
/// - VoiceOver reads headings as headings and links as links; a list's bullet is not
///   read, its number is, and a checklist's box says "Checked" or "Not checked". The boxes
///   are shown, not changed.
public struct FormattedNotes: View {
    private let markdown: NotesMarkdown

    @Environment(\.locale) private var locale
    @Environment(\.appLinks) private var appLinks

    public init(_ markdown: NotesMarkdown) {
        self.markdown = markdown
    }

    public var body: some View {
        NotesBlocks(blocks: markdown.blocks)
            .typesettingLanguage(locale.language)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The runs only carry allowed links; this holds whatever the text holds.
            .environment(\.openURL, appLinks.openURLAction)
    }
}

/// Blocks under each other; a quote holds blocks again.
private struct NotesBlocks: View {
    let blocks: [NotesMarkdown.Block]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                NotesBlock(block: block)
            }
        }
    }
}

private struct NotesBlock: View {
    let block: NotesMarkdown.Block

    @Environment(\.locale) private var locale
    @Environment(\.appLinks.settings) private var appLinks
    /// One level of a nested list, growing with the text size.
    @ScaledMetric(relativeTo: .body) private var indent: CGFloat = Spacing.l

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(NotesMarkdown.attributedText(text, appLinks: appLinks))
                .font(Self.headingFont(level))
                // The label colour, whatever quieter style the notes around it have.
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(NotesMarkdown.attributedText(text, appLinks: appLinks))
                .fixedSize(horizontal: false, vertical: true)
        case .listItem(let item):
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                marker(item.marker)
                Text(NotesMarkdown.attributedText(item.text, appLinks: appLinks))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(item.depth) * indent)
        case .quote(let blocks):
            HStack(alignment: .top, spacing: Spacing.s) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.tertiary)
                    .frame(width: 3)
                    .accessibilityHidden(true)
                NotesBlocks(blocks: blocks)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let code):
            Text(verbatim: code)
                .font(.callout.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.s)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.small))
        case .rule:
            Divider()
        }
    }

    @ViewBuilder
    private func marker(_ marker: NotesMarkdown.Marker) -> some View {
        switch marker {
        case .bullet:
            Text(verbatim: "•")
                .accessibilityHidden(true)
        case .number(let number):
            Text(verbatim: "\(number).")
                .monospacedDigit()
        case .checkbox(let isChecked):
            Image(systemName: isChecked ? "checkmark.square" : "square")
                .accessibilityLabel(
                    Text(verbatim: Localizer(locale: locale)(isChecked ? .notesChecked : .notesUnchecked)))
        }
    }

    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title3.weight(.semibold)
        case 2: .headline
        default: .body.weight(.semibold)
        }
    }
}

/// What stands in place of an end-to-end encrypted title or note in the task detail
/// (issue #401): a lock and "Encrypted note" or "Encrypted title". This client cannot
/// decrypt, and the ciphertext is never shown or read out.
///
/// Each placeholder has the colour of what it stands for (issue #428,
/// ``EncryptedValuePlaceholder/isProminent``): the title's is the label colour, as a title
/// is and as a task row shows "Encrypted title" (``TaskTitlePresentation``); the note's is
/// the quieter colour of notes.
public struct EncryptedValueLabel: View {
    private let value: EncryptedValuePlaceholder

    @Environment(\.locale) private var locale

    public init(_ value: EncryptedValuePlaceholder) {
        self.value = value
    }

    public var body: some View {
        Label {
            Text(verbatim: value.text(locale: locale))
        } icon: {
            Image(systemName: "lock")
        }
        .foregroundStyle(value.isProminent ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.secondaryText))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Attributed text

// Foundation on Linux has no presentation intents, so this is for Apple platforms only;
// the runs it reads are tested everywhere.
extension NotesMarkdown {
    /// `runs` as one attributed text: emphasis as presentation intents (which SwiftUI's
    /// `Text` draws and VoiceOver reads) and each link on its run. Only links that passed
    /// ``linkURL(_:)`` and links to apps that `appLinks` allows become tappable; the latter
    /// only through ``AppLinkActions`` (``AppLink/inAppURL``).
    public static func attributedText(_ runs: [Inline], appLinks: AppLinkSettings = .none) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var part = AttributedString(run.text)
            var intent: InlinePresentationIntent = []
            if run.style.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if run.style.contains(.italic) { intent.insert(.emphasized) }
            if run.style.contains(.code) { intent.insert(.code) }
            if run.style.contains(.strikethrough) { intent.insert(.strikethrough) }
            if !intent.isEmpty { part.inlinePresentationIntent = intent }
            if let link = run.link {
                part.link = link
            } else if let link = run.appLink, appLinks.allows(link) {
                part.link = link.inAppURL
            }
            result.append(part)
        }
        return result
    }
}

extension FormattedNotes {
    /// The name of the VoiceOver action that opens the notes for editing ("Edit Notes").
    public static func editActionName(locale: Locale) -> String {
        Localizer(locale: locale)(.notesEdit)
    }
}
#endif

extension EncryptedValuePlaceholder {
    /// "Encrypted title" or "Encrypted note" in the language of `locale`.
    public func text(locale: Locale) -> String {
        Localizer(locale: locale)(self == .title ? .titleEncrypted : .notesEncrypted)
    }
}

/// The values of a task that can be end-to-end encrypted and have a placeholder.
public enum EncryptedValuePlaceholder: Sendable, CaseIterable {
    case title, notes

    /// Whether the placeholder is drawn in the label colour, like the value it stands for
    /// (issue #428): a title is, in the task detail as in a task row; a note is not.
    public var isProminent: Bool {
        switch self {
        case .title: true
        case .notes: false
        }
    }
}
