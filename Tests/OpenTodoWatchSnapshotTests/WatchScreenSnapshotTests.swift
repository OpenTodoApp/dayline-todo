import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
@testable import OpenTodoWatch

@MainActor
struct WatchScreenSnapshotTests {
    enum Screen: String, CaseIterable {
        case today, detail, capture, confirmation, signedOut, allDone, overdue
        case lists, favoriteProjects, longProjectName, nextSevenDays
        /// The review page of a dictation whose words named a date and a time (issue #350).
        case confirmationWithDate
        /// A task dictated on the Watch, in Added to Inbox with the date its words named
        /// (audit G-8), still on the Watch.
        case addedToInbox
        /// The long plumber task, overdue, whose completion the server refused (audit U5): at
        /// the accessibility size "Overdue for 3 days" and "Not synced" come before its title.
        case notSynced
        /// The scroll target after a failed dictation save, including its primary action.
        case notSaved

        /// Check the long name specifically at AX3, both visible and redacted. The screens
        /// of audit U5 also cover Always On at AX3, where only the urgent lines are readable.
        var variants: [Variant] {
            switch self {
            case .notSynced, .notSaved: Variant.allCases
            case .longProjectName: [.ax3, .alwaysOnAX3]
            default: [.regular, .ax3, .alwaysOn]
            }
        }
    }

    /// How a screen is drawn: at the default text size, at a large accessibility size, and in
    /// Always On (default size), where task titles are redacted (audit G-5); for some screens
    /// also in Always On at the large accessibility size (``Screen/variants``).
    enum Variant: String, CaseIterable {
        case regular = "default"
        case ax3
        case alwaysOn
        case alwaysOnAX3 = "alwaysOn-ax3"

        var isLuminanceReduced: Bool { self == .alwaysOn || self == .alwaysOnAX3 }
        var dynamicTypeSize: DynamicTypeSize { self == .ax3 || self == .alwaysOnAX3 ? .accessibility3 : .large }
    }

    /// Exercise the renderer and comparator independently of any recorded reference.
    @Test(arguments: WatchDisplay.allCases)
    func rendererRoundTrip(_ display: WatchDisplay) throws {
        let strategy: Snapshotting<Image, UIImage> = watchImage(on: display)
        var circle: UIImage?
        var square: UIImage?
        strategy.snapshot(Image(systemName: "circle.fill")).run { circle = $0 }
        strategy.snapshot(Image(systemName: "square.fill")).run { square = $0 }
        let image = try #require(circle)
        let other = try #require(square)
        #expect(image.cgImage?.width == Int(display.size.width * 2))
        #expect(image.cgImage?.height == Int(display.size.height * 2))
        let png = strategy.diffing.toData(image)
        #expect(!png.isEmpty)
        #expect(strategy.diffing.diffV2(image, strategy.diffing.fromData(png)) == nil)
        #expect(strategy.diffing.diffV2(image, other) != nil)
    }

