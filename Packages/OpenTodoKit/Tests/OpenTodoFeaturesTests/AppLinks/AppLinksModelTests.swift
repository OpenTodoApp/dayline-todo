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
