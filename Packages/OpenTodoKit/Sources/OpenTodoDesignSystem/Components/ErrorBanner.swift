#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

/// Says what went wrong and what the user can do, for every ``AppError`` case, with
/// the messages and actions of docs/design.md (see ``ErrorPresentation``).
///
/// Sits in the content area above the list, so the list (and the user's input)
/// stays visible. It uses a semantic fill, not glass: glass belongs to the control
/// layer (docs/design.md "Visual language" and "Not allowed").
///
/// The symbol uses the attention tint (``StatusTint``), which keeps its contrast in
/// light mode; details use the secondary text token (4.5:1, docs/ux-concept.md §4.3).
///
/// A problem with what the device keeps of the account (``StorageNotice``) uses the same
/// banner (``init(_:onAction:)-(StorageNotice,_)``).
public struct ErrorBanner: View {
    private let makePresentation: (Locale) -> ErrorPresentation
    private let onAction: (ErrorAction) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The symbol's column, as wide as the widest error symbol at this text size.
    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = IconColumn.width

    /// - Parameters:
    ///   - error: The classified error.
    ///   - context: Where it is shown (``ErrorContext``): the sign-in flow words some
    ///     errors differently.
    ///   - onAction: Called with the action the user picked.
    public init(_ error: AppError, context: ErrorContext = .app, onAction: @escaping (ErrorAction) -> Void) {
        makePresentation = { ErrorPresentation(error, context: context, locale: $0) }
        self.onAction = onAction
    }

    /// - Parameters:
    ///   - notice: The storage problem to tell the user about.
    ///   - onAction: Called with `.retry` when the user asks to try again.
    public init(_ notice: StorageNotice, onAction: @escaping (ErrorAction) -> Void) {
        makePresentation = { ErrorPresentation(notice, locale: $0) }
        self.onAction = onAction
    }

    /// - Parameters:
    ///   - reason: Why the account has to sign in again.
    ///   - onAction: Called with `.signIn` when the user asks to.
    public init(signInAgain reason: SignInAgainReason, onAction: @escaping (ErrorAction) -> Void) {
        makePresentation = { ErrorPresentation(signInAgain: reason, locale: $0) }
        self.onAction = onAction
    }

    public var body: some View {
        let presentation = makePresentation(locale)
        VStack(alignment: .leading, spacing: Spacing.m) {
            // The symbol in a column of fixed width, so the text starts at the same place
            // for every error (design review E-3). Not a `Label`: in a list row it takes
            // the list's own icon column. At accessibility text sizes the symbol sits above
            // the text, which keeps the banner's whole width and never breaks inside a word
            // ("geschützt", "Cloudflare").
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.s))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.m))
            layout {
                Image(systemName: presentation.symbolName)
                    .foregroundStyle(StatusTint(.attention))
                    .font(.headline)
                    .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : symbolWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(verbatim: presentation.title)
                        .font(.headline)
                    if let message = presentation.message {
                        Text(verbatim: message)
                            .font(.subheadline)
                    }
                    ForEach(presentation.details, id: \.self) { detail in
                        Text(verbatim: detail)
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)

            if !presentation.actions.isEmpty {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.s))
                    : AnyLayout(HStackLayout(spacing: Spacing.s))
                layout {
                    ForEach(presentation.actions) { action in
                        Button(action.title(locale: locale)) { onAction(action) }
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
        .statusBannerSurface()
        .accessibilityElement(children: .contain)
    }
}
#endif
