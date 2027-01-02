import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// Every ``AppError`` case maps to the message and actions of docs/design.md.
@Suite("ErrorPresentation")
struct ErrorPresentationTests {
    static let english = Locale(identifier: "en_US")
    static let german = Locale(identifier: "de_DE")

    /// One value of every case. A new case without a mapping fails to compile in
    /// `ErrorPresentation`; this list makes sure each one is also tested.
    static let allCases: [AppError] = [
        .offline, .certificate, .tunnelUnavailable(), .timeout(), .accessGate, .accessExpired, .accessDenied(),
        .challenge(), .unauthorized, .expired, .rateLimited(), .server(statusCode: 500), .contract(),
    ]

    struct Expectation: Sendable, CustomTestStringConvertible {
        var error: AppError
        var title: String
        var actions: [ErrorAction]
        var testDescription: String { title }
    }

    static let expectations: [Expectation] = [
        // Wording from docs/design.md, flow 1 failure table and the states table.
        Expectation(error: .offline, title: "You're offline", actions: [.retry]),
        Expectation(error: .tunnelUnavailable(), title: "Your server isn't reachable right now", actions: [.retry]),
        Expectation(error: .accessGate, title: "This server is protected by Cloudflare Access",
                    actions: [.signIn, .useServiceToken]),
        Expectation(error: .accessDenied(), title: "Your account doesn't have access to this server",
                    actions: [.signInWithAnotherAccount]),
        Expectation(error: .challenge(), title: "Cloudflare is blocking the app", actions: [.retry]),
        Expectation(error: .unauthorized, title: "This token isn't valid", actions: [.pasteTokenAgain]),
        Expectation(error: .accessExpired, title: "Sign in again", actions: [.signIn]),
        Expectation(error: .expired, title: "Sign in again", actions: [.signIn]),
        // Not worded in the brief (see the PR's open questions).
        Expectation(error: .certificate, title: "Can't connect to your server securely", actions: [.retry]),
        Expectation(error: .timeout(), title: "Your server is taking too long to respond", actions: [.retry]),
        Expectation(error: .rateLimited(retryAfter: 30), title: "Too many requests right now", actions: [.retry]),
        Expectation(error: .server(statusCode: 502), title: "Your server ran into a problem", actions: [.retry]),
        Expectation(error: .contract(serverVersion: "1.15.0", minimumVersion: "1.16.0"),
                    title: "This server version isn't supported", actions: []),
        Expectation(error: .contract(), title: "The server's response couldn't be read", actions: []),
    ]

    @Test("Title and actions per case", arguments: expectations)
    func mapping(_ expected: Expectation) {
        let presentation = ErrorPresentation(expected.error, locale: Self.english)
        #expect(presentation.title == expected.title)
        #expect(presentation.actions == expected.actions)
        #expect(!presentation.symbolName.isEmpty)
    }

    @Test("Every case is covered by an expectation")
    func everyCaseCovered() {
        func kind(_ error: AppError) -> String { String(describing: error).prefix { $0 != "(" }.description }
        let covered = Set(Self.expectations.map { kind($0.error) })
        #expect(Set(Self.allCases.map(kind)) == covered)
    }

    @Test("Every case has German text, different from the English")
    func german() {
        for error in Self.allCases {
            let english = ErrorPresentation(error, locale: Self.english)
            let german = ErrorPresentation(error, locale: Self.german)
            #expect(german.title != english.title, "\(error)")
            #expect(german.actions == english.actions)
            #expect(german.message != nil || english.message == nil)
        }
        #expect(ErrorPresentation(.offline, locale: Self.german).title == "Du bist offline")
    }

    @Test("Expired access says which credential expired; input is kept")
    func expiredNamesTheCredential() throws {
        let access = try #require(ErrorPresentation(.accessExpired, locale: Self.english).message)
        let token = try #require(ErrorPresentation(.expired, locale: Self.english).message)
        #expect(access.contains("Cloudflare Access"))
        #expect(token.contains("OpenTodo token"))
        #expect(access.contains("Drafts and unsent changes are kept"))
        #expect(token.contains("Drafts and unsent changes are kept"))
    }

