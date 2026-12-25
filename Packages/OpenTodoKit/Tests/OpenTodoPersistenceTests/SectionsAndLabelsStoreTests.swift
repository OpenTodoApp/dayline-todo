import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

private let work = Fixtures.SampleProject.work.id(.english)
private let home = Fixtures.SampleProject.home.id(.english)
private let meetings = Fixtures.SampleSection.meetings.id(.english)
private let planning = Fixtures.SampleSection.planning.id(.english)
private let errands = Fixtures.SampleLabel.errands.id(.english)
private let phone = Fixtures.SampleLabel.phone.id(.english)

/// `"heading: id id …"` per group; "-" is "No section".
private func outline(_ groups: [SectionGroup]) -> [String] {
    groups.map { ($0.section?.id.rawValue ?? "-") + ": " + $0.tasks.map(\.id.rawValue).joined(separator: " ") }
}

/// Sections and labels (WP-27) in every ``LocalStore``.
@Suite("LocalStore: sections and labels")
struct SectionsAndLabelsStoreTests {
    let now = Fixtures.referenceDate

    /// The server keeps a list that names a label twice as it was sent, so the row does too.
    @Test("A stored task takes a list that names a label twice as it is", arguments: StoreKind.allCases)
    func repeatedLabel(kind: StoreKind) async throws {
        let store = try kind.make()
        try await store.write { tx in
            for id in [errands, phone] { try tx.upsertLabel(TaskLabel(id: id, name: "Synthetic")) }
        }
        let lists: [[LabelID]] = [
            [errands], [errands, phone, errands], [errands, errands], [errands, errands], [phone, errands, phone],
            [phone], [], [phone, phone],
        ]
        for (index, labels) in lists.enumerated() {
            // Everything else that changed in the same write is stored with it.
            let task = TaskItem(
                id: "t", title: "Synthetic \(index)", notes: "Note \(index)", priority: index % 4 + 1, labelIDs: labels,
                createdAt: now, position: Double(index))
            try await store.write { try $0.upsertTask(task) }
            #expect(try await store.task("t") == task)
            #expect(try await store.searchSnapshot("Synthetic \(index)").map(\.id) == ["t"])
            for label in [errands, phone] {
                #expect(try await store.labelTasksSnapshot(label).map(\.id) == (labels.contains(label) ? ["t"] : []))
            }
        }
    }

