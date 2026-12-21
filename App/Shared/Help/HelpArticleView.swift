import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

/// The bundled help for the interface language. Each language is read once.
@MainActor
enum AppHelp {
    private static var libraries: [HelpLanguage: HelpLibrary] = [:]

    /// English when the language's files can't be read, and `nil` when the app's bundle is
    /// damaged; `HelpGuideTests` keeps the files readable.
    static func library(for locale: Locale) -> HelpLibrary? {
        let language = HelpLanguage(locale: locale)
        if let library = libraries[language] { return library }
        let library = (try? HelpLibrary.bundled(language)) ?? (try? HelpLibrary.bundled(.english))
        libraries[language] = library
        return library
    }
}

/// One help article (docs/help/README.md), drawn natively from its Markdown: the same view
/// on iPhone and in the Mac's help window. Every text follows the text size. Links to other
/// articles open here, all others in the browser.
struct HelpArticleView: View {
    let article: HelpArticle
    let library: HelpLibrary
    /// Shows another article of the library.
    let open: (HelpArticle.ID) -> Void

    @ScaledMetric(relativeTo: .body) private var readableWidth: CGFloat = 640

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.l) {
                header
                ForEach(Array(article.blocks.enumerated()), id: \.offset) { _, block in
                    HelpBlockView(block: block)
                }
                if let next = library.next(after: article.id) {
                    Divider()
                        .padding(.top, Spacing.s)
                    nextArticle(next)
                }
            }
            .frame(maxWidth: readableWidth, alignment: .leading)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.xl)
            .frame(maxWidth: .infinity)
            #if os(macOS)
            .textSelection(.enabled)
            #endif
        }
        // A new article starts at its top.
        .id(article.id)
        .environment(
            \.openURL,
            OpenURLAction { url in
                guard let target = library.article(linkedBy: url) else { return .systemAction }
                open(target.id)
                return .handled
            }
        )
        .accessibilityIdentifier("help-article-\(article.id)")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(verbatim: article.title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("help-article-title")
            HelpText(article.summary)
                .font(.title3)
                .foregroundStyle(.secondaryText)
            HelpDevices(devices: article.devices)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func nextArticle(_ next: HelpArticle) -> some View {
        Button {
            open(next.id)
        } label: {
            HStack(spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text("Next article", tableName: "Help")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                    Text(verbatim: next.title)
                        .font(.headline)
                        .foregroundStyle(.accentText)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: Spacing.s)
                Image(systemName: "chevron.forward")
                    .foregroundStyle(.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("help-next")
    }
}

/// The devices an article is about.
private struct HelpDevices: View {
    let devices: [HelpDevice]

    var body: some View {
        // Side by side when they fit, else below each other (large text).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.l) { labels }
            VStack(alignment: .leading, spacing: Spacing.xs) { labels }
        }
        .font(.footnote)
        .foregroundStyle(.secondaryText)
        .accessibilityElement(children: .combine)
    }

    private var labels: some View {
        ForEach(devices, id: \.self) { device in
            Label {
                Text(verbatim: device.name)
            } icon: {
                Image(systemName: device.symbol)
            }
        }
    }
}

extension HelpDevice {
    /// Apple's product names, the same in every language.
    fileprivate var name: String {
        switch self {
        case .iPhone: "iPhone"
        case .mac: "Mac"
        case .watch: "Apple Watch"
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .iPhone: "iphone"
        case .mac: "macbook"
        case .watch: "applewatch"
        }
    }
}

// MARK: - Blocks

private struct HelpBlockView: View {
    let block: HelpBlock

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The column of bullets and step numbers.
    @ScaledMetric(relativeTo: .body) private var markerWidth: CGFloat = 22

    var body: some View {
        Group {
            switch block {
            case let .heading(text):
                HelpText(text)
                    .font(.title2.weight(.semibold))
                    .padding(.top, Spacing.s)
                    .accessibilityAddTraits(.isHeader)
            case let .paragraph(text):
                HelpText(text)
            case let .bullets(items):
                list(items) { _ in "•" }
            case let .steps(items):
                list(items) { "\($0 + 1)." }
            case let .shortcuts(rows):
                shortcuts(rows)
            case let .callout(kind, text):
                callout(kind, text)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func list(_ items: [String], marker: @escaping (Int) -> String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    Text(verbatim: marker(index))
                        .monospacedDigit()
                        .foregroundStyle(.secondaryText)
                        .frame(minWidth: markerWidth, alignment: .leading)
                        // "Bullet" before every line says nothing; a step's number does.
                        .accessibilityHidden(marker(index) == "•")
                    HelpText(item)
                }
            }
        }
    }

    /// A row per shortcut: the action, and its keys at the trailing edge. At accessibility
    /// text sizes the keys are below the action.
    private func shortcuts(_ rows: [HelpBlock.Shortcut]) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.xs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.l))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                layout {
                    HelpText(row.action)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HelpText(row.keys)
                        .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                }
                .padding(.vertical, Spacing.s)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, Spacing.m)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: Radius.medium))
    }

    private func callout(_ kind: HelpBlock.Callout, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Image(systemName: kind.symbol)
                .foregroundStyle(.accentText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                kind.title
                    .font(.headline)
                HelpText(text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Spacing.m)
        .background(.tint.opacity(0.1), in: .rect(cornerRadius: Radius.medium))
    }
}

extension HelpBlock.Callout {
    fileprivate var title: Text {
        switch self {
        case .tip: Text("Tip", tableName: "Help")
        case .note: Text("Note", tableName: "Help")
        case .important: Text("Important", tableName: "Help")
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .tip: "lightbulb"
        case .note: "info.circle"
        case .important: "exclamationmark.triangle"
        }
    }
}

/// A help text with its bold labels, keys and links. Links are underlined, so they don't
/// depend on colour. VoiceOver hears the names of keys ("Command N").
struct HelpText: View {
    private let source: String

    @Environment(\.locale) private var locale

    init(_ source: String) {
        self.source = source
    }

    var body: some View {
        let text = Text(Self.attributed(source))
        // A replaced label would hide a link from VoiceOver, so those texts keep theirs.
        if !source.contains("]("), let spoken = HelpKeys.spoken(source, in: HelpLanguage(locale: locale)) {
            text.accessibilityLabel(Text(verbatim: spoken))
        } else {
            text
        }
    }

    static func attributed(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var text = try? AttributedString(markdown: source, options: options) else {
            return AttributedString(source)
        }
        for range in text.runs.filter({ $0.link != nil }).map(\.range) {
            text[range].underlineStyle = .single
        }
        return text
    }
}

// MARK: - List rows

/// An article in the list: its title and what it is for, or the text a search found.
struct HelpArticleRow: View {
    let article: HelpArticle
    let detail: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(verbatim: article.title)
                HelpText(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
            }
        } icon: {
            Image(systemName: article.symbol)
                .foregroundStyle(.accentText)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Shown instead of the articles when the bundle has none.
struct HelpUnavailableView: View {
    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Help isn't available", tableName: "Help")
            } icon: {
                Image(systemName: "questionmark.circle")
            }
        } description: {
            Text("Install Dayline again to restore it.", tableName: "Help")
        }
    }
}
