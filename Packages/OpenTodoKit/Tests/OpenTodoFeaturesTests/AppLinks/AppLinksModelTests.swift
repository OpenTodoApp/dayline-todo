import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Links to other apps in one window (issue #120): the confirmation before the first link of
/// an app opens on this device, and the list in Settings.
@Suite("Links to other apps")
@MainActor
struct AppLinksModelTests {
    private let zotero = AppLinkEntry("zotero")!
    private let bear = AppLinkEntry("bear")!
    private let paper = AppLink("zotero://select/items/ABC")!

    /// A model that already follows its repository. Cancel the task at the end of the test.
    private func following(
        _ settings: AppLinkSettings
    ) async -> (AppLinksModel, FixtureRepository, Task<Void, Never>) {
        let repository = makeRepository(empty: true)
        await repository.setAppLinks(settings)
        let model = AppLinksModel(repository: repository)
        let run = Task { await model.run() }
        _ = await eventually { model.settings == settings }
        return (model, repository, run)
    }

    private func question(_ activation: AppLinksModel.Activation) throws -> AppLinksModel.Question {
        guard case let .ask(question) = activation else {
            Issue.record("Expected a question, got \(activation)")
            throw CancellationError()
        }
        return question
    }

    // MARK: Opening

    @Test("Nothing opens until the account allows the app")
    func refusedByDefault() async {
        let (model, _, run) = await following(AppLinkSettings.none)
        defer { run.cancel() }
        #expect(await model.activate(paper) == .refused)
    }

    @Test("An allowed app is asked about every time, until the person says otherwise")
    func asksFirst() async throws {
        let (model, repository, run) = await following(AppLinkSettings(entries: [zotero]))
        defer { run.cancel() }

        let first = try question(await model.activate(paper))
        #expect(first.link == paper && first.entry == zotero)
        #expect(await model.confirm(first, stopsAsking: false) == .open(paper))
        let second = try question(await model.activate(paper))
        #expect(await model.confirm(second, stopsAsking: true) == .open(paper))
        #expect(await model.activate(paper) == .open(paper))
        #expect(try await repository.currentAppLinks().opensWithoutAsking(zotero))

        await model.setAsksBeforeOpening(true, for: zotero)
        let third = try question(await model.activate(paper))
        #expect(third.entry == zotero, "Revoked in Settings")
    }

    @Test("An app taken off the list while the question is open does not open")
    func revokedMeanwhile() async throws {
        let (model, repository, run) = await following(AppLinkSettings(entries: [zotero]))
        defer { run.cancel() }
        let question = try question(await model.activate(paper))
        await repository.setAppLinks(AppLinkSettings(entries: [bear]))
        #expect(await model.confirm(question, stopsAsking: true) == .refused)
        #expect(try await repository.currentAppLinks().trusted.isEmpty, "Nothing is remembered either")
    }

    @Test("Removing the app while saving Don't ask again prevents the handoff", arguments: [false, true])
    func revokedDuringConfirmation(writeFails: Bool) async throws {
        let base = makeRepository(empty: true)
        await base.setAppLinks(AppLinkSettings(entries: [zotero]))
        let repository = FailingWritesRepository(
            base: base,
            beforeLinkChange: {
                await base.setAppLinks(.none)
                if writeFails { throw AppError.offline }
            },
            fails: { _ in false })
        let model = AppLinksModel(repository: repository)
        let question = try question(await model.activate(paper))
        #expect(await model.confirm(question, stopsAsking: true) == .refused)
        #expect(!model.settings.allows(paper))
        #expect(try await base.currentAppLinks().trusted.isEmpty)
    }

    @Test("If only remembering the choice failed, Open still works once")
    func failedChoiceWrite() async throws {
        let base = makeRepository(empty: true)
        await base.setAppLinks(AppLinkSettings(entries: [zotero]))
        let repository = FailingWritesRepository(
            base: base, beforeLinkChange: { throw AppError.offline }, fails: { _ in false })
        let model = AppLinksModel(repository: repository)
        let first = try question(await model.activate(paper))
        #expect(await model.confirm(first, stopsAsking: true) == .open(paper))
        #expect(try question(await model.activate(paper)) == first)
    }

    @Test("The stored list decides, not what the screen still shows")
    func decidesOnTheStoredList() async throws {
        let repository = makeRepository(empty: true)
        // Not running: its `settings` never catch up on their own.
        let model = AppLinksModel(repository: repository)
        await repository.setAppLinks(AppLinkSettings(entries: [zotero], trusted: [zotero]))
        #expect(await model.activate(paper) == .open(paper))
        await repository.setAppLinks(AppLinkSettings(entries: [bear]))
        #expect(model.settings.allows(paper), "Still shown as a link")
        #expect(await model.activate(paper) == .refused)
        #expect(!model.settings.allows(paper))
    }

    // MARK: Settings

    @Test("Adding and removing an app changes the account's list")
    func editsTheList() async throws {
        let (model, repository, run) = await following(AppLinkSettings.none)
        defer { run.cancel() }
        #expect(await model.add(" Zotero:// "))
        #expect(model.settings.entries == [zotero], "Shown at once")
        #expect(try await repository.currentAppLinks().entries == [zotero])
        #expect(await model.remove(zotero))
        #expect(model.settings.entries.isEmpty)
        #expect(try await repository.currentAppLinks().entries.isEmpty)
        #expect(model.problem == nil)
    }

    @Test("What cannot be added says why and changes nothing")
    func problems() async throws {
        let (model, repository, run) = await following(AppLinkSettings(entries: [zotero]))
        defer { run.cancel() }
        let refused: [(String, AppLinkEntryProblem)] = [
            ("javascript:", .refused), ("https://example.org", .refused), ("two words", .invalid),
            ("ZOTERO", .duplicate),
        ]
        for (typed, reason) in refused {
            #expect(await !model.add(typed), "\(typed)")
            #expect(model.problem == .entry(reason), "\(typed)")
        }
        #expect(try await repository.currentAppLinks().entries == [zotero])
        model.clearProblem()
        #expect(model.problem == nil)
        #expect(await model.add("bear"))
        #expect(model.problem == nil)
    }

    @Test("A change that cannot be made is taken back on screen")
    func refusedChange() async throws {
        let (model, repository, run) = await following(AppLinkSettings(entries: [zotero], isEditable: false))
        defer { run.cancel() }
        #expect(await !model.remove(zotero))
        #expect(model.settings.entries == [zotero])
        #expect(model.problem == .notSaved)
        // Asking is this device's own choice and stays possible.
        #expect(await model.setAsksBeforeOpening(false, for: zotero))
        #expect(try await repository.currentAppLinks().opensWithoutAsking(zotero))
    }

    @Test("The list follows other devices, and a choice about a removed app is forgotten")
    func followsOtherDevices() async throws {
        let (model, repository, run) = await following(AppLinkSettings(entries: [zotero], trusted: [zotero]))
        defer { run.cancel() }
        await repository.setAppLinks(AppLinkSettings(entries: [bear], trusted: [zotero]))
        #expect(await eventually { model.settings.entries == [bear] && !model.settings.hasOutdatedChoices })
        await repository.changeListElsewhere(to: [bear, zotero])
        #expect(await eventually { model.settings.entries == [bear, zotero] })
        let again = try question(await model.activate(paper))
        #expect(again.entry == zotero, "Asked again")
    }

    // MARK: What arrives around a change

    /// A model that shows `settings` and follows only the values the test delivers.
    private func followingByHand(
        _ settings: AppLinkSettings,
        afterRead: @escaping @Sendable (AppLinkSettings) async throws -> Void = { _ in },
        beforeChange: @escaping @Sendable (AppLinkChange) async throws -> Void = { _ in }
    ) async -> (AppLinksModel, HeldLinksRepository, Task<Void, Never>) {
        let base = makeRepository(empty: true)
        await base.setAppLinks(settings)
        let repository = HeldLinksRepository(base: base, afterRead: afterRead, beforeChange: beforeChange)
        let model = AppLinksModel(repository: repository)
        let run = Task { await model.run() }
        await repository.values.deliver(settings)
        return (model, repository, run)
    }

    @Test("A list read before an app was removed does not bring the app back", arguments: [false, true])
    func lateValue(isStored: Bool) async throws {
        let removal = AppLinkChange.remove(zotero)
        let gate = WriteGate()
        let (model, repository, run) = await followingByHand(
            .none, beforeChange: { if $0 == removal { await gate.pass() } })
        defer { run.cancel() }
        #expect(await model.add("zotero"))
        let added = try await repository.currentAppLinks()
        #expect(added.entries == [zotero])

        let removing = Task { await model.remove(zotero) }
        await gate.reached()
        #expect(model.settings.entries.isEmpty, "Shown at once")
        // What adding the app stored arrives only now: while the removal is stored, or after it.
        if !isStored {
            await repository.values.deliver(added)
            #expect(model.settings.entries.isEmpty)
        }
        await gate.open()
        #expect(await removing.value)
        #expect(model.settings.entries.isEmpty)
        if isStored {
            await repository.values.deliver(added)
            #expect(model.settings.entries.isEmpty)
        }
        #expect(try await repository.currentAppLinks().entries.isEmpty)
    }

    @Test("Another device's change that arrives during a change here shows after it", arguments: [false, true])
    func otherDeviceMeanwhile(writeFails: Bool) async {
        let gate = WriteGate()
        let (model, repository, run) = await followingByHand(
            AppLinkSettings(entries: [zotero]),
            beforeChange: { _ in
                await gate.pass()
                if writeFails { throw AppError.offline }
            })
        defer { run.cancel() }
        let removing = Task { await model.remove(zotero) }
        await gate.reached()
        await repository.base.changeListElsewhere(to: [zotero, bear])
        await repository.values.deliver(AppLinkSettings(entries: [zotero, bear]))
        #expect(!model.settings.entries.contains(zotero), "The removal still shows")
        await gate.open()
        #expect(await removing.value == !writeFails)
        #expect(model.settings.entries == (writeFails ? [zotero, bear] : [bear]))
        #expect(model.problem == (writeFails ? .notSaved : nil))
    }

    @Test("The end of one change does not undo another one that is still being stored")
    func overlappingChanges() async {
        let held = AppLinkChange.remove(bear)
        let gate = WriteGate()
        let (model, repository, run) = await followingByHand(
            AppLinkSettings(entries: [zotero, bear]), beforeChange: { if $0 == held { await gate.pass() } })
        defer { run.cancel() }
        let removingBear = Task { await model.remove(bear) }
        await gate.reached()
        #expect(await model.remove(zotero))
        #expect(model.settings.entries.isEmpty)
        await repository.values.deliver(AppLinkSettings(entries: [bear]))
        #expect(model.settings.entries.isEmpty)
        await gate.open()
        #expect(await removingBear.value)
        #expect(model.settings.entries.isEmpty)
    }

    @Test("A link opened while its app is removed does not bring the app back", arguments: [false, true])
    func readingOvertaken(beginsWhileStoring: Bool) async {
        let old = [zotero]
        let reading = WriteGate()
        let storing = WriteGate()
        let base = makeRepository(empty: true)
        await base.setAppLinks(AppLinkSettings(entries: old))
        let repository = HeldLinksRepository(
            base: base, afterRead: { if $0.entries == old { await reading.pass() } },
            beforeChange: { _ in await storing.pass() })
        // Not running: what the activation shows would stay.
        let model = AppLinksModel(repository: repository)
        let removing: Task<Bool, Never>
        let activating: Task<AppLinksModel.Activation, Never>
        if beginsWhileStoring {
            removing = Task { await model.remove(zotero) }
            await storing.reached()
            activating = Task { await model.activate(paper) }
            await reading.reached()
        } else {
            activating = Task { await model.activate(paper) }
            await reading.reached()
            removing = Task { await model.remove(zotero) }
            await storing.reached()
        }
        await storing.open()
        #expect(await removing.value)
        await reading.open()
        _ = await activating.value
        #expect(model.settings.entries.isEmpty)
    }

    @Test("A list that cannot be read again stays as it arrived and as it was changed")
    func unreadable() async {
        let (model, _, run) = await followingByHand(
            AppLinkSettings(entries: [zotero]), afterRead: { _ in throw AppError.offline })
        defer { run.cancel() }
        #expect(model.settings.entries == [zotero])
        #expect(await model.add("bear"))
        #expect(model.settings.entries == [zotero, bear])
        #expect(model.problem == nil)
    }
}

/// The values of `appLinks()`, delivered by the test one at a time. A model asks for the next
/// one when it is done with the last, so nothing here waits for time to pass.
private actor LinkValues {
    private var request: CheckedContinuation<AppLinkSettings?, Never>?
    private var watchers: [CheckedContinuation<Void, Never>] = []
    private var isFinished = false

    nonisolated func stream() -> AsyncStream<AppLinkSettings> {
        AsyncStream {
            await self.next()
        } onCancel: {
            Task { await self.finish() }
        }
    }

    /// Returns once the model is done with `settings`.
    func deliver(_ settings: AppLinkSettings) async {
        await asked()
        request?.resume(returning: settings)
        request = nil
        await asked()
    }

    private func next() async -> AppLinkSettings? {
        guard !isFinished else { return nil }
        return await withCheckedContinuation { continuation in
            request = continuation
            resumeWatchers()
        }
    }

    private func asked() async {
        guard request == nil, !isFinished else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    private func finish() {
        isFinished = true
        request?.resume(returning: nil)
        request = nil
        resumeWatchers()
    }

    private func resumeWatchers() {
        for watcher in watchers { watcher.resume() }
        watchers.removeAll()
    }
}

/// `base`, except that the test delivers the values of ``appLinks()`` (``values``) and can
/// hold or fail a reading and a change of the list: the points at which a value can be late.
private final class HeldLinksRepository: Repository {
    let base: FixtureRepository
    let values = LinkValues()
    /// Awaited after the list was read, before the reader gets it.
    private let afterRead: @Sendable (AppLinkSettings) async throws -> Void
    /// Awaited before a change is stored.
    private let beforeChange: @Sendable (AppLinkChange) async throws -> Void

    init(
        base: FixtureRepository,
        afterRead: @escaping @Sendable (AppLinkSettings) async throws -> Void = { _ in },
        beforeChange: @escaping @Sendable (AppLinkChange) async throws -> Void = { _ in }
    ) {
        self.base = base
        self.afterRead = afterRead
        self.beforeChange = beforeChange
    }

    func appLinks() -> AsyncStream<AppLinkSettings> { values.stream() }

    func currentAppLinks() async throws -> AppLinkSettings {
        let settings = try await base.currentAppLinks()
        try await afterRead(settings)
        return settings
    }

    func changeAppLinks(_ change: AppLinkChange) async throws {
        try await beforeChange(change)
        try await base.changeAppLinks(change)
    }

    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}

extension FixtureRepository {
    /// Another device writes the list; this device's choices stay as they are.
    fileprivate func changeListElsewhere(to entries: [AppLinkEntry]) async {
        let trusted = (try? await currentAppLinks())?.trusted ?? []
        setAppLinks(AppLinkSettings(entries: entries, trusted: trusted))
    }
}

/// The app's `AppLinks` String Catalog (App/Shared/AppLinks/AppLinks.xcstrings).
@Suite("Links to other apps: strings")
struct AppLinksStringsTests {
    private static let folder: URL = {
        // Tests/OpenTodoFeaturesTests/AppLinks/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("App/Shared/AppLinks")
    }()

    @Test("Every string has English and German text with the same placeholders")
    func translated() throws {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("AppLinks.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        #expect(!strings.isEmpty)
        for (key, entry) in strings {
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            func text(_ language: String) -> String? {
                (localizations[language]?["stringUnit"] as? [String: Any])?["value"] as? String
            }
            #expect(text("en") == key)
            let german = try #require(text("de"), "\(key) has German text")
            #expect(!german.isEmpty)
            for placeholder in ["%@", "%lld"] {
                #expect(
                    german.components(separatedBy: placeholder).count == key.components(separatedBy: placeholder).count,
                    "\(key)")
            }
        }
    }
}