    @Test("Sign in again reads as the error of the credential that stopped working")
    func signInAgainNamesTheCredential() {
        for locale in [Self.english, Self.german] {
            #expect(ErrorPresentation(signInAgain: .accessExpired, locale: locale)
                == ErrorPresentation(.accessExpired, locale: locale))
            #expect(ErrorPresentation(signInAgain: .tokenRejected, locale: locale)
                == ErrorPresentation(.expired, locale: locale))
        }
    }

    @Test(
        "Unconfirmed encryption blames neither the token nor the Access session, in any language (issue #81)",
        arguments: LocalizationTests.languages.sorted())
    func encryptionUnconfirmed(language: String) throws {
        let locale = Locale(identifier: language)
        let presentation = ErrorPresentation(signInAgain: .encryptionUnconfirmed, locale: locale)
        let token = ErrorPresentation(.expired, locale: locale)
        let access = ErrorPresentation(.accessExpired, locale: locale)
        #expect(presentation.title == token.title)
        #expect(presentation.actions == [.signIn])
        #expect(presentation.details.isEmpty)
        // The other two name their credential in every language, this one names none.
        let message = try #require(presentation.message)
        #expect(token.message?.contains("OpenTodo") == true)
        #expect(access.message?.contains("Cloudflare") == true)
        #expect(!message.contains("OpenTodo") && !message.contains("Cloudflare"))
    }

    @Test("Unconfirmed encryption says what Dayline needs, and that the data is kept (issue #81)")
    func encryptionUnconfirmedWords() {
        #expect(ErrorPresentation(signInAgain: .encryptionUnconfirmed, locale: Self.english).message
            == "Dayline needs to confirm this account's encryption again. Your data on this device is kept.")
        #expect(ErrorPresentation(signInAgain: .encryptionUnconfirmed, locale: Self.german).message
            == "Dayline muss die Verschlüsselung dieses Kontos erneut bestätigen. "
            + "Deine Daten auf diesem Gerät bleiben erhalten.")
    }

    @Test("Tunnel down says local data stays")
    func tunnelKeepsLocalData() {
        #expect(ErrorPresentation(.tunnelUnavailable(), locale: Self.english).message
            == "Your local data stays on this device.")
    }

    @Test("The challenge banner carries the note for the server owner")
    func challengeNote() throws {
        let message = try #require(ErrorPresentation(.challenge(), locale: Self.english).message)
        #expect(message.contains("WAF skip rule"))
    }

    @Test("Versions are shown when known")
    func versions() {
        let both = ErrorPresentation(.contract(serverVersion: "1.15.0", minimumVersion: "1.16.0"), locale: Self.english)
        #expect(both.details == ["Server version: 1.15.0", "Minimum version: 1.16.0"])
        let german = ErrorPresentation(.contract(serverVersion: "1.15.0", minimumVersion: "1.16.0"), locale: Self.german)
        #expect(german.details == ["Serverversion: 1.15.0", "Mindestversion: 1.16.0"])
        let decodeOnly = ErrorPresentation(.contract(serverVersion: "1.16.0"), locale: Self.english)
        #expect(decodeOnly.title == "The server's response couldn't be read")
        #expect(decodeOnly.details == ["Server version: 1.16.0"])
        #expect(ErrorPresentation(.contract(), locale: Self.english).details.isEmpty)
    }

    @Test("HTTP status and Ray ID appear as details")
    func diagnostics() {
        #expect(ErrorPresentation(.server(statusCode: 503), locale: Self.english).details == ["HTTP status 503"])
        #expect(ErrorPresentation(.tunnelUnavailable(cfRay: "abc123"), locale: Self.english).details
            == ["Cloudflare Ray ID: abc123"])
        #expect(ErrorPresentation(.offline, locale: Self.english).details.isEmpty)
    }

    @Test("Offline during the sign-in asks for the internet; nothing waits to sync yet (design review E-5)")
    func offlineWhileSigningIn() {
        let signIn = ErrorPresentation(.offline, context: .signIn, locale: Self.english)
        #expect(signIn.title == "You're offline")
        #expect(signIn.message == "Connect to the internet to reach your server.")
        #expect(signIn.actions == [.retry])
        #expect(ErrorPresentation(.offline, context: .signIn, locale: Self.german).message
            == "Verbinde dich mit dem Internet, um deinen Server zu erreichen.")
        #expect(ErrorPresentation(.offline, locale: Self.english).message
            == "Your changes stay on this device and sync when you're back online.")
        // Only offline changes its words.
        for error in Self.allCases where error != .offline {
            #expect(ErrorPresentation(error, context: .signIn, locale: Self.english)
                == ErrorPresentation(error, locale: Self.english))
        }
    }

    @Test(
        "Before the token step no error blames a token or offers to paste one, in any language",
        arguments: LocalizationTests.languages.sorted())
    func refusedBeforeToken(language: String) throws {
        let locale = Locale(identifier: language)
        let rejected = ErrorPresentation(.unauthorized, context: .signIn, locale: locale)
        for error in [AppError.unauthorized, .expired, .insufficientScope] {
            let early = ErrorPresentation(error, context: .signInBeforeToken, locale: locale)
            let late = ErrorPresentation(error, context: .signIn, locale: locale)
            #expect(early.title != late.title, "\(error)")
            #expect(early.title != rejected.title, "\(error)")
            let message = try #require(early.message)
            #expect(message != late.message, "\(error)")
            #expect(early.actions == [.retry], "\(error)")
            #expect(early.symbolName != rejected.symbolName, "\(error)")
        }
    }

    @Test("Before the token step a refusal names the server address")
    func refusedBeforeTokenWords() {
        let english = ErrorPresentation(.unauthorized, context: .signInBeforeToken, locale: Self.english)
        #expect(english.title == "Your server refused the request")
        #expect(english.message == "Check the server address and try again. You enter your API token in a later step.")
        let german = ErrorPresentation(.unauthorized, context: .signInBeforeToken, locale: Self.german)
        #expect(german.title == "Dein Server hat die Anfrage abgelehnt")
        #expect(german.message
            == "Prüfe die Serveradresse und versuch es erneut. Dein API-Token gibst du in einem späteren Schritt ein.")
    }

    @Test("Before the token step every other error reads as in the rest of the sign-in")
    func otherErrorsBeforeToken() {
        for error in Self.allCases + [.certificate] where !error.concernsAPIToken {
            #expect(ErrorPresentation(error, context: .signInBeforeToken, locale: Self.english)
                == ErrorPresentation(error, context: .signIn, locale: Self.english), "\(error)")
        }
    }

    @Test("Action titles in both languages")
    func actionTitles() {
        #expect(ErrorAction.allCases.map { $0.title(locale: Self.english) }
            == ["Retry", "Sign In", "Use Service Token", "Sign In with Another Account", "Paste Token Again"])
        #expect(ErrorAction.allCases.map { $0.title(locale: Self.german) }
            == ["Erneut versuchen", "Anmelden", "Service-Token verwenden", "Mit anderem Konto anmelden",
                "Token erneut einfügen"])
    }

    // MARK: - Storage notices (security review S02, S03, S10)

    @Test("Every storage notice has a title and a message in English and German, and Retry only where it helps")
    func storageNotices() {
        var titles: Set<String> = []
        for notice in StorageNotice.allCases {
            let english = ErrorPresentation(notice, locale: Self.english)
            let german = ErrorPresentation(notice, locale: Self.german)
            #expect(!english.title.isEmpty && english.message?.isEmpty == false)
            #expect(german.title != english.title && german.message != english.message, "German for \(notice)")
            #expect(english.actions == (notice.canRetry ? [.retry] : []))
            #expect(german.actions == english.actions)
            #expect(!english.symbolName.isEmpty)
            #expect(english.details.isEmpty)
            titles.insert(english.title)
        }
        #expect(titles.count == StorageNotice.allCases.count, "Each notice says something of its own")
    }

    @Test("The storage notices' words")
    func storageNoticeWords() {
        #expect(ErrorPresentation(.storeUnavailable, locale: Self.english).title == "Your sign-in couldn't be loaded")
        #expect(ErrorPresentation(.storeUnavailable, locale: Self.english).message?.contains("Nothing was deleted") == true)
        let interrupted = ErrorPresentation(.signOutInterrupted, locale: Self.english)
        #expect(interrupted.title == "You're still signed in")
        #expect(interrupted.message?.contains("Retry") == true)
        #expect(interrupted.actions == [.retry])
        #expect(ErrorPresentation(.signOutUnfinished, locale: Self.english).title == "Sign-out isn't finished")
        #expect(
            ErrorPresentation(.signOutUnfinished, locale: Self.german).title
                == "Die Abmeldung ist noch nicht abgeschlossen")
        #expect(ErrorPresentation(.signingProblem, locale: Self.english).actions.isEmpty)
        #expect(ErrorPresentation(.signInNotSaved, locale: Self.german).title
            == "Deine Anmeldung konnte nicht gespeichert werden")
        #expect(StorageNotice.storeUnavailable.canRetry && StorageNotice.signOutUnfinished.canRetry)
        #expect(!StorageNotice.signingProblem.canRetry && !StorageNotice.signInNotSaved.canRetry)
    }

    // MARK: - Unavailable database (issue #28)

    @Test("Every database problem has its own title and message in English and German, and Retry")
    func databaseProblems() {
        var titles: Set<String> = []
        for problem in DatabaseProblem.allCases {
            let english = ErrorPresentation(DatabaseUnavailable(problem), locale: Self.english)
            let german = ErrorPresentation(DatabaseUnavailable(problem), locale: Self.german)
            #expect(!english.title.isEmpty && english.message?.isEmpty == false)
            #expect(german.title != english.title && german.message != english.message, "German for \(problem)")
            #expect(english.actions == [.retry])
            #expect(german.actions == [.retry])
            #expect(!english.symbolName.isEmpty)
            #expect(english.details.isEmpty, "No count was reported: no number is shown")
            #expect(english.message?.contains("othing was deleted") == true)
            titles.insert(english.title)
        }
        #expect(titles.count == DatabaseProblem.allCases.count)
        #expect(
            ErrorPresentation(DatabaseUnavailable(.newerSchema), locale: Self.english).title
                == "Your tasks were saved by a newer version of Dayline")
        #expect(
            ErrorPresentation(DatabaseUnavailable(.openFailed), locale: Self.german).title
                == "Deine Aufgaben auf diesem Gerät können nicht geöffnet werden")
    }

    @Test("Unsent changes are named only when they were counted and there are any")
    func databaseUnsentChanges() {
        func details(_ count: Int?, _ locale: Locale) -> [String] {
            ErrorPresentation(DatabaseUnavailable(.migrationFailed, unsentChangeCount: count), locale: locale).details
        }
        #expect(details(nil, Self.english).isEmpty)
        #expect(details(0, Self.english).isEmpty)
        #expect(details(1, Self.english) == ["1 change on this device hasn't been sent to your server yet. It's kept."])
        #expect(
            details(3, Self.english)
                == ["3 changes on this device haven't been sent to your server yet. They're kept."])
        #expect(
            details(1, Self.german)
                == ["1 Änderung auf diesem Gerät wurde noch nicht an deinen Server gesendet. Sie bleibt erhalten."])
        #expect(
            details(3, Self.german)
                == ["3 Änderungen auf diesem Gerät wurden noch nicht an deinen Server gesendet. Sie bleiben erhalten."])
        // A count is kept as counted, never negative.
        #expect(DatabaseUnavailable(.migrationFailed, unsentChangeCount: -2).unsentChangeCount == 0)
    }
}
