import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

/// Issue #81: what the Today widget can draw and complete once the server of an account that signed in
/// without encryption says that it is encrypted now. The app's own publisher writes the list, and the
/// folder is read as the widget reads it. When it is reported, and by what: `ReportedEncryptionTests`.
/// Accounts, servers, answers and tasks are invented.
@MainActor
@Suite("Today's widget for an account whose encryption was turned on elsewhere (issue #81)", .timeLimit(.minutes(2)))
struct ReportedAccountTodayTests {
    typealias Servers = AccountSessionServersTests

    /// In every title of A.
    private static let secret = "Private"
    private static let shown: TaskID = "t1"

    private let setup = AccountLifecycleSetup()

    /// What A's server says from now on. B's always says that its account is not encrypted.
    private func answer(isEncrypted: Bool) {
        let encrypted = Answer.json(
            200,
            #"{"user":{"id":"user-1"},"auth":{"method":"token","scope":"full"},"#
                + #""encryption":{"enabled":true,"keyVersion":1}}"#)
        setup.fixture.transport.on(
            "/api/v1/me",
            { request in
                let isReported = isEncrypted && request.url.host() == liveHost
                return try (isReported ? encrypted : AccountLifecycleSetup.ordinaryProfile)(request)
            })
    }

    /// A, signed in without encryption and open.
    private func open() async throws -> (session: AccountSession, id: AccountID) {
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/sync", AccountLifecycleSetup.syncAnswer)
        answer(isEncrypted: false)
        var result = Servers.resultA()
        result.account.encryptionEnabled = false
        let id = setup.manager().store(result).account.id
        let session = setup.launch()
        try #require(session.account?.id == id)
        return (session, id)
    }

    /// The encryption is turned on in the web app, and the open account's next sync hears of it.
    private func report(to session: AccountSession) async throws {
        answer(isEncrypted: true)
        let live = try setup.live(session)
        _ = await live.syncEngine.sync()
        try #require(await eventually { session.gate.signInAgainReason == .tokenRejected })
    }

    private func signInAgain(_ session: AccountSession) async throws {
        await session.gate.signInAgain()
        let flow = try #require(session.gate.signIn)
        flow.serverText = liveHost
        await flow.submitServer()
        flow.apiToken = "ot_again"
        await flow.submitAPIToken()
        try #require(flow.step == .done)
        flow.finish()
        try #require(session.gate.signInAgainReason == nil)
    }

    private func publisher(
        of account: AccountID, timing: SharedTodayPublisher.Timing = .immediate
    ) -> SharedTodayPublisher {
        SharedTodayPublisher(
            container: setup.container, account: SharedAccount(id: account.rawValue), timing: timing,
            now: { testNow }, onChange: {})
    }

    private static func today(_ title: String) -> TodayAhead {
        TodayAhead(tasks: [
            TaskItem(
                id: shown, title: title, due: .allDay(CalendarDay(testNow, in: .autoupdatingCurrent)),
                createdAt: testNow)
        ])
    }

    // MARK: - The widget

    private func drawn() -> WidgetTodayContent? {
        let folder = SharedContainer(url: setup.container.url)
        return WidgetTodayTimeline.read(from: folder, now: testNow, calendar: .autoupdatingCurrent).entries.first?
            .content
    }

    /// A tap on the circle of a row that was drawn for `account`.
    private func tap(drawnFor account: AccountID) -> Result<ExtensionCommand, WidgetCompletion.Refusal> {
        WidgetCompletion.command(
            taskID: Self.shown.rawValue, drawnFor: account.rawValue, state: setup.container.readState(), at: testNow,
            id: "tap")
    }

    private func filesNaming(_ word: String) throws -> [String] {
        try #require(FileManager.default.subpaths(atPath: setup.container.url.path)).filter { file in
            let data = (try? Data(contentsOf: setup.container.url.appendingPathComponent(file))) ?? Data()
            return String(decoding: data, as: UTF8.self).contains(word)
        }
    }

    private func expectNothing(of account: AccountID, _ moment: Comment) throws {
        #expect(drawn()?.status == .withheld, moment)
        #expect(drawn()?.rows.isEmpty == true, moment)
        #expect(tap(drawnFor: account) == .failure(.notReady), moment)
        #expect(try filesNaming(Self.secret).isEmpty, moment)
    }

    // MARK: -

    @Test("With the report no row is left and none can be completed; a write that was waiting comes with the sign-in")
    func reported() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let sleeper = ManualSleeper()
        let today = publisher(
            of: a, timing: .init(interval: 1, sleep: { try await sleeper.clock.sleep(.seconds($0)) }))
        await today.publishNow(Self.today("\(Self.secret) appointment"))
        try #require(drawn()?.rows.map(\.title) == ["\(Self.secret) appointment"])
        #expect(try tap(drawnFor: a).get().action == .complete(Self.shown))
        await today.todayChanged(Self.today("\(Self.secret) evening"))
        try #require(await eventually { !sleeper.pending.isEmpty }, "The next write waits for its turn")

        try await report(to: session)
        try expectNothing(of: a, "Reported")
        sleeper.fire()
        try await waitUntil { await today.hasFailedWrite }
        #expect(await today.retryPending() == .failed)
        try expectNothing(of: a, "After the late write")

        answer(isEncrypted: false)
        try await signInAgain(session)
        #expect(await today.retryPending() == .written)
        #expect(drawn()?.rows.map(\.title) == ["\(Self.secret) evening"])
        #expect(try tap(drawnFor: a).get().accountID == a.rawValue)
    }

    @Test("After a restart without a server no row comes back, and another account has its own")
    func restarted() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        await publisher(of: a).publishNow(Self.today("\(Self.secret) appointment"))
        try setup.saveFromWidget("widget-save", for: a)
        try await report(to: session)
        setup.fixture.transport.on("/api/v1/me", { _ in throw URLError(.notConnectedToInternet) })

        let next = setup.launch()
        await next.waitUntilOpened()
        try #require(next.account?.id == a)
        #expect(await !publisher(of: a).publishNow(Self.today("\(Self.secret) appointment")))
        try expectNothing(of: a, "Restarted")
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == ["widget-save"], "What waits stays")

        // As the app does once a save is in the account's database. Before that no other account opens.
        setup.container.removeCommand("widget-save")
        let b = try await setup.addB(to: next)
        #expect(await publisher(of: b).publishNow(Self.today("Office appointment")))
        #expect(await !publisher(of: a).publishNow(Self.today("\(Self.secret) appointment")))
        #expect(drawn()?.rows.map(\.title) == ["Office appointment"])
        #expect(try tap(drawnFor: b).get().accountID == b.rawValue)
        #expect(tap(drawnFor: a) == .failure(.otherAccount))
        #expect(try filesNaming(Self.secret).isEmpty)
    }
}
