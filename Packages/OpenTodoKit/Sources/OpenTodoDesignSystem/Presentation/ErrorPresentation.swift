import Foundation
import OpenTodoModel

/// Something the user can do about an error. The screen that shows the error decides
/// what each action does (for example which sign-in flow ``signIn`` starts, based on
/// the error).
public enum ErrorAction: String, Hashable, Sendable, CaseIterable, Identifiable {
    /// Try the failed operation again.
    case retry
    /// Sign in (Cloudflare Access login, or the OpenTodo token, depending on the error).
    case signIn
    /// Enter a Cloudflare Access service token instead of signing in.
    case useServiceToken
    /// Sign in to Cloudflare Access with a different account.
    case signInWithAnotherAccount
    /// Paste the OpenTodo API token again.
    case pasteTokenAgain

    public var id: String { rawValue }

    /// The button title in `locale`'s language.
    public func title(locale: Locale = .current) -> String {
        let text = Localizer(locale: locale)
        switch self {
        case .retry: return text(.retry)
        case .signIn: return text(.signIn)
        case .useServiceToken: return text(.useServiceToken)
        case .signInWithAnotherAccount: return text(.signInWithAnotherAccount)
        case .pasteTokenAgain: return text(.pasteTokenAgain)
        }
    }
}

/// Where an error is shown, where that changes its words.
public enum ErrorContext: Hashable, Sendable {
    /// A signed-in screen: the user's data and changes are on this device.
    case app
    /// The sign-in flow: nothing is on the device yet, so nothing waits to sync.
    case signIn
    /// The sign-in flow before its token step: like ``signIn``, and no API token was entered
    /// yet, so no error can be about one.
    case signInBeforeToken
}

/// The message and actions for an ``AppError``, as docs/design.md defines them
/// ("Sign in" failure table and "States every screen must handle"). Pure, so it is
/// tested on Linux. ``ErrorBanner`` shows it; other screens may lay it out themselves.
///
/// Nothing here contains credentials, hostnames or task content: only the texts, the
/// server and minimum versions, an HTTP status, a Cloudflare Ray ID and a number of
/// unsent changes.
public struct ErrorPresentation: Hashable, Sendable {
    /// The headline, for example "Your server isn't reachable right now".
    public var title: String
    /// One or two sentences on what happened to the user's data or what to do.
    public var message: String?
    /// Short facts for support: versions, HTTP status, Cloudflare Ray ID.
    public var details: [String]
    /// The actions to offer, most important first.
    public var actions: [ErrorAction]
    /// SF Symbol name for the banner's icon.
    public var symbolName: String

    public init(
        title: String,
        message: String? = nil,
        details: [String] = [],
        actions: [ErrorAction] = [],
        symbolName: String
    ) {
        self.title = title
        self.message = message
        self.details = details
        self.actions = actions
        self.symbolName = symbolName
    }

    /// The message and action for a problem with what the device keeps of the account
    /// (``StorageNotice``): what happened to the sign-in and the data, and "Retry" where
    /// trying again can change something.
    public init(_ notice: StorageNotice, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        let actions: [ErrorAction] = notice.canRetry ? [.retry] : []
        switch notice {
        case .storeUnavailable:
            self.init(title: text(.storeUnavailableTitle), message: text(.storeUnavailableMessage),
                      actions: actions, symbolName: "externaldrive.badge.exclamationmark")
        case .credentialsUnavailable:
            self.init(title: text(.credentialsUnavailableTitle), message: text(.credentialsUnavailableMessage),
                      actions: actions, symbolName: "lock.slash")
        case .signOutInterrupted:
            self.init(title: text(.signOutInterruptedTitle), message: text(.signOutInterruptedMessage),
                      actions: actions, symbolName: "person.crop.circle.badge.exclamationmark")
        case .signOutUnfinished:
            self.init(title: text(.signOutUnfinishedTitle), message: text(.signOutUnfinishedMessage),
                      actions: actions, symbolName: "trash.slash")
        case .signingProblem:
            self.init(title: text(.signingProblemTitle), message: text(.signingProblemMessage),
                      actions: actions, symbolName: "key.slash")
        case .signInNotSaved:
            self.init(title: text(.signInNotSavedTitle), message: text(.signInNotSavedMessage),
                      actions: actions, symbolName: "key.slash")
        }
    }

    /// "Sign in again" (``SignInAgainReason``): an ended Access session and a rejected token as
    /// the errors they are, and an account whose encryption has to be confirmed again in words of
    /// its own, because its token may still work (issue #81).
    public init(signInAgain reason: SignInAgainReason, locale: Locale = .current) {
        switch reason {
        case .accessExpired: self.init(AppError.accessExpired, locale: locale)
        case .tokenRejected: self.init(AppError.expired, locale: locale)
        case .encryptionUnconfirmed:
            let text = Localizer(locale: locale)
            self.init(title: text(.signInAgainTitle), message: text(.encryptionUnconfirmedMessage),
                      actions: [.signIn], symbolName: "person.badge.key")
        }
    }

