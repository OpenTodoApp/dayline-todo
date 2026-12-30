#if os(iOS)
import SwiftUI
import WebKit

/// Why the push sign-in cannot go on by itself; shown above the page.
enum RelaySignInProblem: Equatable {
    case loadFailed
    /// The page wanted to leave the server, for example for another provider's login.
    case leavesServer
    /// Signed in, but the session cookie is not one Dayline may use.
    case unusableSession
}

/// One push sign-in: the page's state and its end. The session is handed on once.
@Observable
@MainActor
final class RelaySignInModel {
    let policy: RelaySignInPolicy
    var isLoading = true
    var problem: RelaySignInProblem?
    /// Incremented by Try Again, which loads the server's page again.
    private(set) var attempt = 0
    @ObservationIgnored private var onSession: ((String) -> Void)?

    init(policy: RelaySignInPolicy, onSession: @escaping @MainActor (String) -> Void) {
        self.policy = policy
        self.onSession = onSession
    }

    func retry() {
        problem = nil
        isLoading = true
        attempt += 1
    }

    /// Hands the session on; later calls do nothing.
    func finish(_ session: String) {
        let handler = onSession
        onSession = nil
        handler?(session)
    }
}

/// The server's own sign-in page in a web view of its own.
///
/// **Isolation.** The data store lives in memory for this sign-in only. It starts empty,
/// takes nothing from Safari, the app or an earlier sign-in, and is emptied at the end.
///
/// **Credentials.** The page is a plain browser page: Dayline injects no script, header,
/// cookie or token, fills in nothing and does not see what is typed. Authentication
/// challenges are not implemented, so WebKit refuses HTTP logins and keeps its own
/// certificate checks. Nothing here is logged.
///
/// **Navigation.** Every page, redirect and frame must be on the configured origin.
struct RelaySignInWebView: UIViewRepresentable {
    let model: RelaySignInModel

    func makeCoordinator() -> RelaySignInCoordinator { RelaySignInCoordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = context.coordinator.dataStore
        let webView = WKWebView(frame: .zero, configuration: configuration)
        // A link preview would load its page outside the navigation policy.
        webView.allowsLinkPreview = false
        context.coordinator.attach(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.load(attempt: model.attempt)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: RelaySignInCoordinator) {
        coordinator.detach()
    }
}

/// Navigation policy, load progress and the cookie watch of one push sign-in.
@MainActor
final class RelaySignInCoordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
    let dataStore = WKWebsiteDataStore.nonPersistent()
    private let model: RelaySignInModel
    private weak var webView: WKWebView?
    private var loadedAttempt: Int?
    private var isFinished = false

    init(model: RelaySignInModel) {
        self.model = model
    }

    func attach(_ webView: WKWebView) {
        self.webView = webView
        webView.navigationDelegate = self
        dataStore.httpCookieStore.add(self)
    }

    /// The sheet is gone: a cookie check still under way hands nothing on.
    func detach() {
        isFinished = true
        dataStore.httpCookieStore.remove(self)
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        let store = dataStore
        Task { await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) }
    }

    func load(attempt: Int) {
        guard attempt != loadedAttempt else { return }
        loadedAttempt = attempt
        webView?.load(URLRequest(url: model.policy.url))
    }

    // MARK: Session

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in await self?.checkSession() }
    }

    func checkSession() async {
        guard !isFinished else { return }
        let cookies = await dataStore.httpCookieStore.allCookies()
        guard !isFinished else { return }
        switch model.policy.session(in: cookies) {
        case .missing:
            break
        case .unusable:
            model.problem = .unusableSession
        case .valid(let session):
            isFinished = true
            webView?.stopLoading()
            model.finish(session)
        }
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        let url = navigationAction.request.url
        let inMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard model.policy.allows(url, inMainFrame: inMainFrame), !navigationAction.shouldPerformDownload else {
            if inMainFrame { refuse() }
            return .cancel
        }
        if navigationAction.targetFrame == nil {
            // A link to a new window stays in this web view.
            webView.load(URLRequest(url: url ?? model.policy.url))
            return .cancel
        }
        return .allow
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        // Checked again on the answer, so a redirect cannot end on another origin.
        let isAllowed = model.policy.allows(
            navigationResponse.response.url, inMainFrame: navigationResponse.isForMainFrame)
        guard isAllowed, navigationResponse.canShowMIMEType else {
            if navigationResponse.isForMainFrame { refuse() }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        model.isLoading = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // A page of the server is showing again.
        if model.problem != .unusableSession { model.problem = nil }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        model.isLoading = false
        Task { await checkSession() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(error)
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !isFinished else { return }
        model.isLoading = false
        model.problem = .loadFailed
    }

    private func refuse() {
        model.isLoading = false
        model.problem = .leavesServer
    }

    func failed(_ error: any Error) {
        guard !isFinished else { return }
        let error = error as NSError
        // Only replaced or stopped: a new navigation, or one refused above
        // (WebKitErrorDomain 102, "Frame load interrupted").
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        model.isLoading = false
        model.problem = .loadFailed
    }
}
#endif
