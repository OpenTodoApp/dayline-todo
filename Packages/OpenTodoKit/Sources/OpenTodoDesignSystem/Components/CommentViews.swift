#if canImport(SwiftUI) && !os(watchOS)
// Not on the Watch, which shows no comments (issue #159).
import Foundation
import OpenTodoModel
import SwiftUI

/// One comment in a task's thread (issue #159): the author, the time, and the Markdown
/// text, or "Comment deleted" in place of a deleted one (``CommentPresentation``). A reply
/// is indented under its thread's first comment. A comment of this device that the server
/// does not have yet says so below its text (`status`).
///
/// The screen puts one row per comment in its list or form, and adds Delete for the user's
/// own comments (a swipe action and a context menu).
///
/// The author's picture or initials go before the name (`avatar`, issue #397); the name and
/// the role stay in words, so the row reads the same without a picture.
///
/// VoiceOver reads the row as one element, the Markdown as plain text. Each link in the
/// text is a named action of the row ("Open Link: the docs", audit H-12), so links stay
/// reachable although the text is not an element of its own.
///
/// A comment can come from anyone who shares the project, so its links follow the rules of
/// notes (issue #120): web and mail addresses open, a link to another app only when the
/// account's list allows it and through ``AppLinkActions``, and any other link is text.
public struct CommentRow<Avatar: View>: View {
    private let comment: TaskComment
    private let isReply: Bool
    private let accountID: String?
    private let memberName: String?
    private let memberRole: String?
    private let now: Date
    private let status: String?
    private let avatar: Avatar

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.openURL) private var openURL
    @Environment(\.appLinks) private var appLinks

    /// - Parameters:
    ///   - comment: The comment.
    ///   - isReply: The comment replies to another one in its thread.
    ///   - accountID: The signed-in account's server ID, for "You".
    ///   - memberName: The author's name, when the screen knows the account's members.
    ///   - memberRole: The author's role in the task's project, in the viewer's language.
    ///   - now: The current time, for "Today" and "Yesterday".
    ///   - status: "Sending…" or "Not sent yet" for a comment of this device the server
    ///     does not have yet.
    ///   - avatar: The author's picture or initials, before the name; hidden from
    ///     VoiceOver, which reads the name.
    public init(
        _ comment: TaskComment, isReply: Bool = false, accountID: String?, memberName: String? = nil,
        memberRole: String? = nil, now: Date, status: String? = nil, @ViewBuilder avatar: () -> Avatar
    ) {
        self.comment = comment
        self.isReply = isReply
        self.accountID = accountID
        self.memberName = memberName
        self.memberRole = memberRole
        self.now = now
        self.status = status
        self.avatar = avatar()
    }

    public var body: some View {
        let presentation = CommentPresentation(
            comment, isReply: isReply, accountID: accountID, memberName: memberName, memberRole: memberRole, now: now,
            calendar: calendar, locale: locale)
        // Parsed once: shown, read and searched for links.
        let markdown =
            presentation.isPlaceholder
            ? nil : CommentMarkdown.text(presentation.body, appLinks: appLinks.settings)
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    author(presentation)
                    Spacer(minLength: 0)
                    time(presentation)
                }
                VStack(alignment: .leading, spacing: 2) {
                    author(presentation)
                    time(presentation)
                }
            }
            if let markdown {
                Text(markdown)
                    .textSelection(.enabled)
                    .environment(\.openURL, appLinks.openURLAction)
            } else {
                Text(verbatim: presentation.body)
                    .italic()
                    .foregroundStyle(.secondaryText)
            }
            if let status {
                Text(verbatim: status)
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, isReply ? 20 : 0)
        .overlay(alignment: .leading) {
            if isReply {
                Capsule()
                    .fill(.separator)
                    .frame(width: 2)
                    .padding(.leading, 6)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel(presentation, markdown: markdown)))
        .accessibilityActions {
            if let markdown {
                ForEach(CommentMarkdown.links(in: markdown)) { link in
                    Button(link.actionName(locale: locale)) { open(link.url) }
                }
            }
        }
    }

    /// What activating the link in the text does.
    private func open(_ url: URL) {
        switch appLinks.target(of: url) {
        case let .system(url): openURL(url)
        case let .app(link): appLinks.open(link)
        case .nothing: break
        }
    }

    /// The row for VoiceOver: the presentation's label with the Markdown read as text,
    /// then the sending status.
    private func accessibilityLabel(_ presentation: CommentPresentation, markdown: AttributedString?) -> String {
        let label =
            markdown.map { presentation.accessibilityLabel(readingBodyAs: String($0.characters)) }
            ?? presentation.accessibilityLabel
        return [label, status].compactMap { $0 }.joined(separator: ", ")
    }

    /// The picture or initials, the name, and the role in secondary style after it.
    private func author(_ presentation: CommentPresentation) -> some View {
        HStack(alignment: .center, spacing: 6) {
            avatar
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: presentation.author)
                    .font(.subheadline.weight(.semibold))
                if let role = presentation.role {
                    Text(verbatim: role)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                }
            }
        }
    }

    @ViewBuilder
    private func time(_ presentation: CommentPresentation) -> some View {
        if let time = presentation.time {
            Text(verbatim: time)
                .font(.footnote)
                .foregroundStyle(.secondaryText)
        }
    }
}