    /// What the app shows instead of an account's content while its database cannot be used
    /// (``DatabaseUnavailable``, issue #28): which of the three it is, that the user is
    /// still signed in and nothing was deleted, and "Retry". The unsent changes are named
    /// only when the database itself reported them and there are any; an unknown number
    /// says nothing instead of guessing.
    public init(_ unavailable: DatabaseUnavailable, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        var details: [String] = []
        if let count = unavailable.unsentChangeCount, count > 0 {
            details.append(count == 1 ? text(.databaseUnsentChange) : text(.databaseUnsentChanges, count))
        }
        switch unavailable.problem {
        case .openFailed:
            self.init(title: text(.databaseOpenFailedTitle), message: text(.databaseOpenFailedMessage),
                      details: details, actions: [.retry], symbolName: "externaldrive.badge.exclamationmark")
        case .migrationFailed:
            self.init(title: text(.databaseMigrationFailedTitle), message: text(.databaseMigrationFailedMessage),
                      details: details, actions: [.retry], symbolName: "externaldrive.badge.exclamationmark")
        case .newerSchema:
            self.init(title: text(.databaseNewerSchemaTitle), message: text(.databaseNewerSchemaMessage),
                      details: details, actions: [.retry], symbolName: "arrow.up.circle")
        }
    }

    /// - Parameter context: Where the error is shown. Offline during the sign-in asks
    ///   for the internet instead of promising a sync (design review E-5). Before the token
    ///   step, a refused request names the server address and never a token.
    public init(_ error: AppError, context: ErrorContext = .app, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        if context == .signInBeforeToken, error.concernsAPIToken {
            self.init(title: text(.requestRefusedTitle), message: text(.requestRefusedMessage),
                      actions: [.retry], symbolName: "exclamationmark.triangle")
            return
        }
        switch error {
        case .offline:
            self.init(title: text(.offlineTitle),
                      message: text(context == .app ? .offlineMessage : .offlineSignInMessage),
                      actions: [.retry], symbolName: "wifi.slash")
        case .certificate:
            self.init(title: text(.certificateTitle), message: text(.certificateMessage),
                      actions: [.retry], symbolName: "lock.trianglebadge.exclamationmark")
        case .tunnelUnavailable:
            self.init(title: text(.unreachableTitle), message: text(.localDataKept),
                      actions: [.retry], symbolName: "server.rack")
        case .timeout:
            self.init(title: text(.timeoutTitle), message: text(.changesKept),
                      actions: [.retry], symbolName: "hourglass")
        case .accessGate:
            self.init(title: text(.accessGateTitle), message: text(.accessGateMessage),
                      actions: [.signIn, .useServiceToken], symbolName: "lock.shield")
        case .accessExpired:
            self.init(title: text(.signInAgainTitle), message: text(.accessExpiredMessage),
                      actions: [.signIn], symbolName: "person.badge.key")
        case .accessDenied:
            self.init(title: text(.accessDeniedTitle),
                      actions: [.signInWithAnotherAccount], symbolName: "person.crop.circle.badge.xmark")
        case .challenge:
            self.init(title: text(.challengeTitle), message: text(.challengeMessage),
                      actions: [.retry], symbolName: "hand.raised")
        case .unauthorized:
            self.init(title: text(.unauthorizedTitle), message: text(.unauthorizedMessage),
                      actions: [.pasteTokenAgain], symbolName: "key")
        case .expired:
            self.init(title: text(.signInAgainTitle), message: text(.tokenExpiredMessage),
                      actions: [.signIn], symbolName: "person.badge.key")
        case .insufficientScope:
            self.init(title: text(.insufficientScopeTitle), message: text(.insufficientScopeMessage),
                      actions: [.pasteTokenAgain], symbolName: "key")
        case .rateLimited:
            self.init(title: text(.rateLimitedTitle), message: text(.rateLimitedMessage),
                      actions: [.retry], symbolName: "tortoise")
        case let .server(statusCode):
            self.init(title: text(.serverErrorTitle), message: text(.changesKept),
                      details: [text(.httpStatus, statusCode)],
                      actions: [.retry], symbolName: "exclamationmark.triangle")
        case let .contract(serverVersion, minimumVersion):
            var details: [String] = []
            if let serverVersion { details.append(text(.serverVersion, serverVersion)) }
            if let minimumVersion { details.append(text(.minimumVersion, minimumVersion)) }
            if minimumVersion != nil {
                self.init(title: text(.unsupportedVersionTitle), message: text(.unsupportedVersionMessage),
                          details: details, symbolName: "arrow.up.circle")
            } else {
                self.init(title: text(.unreadableResponseTitle), message: text(.unreadableResponseMessage),
                          details: details, symbolName: "questionmark.diamond")
            }
        }
        if let ray = error.cfRay {
            details.append(text(.rayID, ray))
        }
    }
}
