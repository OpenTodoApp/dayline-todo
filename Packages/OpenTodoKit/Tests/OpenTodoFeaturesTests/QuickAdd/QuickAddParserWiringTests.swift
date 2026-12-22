import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import Testing

@Suite("Quick Add parser wiring (issue #350)")
@MainActor
struct QuickAddParserWiringTests {
    @Test("The Settings switch disables both parsers")
    func recognitionOff() async throws {
        let transport = ParseTransport()
        let repository = try liveRepository(transport: transport)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: QuickAddRecognitionPreference.key)
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: InMemoryQuickAddDraftStore(), parsing: QuickAddRecognition.parser(for: repository),
            recognitionEnabled: { QuickAddRecognitionPreference.isEnabled(in: defaults) })

        model.title = "Review tomorrow p2"
        await model.parseNow()

        #expect(await transport.calls == 0)
        #expect(model.tokens.isEmpty && model.due == nil && model.priority == TaskItem.defaultPriority)
        #expect(model.savedTitle == model.title)
    }

    @Test("A live repository reads on the device offline; the next server answer wins for the words it read")
    func primaryFailureAndRecovery() async throws {
        let transport = ParseTransport()
        let repository = try liveRepository(transport: transport)
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: InMemoryQuickAddDraftStore(),
            parsing: QuickAddRecognition.parser(for: repository, mode: { .automatic }),
            parseDelay: .seconds(60))
        model.title = "Review tomorrow p2"
        await model.parseNow()

        #expect(await transport.calls == 1)
        #expect(model.tokens.map(\.text) == ["tomorrow", "p2"])
        #expect(model.due != nil && model.priority == 2 && model.savedTitle == "Review")

        await transport.reconnect()
        await model.parseNow()

        // The server reads "tomorrow" its own way; "p2", which it left alone, is the device's
        // (issue #427: merge, do not replace).
        #expect(await transport.calls == 2)
        #expect(model.tokens.map(\.text) == ["tomorrow", "p2"])
        #expect(model.due == .allDay(year: 2030, month: 1, day: 2) && model.priority == 2)
        #expect(model.savedTitle == "Review")
    }

    @Test("Local previews use no parsing requests, even when a server is reachable")
    func defaultLocalPreview() async throws {
        let transport = ParseTransport()
        await transport.reconnect()
        let repository = try liveRepository(transport: transport)
        #expect(SettingsModel(repository: repository, platform: .iPhone).offersServerRecognition)
        let parser = QuickAddRecognition.parser(for: repository, mode: { .defaultValue })
        for line in ["Buy bread tomorrow p4", "Brot kaufen morgen p1", "📩 a@example.invalid morgen p2"] {
            let result = try #require(try await parser.parse(line))
            #expect(result.tokens.count == 2)
        }
        #expect(await transport.calls == 0)
    }

    @Test("Measure bilingual local preview latency with a recording transport")
    func previewTiming() async throws {
        guard ProcessInfo.processInfo.environment["DAYLINE_PREVIEW_TIMING"] == "1" else { return }
        let transport = ParseTransport()
        let parser = QuickAddRecognition.parser(for: try liveRepository(transport: transport), mode: { .onDevice })
        let clock = ContinuousClock()
        var samples = [Duration]()
        for _ in 0..<100 {
            for line in ["Buy apples tomorrow at 9 p2 #Home @shop", "Äpfel kaufen morgen um 9 p4 #Haus @Markt"] {
                let start = clock.now
                let result = try await parser.parse(line)
                samples.append(start.duration(to: clock.now))
                #expect(result != nil)
            }
        }
        samples.sort()
        print("Local preview, bilingual, 200 runs: p50 \(samples[99]), p95 \(samples[189])")
        #expect(await transport.calls == 0)
    }

    @Test("On this device only: the server is never asked")
    func onDeviceOnly() async throws {
        let transport = ParseTransport()
        await transport.reconnect()
        let store = InMemoryLocalStore()
        let repository = try liveRepository(transport: transport, store: store)
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: InMemoryQuickAddDraftStore(),
            parsing: QuickAddRecognition.parser(for: repository, mode: { .onDevice }), parseDelay: .seconds(60))
        model.title = "Review tomorrow p2"
        await model.parseNow()

        #expect(await transport.calls == 0)
        #expect(model.tokens.map(\.text) == ["tomorrow", "p2"])
        #expect(model.due != .allDay(year: 2030, month: 1, day: 2) && model.priority == 2)
        #expect(await store.pendingOps(.all, limit: nil).isEmpty)
        #expect(await model.save())
        let ops = await store.pendingOps(.all, limit: nil)
        let title = try #require(ops.first { $0.field == "title" })
        #expect(try JSONDecoder().decode(String.self, from: title.value) == "Review")
        #expect(await transport.calls == 0)
    }

    @Test(
        "A line read at every key, a chip's ×, a choice by hand and Add send no request (issue #42)",
        arguments: [
            ("Call Anna tomorrow at 9 every Friday p2", "Call Anna tomorrow at 9 every Friday"),
            ("Anna anrufen morgen um 9 jeden Freitag p2", "Anna anrufen morgen um 9 jeden Freitag"),
        ])
    func typingOnDevice(line: String, title: String) async throws {
        let transport = ParseTransport()
        await transport.reconnect()
        let store = InMemoryLocalStore()
        let repository = try liveRepository(transport: transport, store: store)
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: InMemoryQuickAddDraftStore(),
            parsing: QuickAddRecognition.parser(for: repository, mode: { .onDevice }), parseDelay: .seconds(60))
        for key in line {
            model.title = QuickAddLine.input(old: model.title, new: model.title + String(key)).line
            _ = model.completion(caret: model.title.count)
            await model.parseNow()
        }
        #expect(model.isRecognised(.due) && model.isRecognised(.recurrence) && model.priority == 2)

        model.clear(.due)
        model.priority = 3
        await model.parseNow()
        #expect(model.tokens.isEmpty && model.due == nil && model.priority == 3)
        // The last key, and Add at once.
        model.title = "\(title) p1"
        model.title += "0"
        #expect(await model.save())
        let ops = await store.pendingOps(.all, limit: nil)
        let saved = try #require(ops.first { $0.field == "title" })
        #expect(try JSONDecoder().decode(String.self, from: saved.value) == "\(title) p10")
        #expect(await transport.calls == 0)
    }

    @Test("Device-only is the default and respects existing choices")
    func recognitionMode() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(QuickAddRecognitionMode.current(in: defaults) == .onDevice)
        defaults.set(QuickAddRecognitionMode.automatic.rawValue, forKey: QuickAddRecognitionMode.key)
        #expect(QuickAddRecognitionMode.current(in: defaults) == .automatic)
        defaults.set(QuickAddRecognitionMode.onDevice.rawValue, forKey: QuickAddRecognitionMode.key)
        #expect(QuickAddRecognitionMode.current(in: defaults) == .onDevice)
        defaults.set("something else", forKey: QuickAddRecognitionMode.key)
        #expect(QuickAddRecognitionMode.current(in: defaults) == .onDevice)
    }

    @Test("Fixture and demo repositories use only the local parser", arguments: [false, true])
    func fixtureOnly(workspaceScoped: Bool) async throws {
        let fixture = FixtureRepository(projects: [], tasks: [])
        let repository: any Repository = workspaceScoped ? scoped(fixture) : fixture
        let parser = QuickAddRecognition.parser(for: repository)

        #expect(!SettingsModel(repository: repository, platform: .mac).offersServerRecognition)
        #expect(parser is LocalQuickAddParser)
        let result = try #require(await parser.parse("Review p2"))
        #expect(result.tokens.map(\.value) == [.priority(2)])
    }

    private func liveRepository(
        transport: ParseTransport, store: InMemoryLocalStore = InMemoryLocalStore()
    ) throws -> WorkspaceScopedRepository {
        let url = try #require(URL(string: "https://example.invalid"))
        let server = try #require(ServerConfiguration(baseURL: url))
        let client = OpenTodoClient(server: server, transport: transport, auth: NoAuth())
        return scoped(LiveRepository(store: store, client: client, options: .init(autoSync: false)))
    }

    private func scoped(_ repository: any Repository) -> WorkspaceScopedRepository {
        WorkspaceScopedRepository(
            base: repository, selection: WorkspaceSelection(account: "test", store: InMemoryWorkspaceChoiceStore()))
    }

    private actor ParseTransport: HTTPTransport {
        private(set) var calls = 0
        private var isOffline = true

        func reconnect() { isOffline = false }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            #expect(request.url.path == "/api/v1/quick-add/parse")
            calls += 1
            if isOffline { throw URLError(.notConnectedToInternet) }
            return HTTPResponse(
                statusCode: 200, headers: ["Content-Type": "application/json"],
                body: Data(
                    (#"{"title":"Review p2","fields":{"due":{"date":"2030-01-02"}},"#
                        + #""chips":[{"kind":"due","text":"x","start":7,"end":15}]}"#).utf8),
                url: request.url)
        }
    }
}