/// A comment's Markdown as the row shows it and VoiceOver reads it (audit H-12).
enum CommentMarkdown {
    /// Inline Markdown (emphasis, code, links); the text as typed when it does not parse.
    /// Block syntax (lists, headings) stays as written, with its line breaks.
    ///
    /// Only web and mail links and links to apps that `appLinks` allows stay links. The
    /// parser makes a link of every address, whatever its scheme, and would hand it to the
    /// system as it is.
    static func text(_ body: String, appLinks: AppLinkSettings = .none) -> AttributedString {
        var text = parsed(body)
        // The links to apps as notes read them: only "[text](address)", and judged by the
        // address as written. The parser has percent-encoded hidden characters by now.
        lazy var written = Set(NotesMarkdown.inlines(body).compactMap(\.appLink))
        for (link, range) in text.runs[\.link] {
            guard let link, NotesMarkdown.linkURL(link.absoluteString) == nil else { continue }
            let app = AppLink(link.absoluteString).flatMap { written.contains($0) && appLinks.allows($0) ? $0 : nil }
            text[range].link = app?.inAppURL
        }
        return text
    }

    private static func parsed(_ body: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        return (try? AttributedString(markdown: body, options: options)) ?? AttributedString(body)
    }

    /// The text as VoiceOver reads it: what the row shows, without Markdown's marks and
    /// the links' addresses.
    static func spokenText(_ body: String) -> String {
        String(text(body).characters)
    }

    /// The links of the text, in reading order: Markdown links and bare addresses, which
    /// the row shows as links too. A link with emphasis in its text is one link.
    static func links(in body: String) -> [CommentLink] {
        links(in: text(body))
    }

    /// The links of text that is parsed already.
    static func links(in text: AttributedString) -> [CommentLink] {
        text.runs[\.link].compactMap { url, range in
            guard let url else { return nil }
            let words = String(text.characters[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            let offset = text.characters.distance(from: text.startIndex, to: range.lowerBound)
            let address = AppLink(inAppURL: url)?.address ?? url.absoluteString
            return CommentLink(id: offset, text: words.isEmpty ? address : words, url: url)
        }
    }
}

/// A link in a comment, for its VoiceOver action.
struct CommentLink: Identifiable, Hashable {
    /// Where the link starts in the shown text, counted in characters.
    let id: Int
    /// The link's text, as shown.
    let text: String
    let url: URL

    /// "Open Link: the docs".
    func actionName(locale: Locale) -> String {
        Localizer(locale: locale)(.commentOpenLink, text)
    }
}

extension CommentRow where Avatar == EmptyView {
    /// A row without a picture: the author is named in words only.
    public init(
        _ comment: TaskComment, isReply: Bool = false, accountID: String?, memberName: String? = nil,
        memberRole: String? = nil, now: Date, status: String? = nil
    ) {
        self.init(
            comment, isReply: isReply, accountID: accountID, memberName: memberName, memberRole: memberRole, now: now,
            status: status
        ) {
            EmptyView()
        }
    }
}

/// The field for a new comment (issue #159): a growing text field and Send. Send is
/// enabled only while the text has words and fits the server's limit; under the field it
/// says when the text is too long, or why nothing can be written here (`unavailable`), or
/// a `notice` such as "Your comment wasn't accepted by the server."
public struct CommentComposer: View {
    @Binding private var text: String
    private let canSend: Bool
    private let unavailable: String?
    private let notice: String?
    private let onSend: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// - Parameters:
    ///   - text: The comment being typed; owned by the caller, so it survives a failure.
    ///   - canSend: Send is possible (the caller's model decides).
    ///   - unavailable: Why no comment can be written here; hides the field.
    ///   - notice: A message under the field.
    ///   - onSend: Called when the user sends.
    public init(
        text: Binding<String>, canSend: Bool, unavailable: String? = nil, notice: String? = nil,
        onSend: @escaping () -> Void
    ) {
        _text = text
        self.canSend = canSend
        self.unavailable = unavailable
        self.notice = notice
        self.onSend = onSend
    }

    public var body: some View {
        let strings = CommentThreadText(locale: locale)
        if let unavailable {
            Text(verbatim: unavailable)
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 8) {
                    field(placeholder: strings.placeholder)
                    Button(action: send) {
                        Label(strings.send, systemImage: "arrow.up")
                            .onAccentLabel()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("comment-send")
                }
                if CommentText.isTooLong(text) {
                    message(strings.tooLong)
                } else if let notice {
                    message(notice)
                }
            }
        }
    }

    /// The text field. Its prompt is one line and truncates at the accessibility text
    /// sizes ("Add a com…"), so there the placeholder is a text of its own under the
    /// field, which wraps, and the prompt is empty (without a prompt, iOS shows the label
    /// as one, truncated again). The label stays for VoiceOver.
    private func field(placeholder: String) -> some View {
        let wrapsPlaceholder = dynamicTypeSize.isAccessibilitySize
        return ZStack(alignment: .topLeading) {
            if wrapsPlaceholder && text.isEmpty {
                Text(verbatim: placeholder)
                    // An enabled field's cue, readable like the other prompts (issue #413).
                    .foregroundStyle(Color.readablePrompt)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            TextField(
                text: $text,
                prompt: Text(verbatim: wrapsPlaceholder ? "" : placeholder).foregroundColor(.readablePrompt),
                axis: .vertical
            ) {
                Text(verbatim: placeholder)
            }
            .labelsHidden()
            .lineLimit(1...6)
            .accessibilityIdentifier("comment-field")
        }
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func send() {
        guard canSend else { return }
        onSend()
    }
}
#endif
