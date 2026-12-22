import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI
import Testing
@testable import OpenTodoWatch

// The lists next to Today in the Watch app (issue #97): the way there and back, the model's rows,
// and that the complications are left alone. What the lists hold is tested in
// OpenTodoWatchBridgeTests.

@Suite("Watch lists: navigation and model")
@MainActor
struct WatchListsTests {
    let account = WatchPhoneAccount.account("fixtures")

    func snapshot(at date: Date = referenceNow, account: String = "fixtures") -> TodaySnapshot {
        var snapshot = WatchFixtureFeed.snapshotWithLists(
            language: fixtureLanguage, now: referenceNow, calendar: referenceCalendar)
        snapshot.generatedAt = date
        snapshot.accountKey = account
        return snapshot
    }

    func makeModel(
        _ snapshot: TodaySnapshot, complications: WatchComplicationWriter? = nil
    ) -> (WatchTodayModel, RecordingLink) {
        let link = RecordingLink()
        let store = WatchTodayStore.inMemory(snapshot: snapshot, calendar: referenceCalendar, now: { referenceNow })
        return (WatchTodayModel(store: store, link: link, complications: complications, announce: { _ in }), link)
    }

    @Test("The fixtures show Inbox, Next 7 Days and at most three projects")
    func fixtures() throws {
        let lists = try #require(makeModel(snapshot()).0.lists)
        #expect(lists.lists.prefix(2).map(\.id) == [.inbox, .upcoming])
        #expect((3...5).contains(lists.lists.count))
        #expect(makeModel(fixtureSnapshot()).0.lists == nil, "An older iPhone app: Today only")
    }

    @Test("A path stays while its lists are there and is cut where one goes")
    func path() throws {
        let lists = try #require(makeModel(snapshot()).0.lists)
        let scope = WatchListScope(account: account, lists: lists)
        let project = try #require(lists.lists.last)
        let row = try #require(lists.list(.inbox)?.rows.first)
        let path: [WatchRoute] = [
            .lists(scope), .list(project.id, scope), .task(WatchTaskRoute(id: row.id, account: account, list: .inbox)),
        ]
        #expect(WatchRoute.valid(path, account: account, lists: lists) == path)

        // The project is no longer a favorite: back to the choice of lists.
        var fewer = lists
        fewer.lists.removeLast()
        #expect(WatchRoute.valid(path, account: account, lists: fewer) == [.lists(scope)])

        // Another workspace or account, no lists any more: back to Today.
        var elsewhere = lists
        elsewhere.workspace = WatchLists.Workspace(id: "other", name: "Other", isDefault: false)
        #expect(WatchRoute.valid(path, account: account, lists: elsewhere).isEmpty)
        #expect(WatchRoute.valid(path, account: .account("other"), lists: lists).isEmpty)
        #expect(WatchRoute.valid(path, account: account, lists: nil).isEmpty)

        // A task opened from Today or a reminder needs only its account.
        let task = [WatchRoute.task(WatchTaskRoute(id: plumberID, account: account))]
        #expect(WatchRoute.valid(task, account: account, lists: nil) == task)
        #expect(WatchRoute.valid(task, account: .signedOut, lists: nil).isEmpty)
    }

    @Test("Completing from a list: queued and sent once, and only for the account it was opened in")
    func completes() throws {
        let (model, link) = makeModel(snapshot())
        let id = try #require(model.lists?.list(.inbox)?.rows.first?.id)
        #expect(model.content.row(for: id) == nil, "Not in Today")
        let route = WatchTaskRoute(id: id, account: account, list: .inbox)
        let scope = WatchListScope(account: account, lists: try #require(model.lists))
        model.setCompletion(of: route, to: true)
        model.setCompletion(of: route, to: true)
        #expect(model.row(for: route)?.isCompleted == true)
        #expect(link.sentIDs == [model.queue.changes.map(\.id)])

        link.receive(.snapshot(snapshot(at: referenceNow.addingTimeInterval(1), account: "other")))
        #expect(model.row(for: route) == nil)
        #expect(model.lists != nil)
        #expect(model.lists(in: scope) == nil, "A screen of the first account shows nothing of the next")
        model.setCompletion(of: route, to: false)
        #expect(model.queue.changes.allSatisfy { $0.command.accountKey != "other" })
    }

    @Test("A change of the lists alone does not reload the complications; one of Today does")
    func complications() {
        var reloads = 0
        let writer = WatchComplicationWriter(
            file: WatchComplicationFile(storage: InMemoryWatchBridgeStorage()), now: { referenceNow },
            reload: { reloads += 1 })
        let (model, link) = makeModel(snapshot(account: "account"), complications: writer)
        let atLaunch = reloads
        var next = snapshot(at: referenceNow.addingTimeInterval(1), account: "account")
        next.setLists(WatchLists(tasks: [], lists: []))
        link.receive(.snapshot(next))
        #expect(model.lists?.lists.isEmpty == true)
        #expect(reloads == atLaunch)

        model.complete(plumberID)
        #expect(reloads == atLaunch + 1)
    }
}

/// How a row of the choice of lists is laid out, measured from what it draws. The pictures are in
/// the Watch snapshot tests (`lists`, `favoriteProjects`).
@Suite("Watch lists: a row of the choice of lists")
@MainActor
struct WatchListLabelTests {
    /// The size in points of `view` in `width`, or as wide as it wants to be.
    func size(_ view: some View, width: CGFloat? = nil, type: DynamicTypeSize) throws -> CGSize {
        let renderer = ImageRenderer(
            content: view.environment(\.dynamicTypeSize, type).environment(\.locale, Locale(identifier: "de")))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        return CGSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
    }

    @Test("Every symbol takes the same room, so the names line up")
    func symbolColumn() throws {
        for type in [DynamicTypeSize.large, .accessibility3] {
            let inbox = try size(WatchListSymbol(id: .inbox), type: type)
            for id in [WatchListID.upcoming, .project("garden")] {
                #expect(try size(WatchListSymbol(id: id), type: type) == inbox)
            }
        }
    }

    @Test("At AX3 a word too wide beside the symbol goes below it, whole; one that fits stays beside it")
    func longWords() throws {
        let store = WatchTodayStore.inMemory(
            snapshot: WatchFixtureFeed.snapshotWithLists(
                language: fixtureLanguage, now: referenceNow, calendar: referenceCalendar),
            calendar: referenceCalendar, now: { referenceNow })
        var project = try #require(store.lists()?.lists.last)
        let word = "Renovierungsarbeiten"
        project.name = "\(word) \(word)"
        // The name alone: no tasks, and an old list is not said to be empty.
        project.sections = []
        project.hiddenCount = 0
        let label = WatchListLabel(list: project, isCurrent: false)

        let type = DynamicTypeSize.accessibility3
        let symbol = try size(WatchListSymbol(id: project.id), type: type)
        let twoLines = try size(Text(verbatim: "\(word)\n\(word)"), type: type)

        // Room for the word, but not for the symbol next to it. Hyphenated, the name would take
        // four lines, which is more than the symbol and two lines.
        let narrow = try size(label, width: twoLines.width + 2, type: type)
        #expect(narrow.height > twoLines.height + symbol.height / 2)
        #expect(narrow.height < twoLines.height + symbol.height + 6)

        // Room for both: the symbol adds no line.
        let wide = try size(label, width: twoLines.width + symbol.width + 8 + 2, type: type)
        #expect(abs(wide.height - twoLines.height) < 4)
    }
}