    @Test("Sections, grouped project, labels and label tasks on the fixture sample", arguments: StoreKind.allCases)
    func fixtureQueries(kind: StoreKind) async throws {
        let store = try kind.make()
        let data = Fixtures.sample(.english)
        try await seed(store, data)

        #expect(try await store.sectionsSnapshot(work).map(\.id) == [meetings, planning])
        #expect(try await store.sectionsSnapshot(Fixtures.SampleProject.garden.id(.english)) == [])
        #expect(
            outline(try await store.groupedProjectSnapshot(work)) == [
                "-: \(T.expenseReport.en) \(T.prepareSlides.en) \(T.onboardingGuide.en) \(T.teamOffsite.en) "
                    + "\(T.quarterPlan.en) \(T.returnContract.en) \(T.summerParty.en)",
                "\(meetings): \(T.standUpNotes.en) \(T.tokyoCall.en) \(T.newYorkReview.en)",
                "\(planning): ",
            ])
        #expect(
            outline(try await store.groupedProjectSnapshot(home)) == [
                "-: \(T.longTitle.en) \(T.labelBoxes.en) \(T.renewPassport.en) \(T.packGymBag.en) "
                    + "\(T.cancelMembership.en) \(T.paintShed.en)",
                "\(Fixtures.SampleSection.longName.id(.english)): ",
            ])
        // The grouped project holds exactly the tasks of the plain project query.
        let grouped = try await store.groupedProjectSnapshot(work).flatMap(\.tasks)
        #expect(Set(grouped) == Set(try await store.projectSnapshot(work)))

        #expect(try await store.labelsSnapshot() == data.labels.sortedForList())
        #expect(try await store.labelTasksSnapshot(errands).map(\.id) == [T.buyMilk.en])
        #expect(try await store.labelTasksSnapshot(phone) == [])
        #expect(try await store.labelTasksSnapshot("unknown") == [])

        // Rows read back unchanged.
        for section in data.sections {
            #expect(try await store.write { try $0.section(section.id) } == section)
        }
        for label in data.labels {
            #expect(try await store.write { try $0.label(label.id) } == label)
        }
        #expect(try await store.write { try $0.allSections() }.count == data.sections.count)
        #expect(try await store.write { try $0.allLabels() }.count == data.labels.count)
    }

    @Test("Orphan sections: a deleted project hides its sections; restoring shows them again",
          arguments: StoreKind.allCases)
    func orphanSections(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        // A section whose project this device has not received is shown like its tasks.
        let loose = ProjectSection(id: "loose", name: "Loose", projectID: "not-yet-received", position: 1)
        try await store.write { try $0.upsertSection(loose) }
        #expect(try await store.sectionsSnapshot("not-yet-received") == [loose])

        try await store.write { try $0.setProjectDeletedAt(work, now) }
        #expect(try await store.sectionsSnapshot(work) == [])
        #expect(try await store.groupedProjectSnapshot(work) == [])
        // The rows are kept, only hidden.
        #expect(try await store.write { try $0.section(meetings) }?.isDeleted == false)

        try await store.write { try $0.setProjectDeletedAt(work, nil) }
        #expect(try await store.sectionsSnapshot(work).map(\.id) == [meetings, planning])
    }

    @Test("A deleted section disappears; tasks still pointing at it are listed under No section",
          arguments: StoreKind.allCases)
    func deletedSection(kind: StoreKind) async throws {
        let store = try kind.make()
        let data = Fixtures.sample(.english)
        try await seed(store, data)
        var gone = try #require(data.sections.first { $0.id == meetings })
        gone.deletedAt = now
        try await store.applyServerChanges(ServerChanges(sections: [gone], cursor: 0))

        #expect(try await store.sectionsSnapshot(work).map(\.id) == [planning])
        let groups = try await store.groupedProjectSnapshot(work)
        #expect(groups.map(\.id) == [nil, planning])
        #expect(groups.first?.tasks == (try await store.projectSnapshot(work)))
        #expect(try await store.task(T.standUpNotes.en)?.sectionID == meetings)
        #expect(try await store.write { try $0.section(meetings) }?.deletedAt == now)
    }

    @Test("Deleted and unknown labels are hidden; label tasks skip completed, deleted and hidden-project tasks",
          arguments: StoreKind.allCases)
    func labelVisibility(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let created = now.addingTimeInterval(-3_600)
        let tasks = [
            TaskItem(id: "open-b", title: "B", labelIDs: [phone, "never-received"], createdAt: created, position: 2),
            TaskItem(id: "open-a", title: "A", labelIDs: [phone], projectID: home, createdAt: created, position: 2),
            TaskItem(id: "done", title: "Done", labelIDs: [phone], completedAt: now, createdAt: created),
            TaskItem(id: "deleted", title: "Deleted", labelIDs: [phone], deletedAt: now, createdAt: created),
            TaskItem(id: "in-gone", title: "Gone", labelIDs: [phone], projectID: "gone", createdAt: created),
            TaskItem(id: "other", title: "Other", labelIDs: [errands], createdAt: created),
        ]
        try await store.write { tx in
            for task in tasks { try tx.upsertTask(task) }
            try tx.upsertProject(Project(id: "gone", name: "Gone"))
            try tx.setProjectDeletedAt("gone", now)
        }
        #expect(try await store.labelTasksSnapshot(phone).map(\.id) == ["open-a", "open-b"])

        // A deleted label: hidden from the list, its page is empty, tasks keep the ID.
        let deleted = TaskLabel(id: phone, name: "Phone", color: "#7048e8", position: 2_000, deletedAt: now)
        try await store.applyServerChanges(ServerChanges(labels: [deleted], cursor: 0))
        #expect(try await store.labelsSnapshot().map(\.id).contains(phone) == false)
        #expect(try await store.labelTasksSnapshot(phone) == [])
        #expect(try await store.task("open-a")?.labelIDs == [phone])

        // Restored by the server: back.
        var restored = deleted
        restored.deletedAt = nil
        try await store.applyServerChanges(ServerChanges(labels: [restored], cursor: 0))
        #expect(try await store.labelTasksSnapshot(phone).map(\.id) == ["open-a", "open-b"])
    }

    @Test("Purging a section or label removes the row; tasks keep their references", arguments: StoreKind.allCases)
    func purge(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        try await store.applyServerChanges(ServerChanges(purged: [.section(meetings), .label(errands)], cursor: 1))
        #expect(try await store.write { try $0.section(meetings) } == nil)
        #expect(try await store.write { try $0.label(errands) } == nil)
        #expect(try await store.sectionsSnapshot(work).map(\.id) == [planning])
        #expect(try await store.labelTasksSnapshot(errands) == [])
        #expect(try await store.task(T.buyMilk.en)?.labelIDs == [errands])
        #expect(try await store.task(T.standUpNotes.en)?.sectionID == meetings)
    }

    @Test("A crash while applying server changes stores no section or label", arguments: StoreKind.allCases)
    func atomic(kind: StoreKind) async throws {
        let faults = FaultSwitch()
        let store = try kind.make(faults: faults)
        faults.fail(at: .serverRowsWritten)
        await #expect(throws: SimulatedCrash.self) {
            try await store.applyServerChanges(ServerChanges(
                sections: [ProjectSection(id: "s", name: "S", projectID: "p", position: 1)],
                labels: [TaskLabel(id: "l", name: "L", position: 1)], cursor: 1))
        }
        #expect(try await store.sectionsSnapshot("p") == [])
        #expect(try await store.labelsSnapshot() == [])
        faults.fail(at: nil)
        try await store.applyServerChanges(ServerChanges(
            sections: [ProjectSection(id: "s", name: "S", projectID: "p", position: 1)],
            labels: [TaskLabel(id: "l", name: "L", position: 1)], cursor: 1))
        #expect(try await store.sectionsSnapshot("p").map(\.id) == ["s"])
        #expect(try await store.labelsSnapshot().map(\.id) == ["l"])
    }

    @Test("Observed section and label queries follow every change", arguments: StoreKind.allCases)
    func observe(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let sections = store.observeSections(work)
        let grouped = store.observeGroupedProject(work)
        let labels = store.observeLabels()
        let labelTasks = store.observeLabelTasks(phone)
        #expect(await value(from: sections)?.count == 2)
        #expect(await value(from: grouped)?.count == 3)
        #expect(await value(from: labels)?.count == 3)
        #expect(await value(from: labelTasks) == [])

        let renamed = ProjectSection(id: planning, name: "Plan", projectID: work, position: 500)
        try await store.write { tx in
            try tx.upsertSection(renamed)
            try tx.upsertLabel(TaskLabel(id: "new", name: "New", position: 0))
            var milk = try #require(try tx.task(T.buyMilk.en))
            milk.labelIDs.append(phone)
            try tx.upsertTask(milk)
        }
        #expect(await value(from: sections) { $0.first?.id == planning }?.first == renamed)
        #expect(await value(from: grouped) { $0.dropFirst().first?.id == planning } != nil)
        #expect(await value(from: labels) { $0.first?.id == "new" }?.count == 4)
        #expect(await value(from: labelTasks) { !$0.isEmpty }?.map(\.id) == [T.buyMilk.en])

        // Moving a task into a section regroups it.
        try await store.write { tx in
            var task = try #require(try tx.task(T.quarterPlan.en))
            task.sectionID = planning
            try tx.upsertTask(task)
        }
        let regrouped = await value(from: grouped) { groups in
            groups.first { $0.id == planning }?.tasks.map(\.id) == [T.quarterPlan.en]
        }
        #expect(regrouped != nil)
    }
}