    @Test(arguments: Screen.allCases, WatchDisplay.allCases)
    func screen(_ screen: Screen, _ display: WatchDisplay) throws {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let language = WatchFixtureFeed.language(for: locale)
        let now = Fixtures.referenceDate
        let calendar = Fixtures.referenceCalendar
        let fixture = WatchFixtureFeed.todaySnapshot(language: language, now: now, calendar: calendar)
        let taskID = Fixtures.SampleTask.callParents.id(language)
        let task = try #require(fixture.items.first { $0.id == taskID })
        let overdueID = Fixtures.SampleTask.renewPassport.id(language)
        let overdue = try #require(fixture.items.first { $0.id == overdueID })
        let snapshot: TodaySnapshot
        switch screen {
        case .lists, .favoriteProjects, .nextSevenDays:
            snapshot = WatchFixtureFeed.snapshotWithLists(language: language, now: now, calendar: calendar)
        case .longProjectName:
            var sample = WatchFixtureFeed.snapshotWithLists(language: language, now: now, calendar: calendar)
            let lists = try #require(sample.lists)
            let name = language == .german ? "Werkstatt im Garten" : "Workshop in the yard"
            let renamed = lists.lists.map { list in
                WatchLists.List(
                    id: list.id, name: list.name == nil ? nil : name, groups: list.groups, openCount: list.openCount)
            }
            sample.setLists(WatchLists(workspace: lists.workspace, tasks: lists.tasks, lists: renamed))
            snapshot = sample
        case .signedOut:
            snapshot = .signedOut(at: now)
        case .today:
            snapshot = TodaySnapshot(generatedAt: now, items: fixture.items.filter { !$0.isOverdue })
        case .allDone:
            var completed = task
            completed.isCompleted = true
            completed.completedAt = now
            snapshot = TodaySnapshot(generatedAt: now, items: [completed])
        case .overdue:
            snapshot = TodaySnapshot(generatedAt: now, items: [overdue])
        case .addedToInbox:
            // An account is open on the iPhone, so the dictated task is for it.
            snapshot = TodaySnapshot(generatedAt: now, items: [task], accountKey: "fixture-account")
        case .notSynced:
            // The German reference case of audit U5: a title of eight lines at 40 mm and AX3,
            // due three days ago. An account is open, so the Watch can complete it.
            let plumberID = Fixtures.SampleTask.callPlumber.id(language)
            var plumber = try #require(fixture.items.first { $0.id == plumberID })
            plumber.due = overdue.due
            plumber.isOverdue = true
            snapshot = TodaySnapshot(generatedAt: now, items: [plumber], accountKey: "fixture-account")
        default:
            snapshot = TodaySnapshot(generatedAt: now, items: [task])
        }
        let store = WatchTodayStore.inMemory(snapshot: snapshot, calendar: calendar, now: { now })
        if screen == .addedToInbox {
            // "… tomorrow 15:00", while the iPhone is out of reach: "Saved on Watch".
            #expect(store.addFromDictation(store.dictation(task.title + " tomorrow 15:00")))
        }
        if screen == .notSynced {
            // Completed on the Watch, refused by the server: open again, "Not synced". A refusal
            // is final, so nothing is sent again while the screens are drawn.
            let plumber = try #require(snapshot.items.first)
            #expect(store.complete(plumber.id))
            let change = try #require(store.queue.changes.last)
            #expect(store.receive(.ack(.rejected(change.id, reason: "forbidden"))))
            #expect(store.content().row(for: plumber.id)?.change == .rejected(reason: "forbidden"))
            #expect(store.content().row(for: plumber.id)?.isCompleted == false)
        }
        let model = WatchTodayModel(
            store: store, link: SimulatedPhoneLink(isPhoneReachable: screen != .addedToInbox))
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__/WatchScreenSnapshotTests")
        for variant in screen.variants {
            let view = content(for: screen, model: model, task: task)
                .padding(.horizontal, 8)
                // As at the root of the app: the accent, and Always On's redaction.
                .watchAppearance()
                .environment(\.isLuminanceReduced, variant.isLuminanceReduced)
                .environment(\.dynamicTypeSize, variant.dynamicTypeSize)
                .environment(\.locale, locale)
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
                .environment(\.watchReferenceTime, now)
            let name = [display.rawValue, variant.rawValue, language.rawValue].joined(separator: "-")
            if let failure = verifySnapshot(
                of: view, as: watchImage(on: display), named: name, snapshotDirectory: folder.path,
                testName: screen.rawValue)
            {
                Issue.record(Comment(rawValue: failure))
            }
        }
    }

    @ViewBuilder
    private func content(for screen: Screen, model: WatchTodayModel, task: TodaySnapshot.Item) -> some View {
        switch screen {
        // ImageRenderer draws nothing for a ScrollView: the detail and the review page
        // are drawn as what they scroll.
        case .detail:
            WatchTaskDetailContent(model: model, route: WatchTaskRoute(id: task.id, account: model.phoneAccount))
        case .capture:
            WatchCaptureEntry { _ in }
        case .confirmation:
            WatchCaptureConfirmationContent(title: task.title) {}
        case .confirmationWithDate:
            // "… tomorrow at 3pm", as the Watch read it at the reference time.
            let dictation = model.dictation(task.title + " tomorrow 15:00")
            WatchCaptureConfirmationContent(title: dictation.title, due: dictation.due, removeDate: {}, add: {})
        case .notSaved:
            // The review scrolls here. ImageRenderer cannot render the native edit field below.
            WatchCaptureNotSavedNotice(retry: {})
        case .today, .signedOut, .allDone, .overdue, .notSynced:
            list(of: model)
        case .lists, .favoriteProjects, .longProjectName, .nextSevenDays:
            if let lists = model.lists {
                let scope = WatchListScope(account: model.phoneAccount, lists: lists)
                if screen == .nextSevenDays {
                    rows(WatchListView(model: model, id: .upcoming, scope: scope, path: .constant([])).sections)
                } else {
                    rows(
                        WatchListsView(model: model, scope: scope, path: .constant([])).sections,
                        lastGroupOnly: screen == .favoriteProjects || screen == .longProjectName)
                }
            }
        case .addedToInbox:
            // Only the last group, so the dictated row is in the picture on 40 mm.
            list(of: model, lastGroupOnly: true)
        }
    }

    /// ImageRenderer draws SwiftUI content. Unwrap the production List's sections so system
    /// list hosting and navigation chrome do not become placeholders.
    private func list(of model: WatchTodayModel, lastGroupOnly: Bool = false) -> some View {
        rows(WatchTodayView(model: model).sections, lastGroupOnly: lastGroupOnly)
    }

    private func rows(_ content: some View, lastGroupOnly: Bool = false) -> some View {
        Group(sections: content) { sections in
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lastGroupOnly ? Array(sections.suffix(1)) : Array(sections)) { section in
                    section.header.font(.headline)
                    ForEach(subviews: section.content) { row in
                        row.padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                    section.footer.font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .buttonStyle(.plain)
    }
}
