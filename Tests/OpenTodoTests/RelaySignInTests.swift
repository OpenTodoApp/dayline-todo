#if os(iOS)
import Foundation
import Testing
import WebKit
@testable import OpenTodo

/// The push sign-in's rules: one HTTPS origin, one validated session cookie, handed on once
/// and never after the sheet is gone. Invented hosts and values only; no page is loaded.
@MainActor
struct RelaySignInTests {
    private static let session = "invented-session_0123"

    private func policy(_ origin: String = "https://todo.example.test") throws -> RelaySignInPolicy {
        try #require(RelaySignInPolicy(origin: origin))
    }

    private func cookie(
        name: String = "opentodo_session", value: String = session, domain: String = "todo.example.test",
        path: String = "/", isSecure: Bool = true, expires: Date? = Date().addingTimeInterval(3_600)
    ) throws -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
        if isSecure { properties[.secure] = "TRUE" }
        if let expires { properties[.expires] = expires }
        return try #require(HTTPCookie(properties: properties))
    }

    // MARK: Origin

    @Test(arguments: [
        ("https://todo.example.test", "todo.example.test"), ("https://todo.example.test/", "todo.example.test"),
        ("https://TODO.example.test:443", "todo.example.test"),
        ("https://todo.example.test:8443", "todo.example.test:8443"),
    ])
    func acceptsAnHTTPSOrigin(origin: String, displayName: String) throws {
        let policy = try policy(origin)
        #expect(policy.displayName == displayName)
        #expect(policy.url.path() == "/")
        #expect(policy.contains(policy.url))
    }

    @Test(arguments: [
        "", "todo.example.test", "http://todo.example.test", "HTTP://localhost", "https://", "https:todo.example.test",
        "https://user@todo.example.test", "https://user:secret@todo.example.test", "https://todo.example.test/app",
        "https://todo.example.test?next=1", "https://todo.example.test/#top", " https://todo.example.test",
        "https://todo.example.test\\@other.test", "https://todo%2eexample.test", "javascript:alert(1)",
    ])
    func refusesAnythingElseAsOrigin(origin: String) {
        #expect(RelaySignInPolicy(origin: origin) == nil)
    }

    // MARK: Navigation

    @Test(
        "Only pages of the configured origin open",
        arguments: [
            ("https://todo.example.test/login?next=%2F", true), ("https://TODO.example.test:443/", true),
            ("http://todo.example.test/", false), ("https://todo.example.test:8443/", false),
            ("https://example.test/", false), ("https://sub.todo.example.test/", false),
            ("https://todo.example.test.other.test/", false), ("https://todo.example.test./", false),
            ("https://todo.example.test@other.test/", false), ("https://user:secret@todo.example.test/", false),
            ("https://id.example.test/authorize", false), ("about:blank", false), ("data:text/html,x", false),
            ("blob:https://todo.example.test/1", false), ("opentodo://todo.example.test/", false),
        ])
    func navigation(url: String, isAllowed: Bool) throws {
        let policy = try policy()
        #expect(policy.allows(URL(string: url), inMainFrame: true) == isAllowed)
    }

    @Test func emptyFramesOpenOnlyInsideAPage() throws {
        let policy = try policy()
        for text in ["about:blank", "about:srcdoc"] {
            #expect(policy.allows(URL(string: text), inMainFrame: false))
            #expect(!policy.allows(URL(string: text), inMainFrame: true))
        }
        #expect(!policy.allows(URL(string: "https://other.test/"), inMainFrame: false))
        #expect(!policy.allows(nil, inMainFrame: false))
    }

    // MARK: Session cookie

    @Test func takesOnlyTheSessionOfThisHost() throws {
        let policy = try policy()
        #expect(policy.session(in: []) == .missing)
        #expect(policy.session(in: [try cookie()]) == .valid(Self.session))
        #expect(policy.session(in: [try cookie(expires: nil)]) == .valid(Self.session))
        let others = [
            try cookie(name: "ot_oidc"), try cookie(name: "OPENTODO_SESSION"), try cookie(domain: "other.test"),
            try cookie(domain: ".example.test"), try cookie(domain: "sub.todo.example.test"),
            try cookie(expires: Date().addingTimeInterval(-1)),
        ]
        #expect(policy.session(in: others) == .missing)
        #expect(policy.session(in: others + [try cookie()]) == .valid(Self.session))
    }

    @Test func refusesASessionThatIsNotSafeToUse() throws {
        let policy = try policy()
        #expect(policy.session(in: [try cookie(isSecure: false)]) == .unusable)
        #expect(policy.session(in: [try cookie(domain: ".todo.example.test")]) == .unusable)
        #expect(policy.session(in: [try cookie(path: "/api")]) == .unusable)
        #expect(policy.session(in: [try cookie(), try cookie(path: "/api")]) == .unusable)
        for value in ["", "two words", "a,b", "a;b", "a\"b", "a\\b", "é"] {
            #expect(policy.session(in: [try cookie(value: value)]) == .unusable, "\(value)")
        }
    }

    // MARK: One sign-in

    /// What a sign-in handed on.
    private final class Received {
        var sessions: [String] = []
    }

    private func signIn() throws -> (RelaySignInModel, RelaySignInCoordinator, Received) {
        let received = Received()
        let model = RelaySignInModel(policy: try policy()) { received.sessions.append($0) }
        return (model, RelaySignInCoordinator(model: model), received)
    }

    @Test func storesNothingOnDiskAndSharesNothing() throws {
        let (_, first, _) = try signIn()
        let (_, second, _) = try signIn()
        #expect(!first.dataStore.isPersistent)
        #expect(first.dataStore !== second.dataStore)
    }

    @Test func handsTheSessionOnOnce() async throws {
        let (model, coordinator, received) = try signIn()
        await coordinator.checkSession()
        #expect(received.sessions.isEmpty)
        #expect(model.problem == nil)

        await coordinator.dataStore.httpCookieStore.setCookie(try cookie())
        await coordinator.checkSession()
        await coordinator.checkSession()
        model.finish("another")
        #expect(received.sessions == [Self.session])
    }

    @Test func explainsAnUnusableSession() async throws {
        let (model, coordinator, received) = try signIn()
        await coordinator.dataStore.httpCookieStore.setCookie(try cookie(isSecure: false))
        await coordinator.checkSession()
        #expect(received.sessions.isEmpty)
        #expect(model.problem == .unusableSession)
    }

    @Test func handsNothingOnAfterTheSheetIsGone() async throws {
        let (model, coordinator, received) = try signIn()
        await coordinator.dataStore.httpCookieStore.setCookie(try cookie())
        coordinator.detach()
        await coordinator.checkSession()
        coordinator.failed(URLError(.notConnectedToInternet))
        #expect(received.sessions.isEmpty)
        #expect(model.problem == nil)
    }

    @Test func aFailedLoadOffersTryAgain() throws {
        let (model, coordinator, _) = try signIn()
        coordinator.failed(URLError(.cancelled))
        coordinator.failed(NSError(domain: "WebKitErrorDomain", code: 102))
        #expect(model.problem == nil)
        coordinator.failed(URLError(.serverCertificateUntrusted))
        #expect(model.problem == .loadFailed)
        #expect(!model.isLoading)

        model.retry()
        #expect(model.problem == nil)
        #expect(model.isLoading)
        #expect(model.attempt == 1)
    }
}
#endif