/// The SQLite side of WP-27: migration v4.
@Suite("SQLiteLocalStore: migration v4")
struct SQLiteMigrationV4Tests {
    @Test("A database created by v3 migrates to v4 and keeps its data; sections and labels start empty")
    func migrationFromV3() async throws {
        let url = try TemporaryDatabase.makeURL()
        let created = Fixtures.referenceDate
        do {
            let queue = try DatabaseQueue(path: url.path)
            try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v3-device" }).migrate(queue, upTo: "v3")
            try await queue.write { db in
                try db.execute(
                    sql: "INSERT INTO projects (id, name, position, color) VALUES ('p', 'Home', 1, '#e8590c')")
                try db.execute(
                    sql: """
                        INSERT INTO tasks (id, title, priority, label_ids, project_id, section_id, created_at, position)
                        VALUES ('t', 'Kept', 4, '["l"]', 'p', 's', ?, 1)
                        """,
                    arguments: [Int64(created.timeIntervalSince1970 * 1_000)])
                try db.execute(sql: "UPDATE sync_state SET cursor = 42")
                try db.execute(
                    sql: "INSERT INTO sync_meta (key, value) VALUES ('first_copy_complete', ?)",
                    arguments: [Data("true".utf8)])
            }
            let tables = try await queue.read { db in
                try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
            }
            #expect(!tables.contains("sections") && !tables.contains("labels"))
            try queue.close()
        }

        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await store.projectsSnapshot() == [Project(id: "p", name: "Home", position: 1, color: "#e8590c")])
        let task = try #require(try await store.task("t"))
        #expect(task.title == "Kept" && task.sectionID == "s" && task.labelIDs == ["l"])
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v3-device")
        #expect(try await store.syncCheckpoint().cursor == 42)
        #expect(try await store.write { try $0.syncMetadata("first_copy_complete") } == Data("true".utf8))
        #expect(try await store.sectionsSnapshot("p") == [])
        #expect(try await store.labelsSnapshot() == [])
        // Until the section arrives, the task is under No section; its label stays hidden.
        #expect(try await store.groupedProjectSnapshot("p").map(\.id) == [nil])
        #expect(try await store.labelTasksSnapshot("l") == [])

        let section = ProjectSection(id: "s", name: "Kitchen", projectID: "p", position: 1)
        let label = TaskLabel(id: "l", name: "Errands", color: "#f59e0b", position: 1)
        try await store.applyServerChanges(ServerChanges(sections: [section], labels: [label], cursor: 42))
        let reopened = try SQLiteLocalStore(fileURL: url)
        #expect(try await reopened.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await reopened.groupedProjectSnapshot("p").map(\.id) == ["s"])
        #expect(try await reopened.labelTasksSnapshot("l").map(\.id) == ["t"])
    }

    @Test("Section headings use their index")
    func sectionQueryPlan() async throws {
        let url = try TemporaryDatabase.makeURL()
        _ = try SQLiteLocalStore(fileURL: url)
        let queue = try DatabaseQueue(path: url.path)
        let plan = try await queue.read { db in
            try Row.fetchAll(
                db, sql: "EXPLAIN QUERY PLAN SELECT * FROM sections s WHERE s.project_id = 'p' AND s.deleted_at IS NULL"
            ).map { $0["detail"] as String }.joined(separator: " | ")
        }
        #expect(plan.contains("sections_by_project"), "\(plan)")
    }
}
