#if os(macOS)
import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization
import Testing
@testable import OpenTodoRepository

/// Issue #81 on real servers: a backup from before its owner first shared a project is put back.
/// Run through scripts/qa/owner_restore_loopback.py, which starts a disposable OpenTodo for each
/// case, restores its backup and reads what each account can reach. Synthetic data only.
///
/// Three installations with databases on disk take part: two of the owner and one of the member.
/// The tests judge what the server and the devices hold in the end, not how Dayline gets there:
/// - The owner has the project once and complete, unsent changes included, on the server and on
///   both devices. It is private again.
/// - The former member's device sends nothing of it, and nothing of it is in that account.
/// - Both accounts still get back what was only theirs.
/// - Of a project the backup does not have, the former owner's devices send and delete nothing, and
///   try neither. They keep it aside, out of every table the app reads: whole, with the changes that
///   were never sent under their own IDs and clocks. They say that its ownership is not confirmed
///   (owner decision of 24 December 2026). Dismissing that on one of them ends the warning there and
///   changes nothing else.
@Suite(
    "An owner's project after a server restore", .serialized, .timeLimit(.minutes(20)),
    .enabled(if: ProcessInfo.processInfo.environment["DAYLINE_OWNER_RESTORE_FIXTURE"] != nil))
struct OwnerRestoreLoopbackTests {
    enum Order: String, CaseIterable, CustomTestStringConvertible {
        case memberFirst = "member-first"
        case ownerFirst = "owner-first"

        var testDescription: String { rawValue }
    }

    @Test("The backup has the project as its owner's private one", arguments: Order.allCases)
    func sharedAfterTheBackup(order: Order) async throws {
        let world = try await World(order.rawValue)
        try await world.createProject()
        try await world.desk.backup()
        try await world.shareAndWork()
        try await world.changeOffline()

        // What the server holds before any device has contacted it again.
        let restored = try await world.restore()
        try #require(restored.owner.projectStatus == 200 && restored.owner.projectRole == "owner")
        try #require(restored.owner.projectMembers == [world.ownerID] && restored.member.projectStatus == 404)
        try #require(Set(world.tasks(restored.owner).keys) == [.kept, .retitled, .trashed].names)
        try #require(world.traces(in: restored.member).isEmpty)

        switch order {
        case .memberFirst:
            try await world.recover(world.member)
            let early = try await world.desk.view(world)
            #expect(world.traces(in: early.member) == [], "In the former member's account before the owner synced")
            // The device without unsent changes goes first.
            try await world.recover(world.second)
            try await world.recover(world.first)
        case .ownerFirst:
            try await world.recover(world.first)
            let early = try await world.desk.view(world)
            #expect(
                world.differences(world.tasks(early.owner), World.ownerRows(unsent: true)) == [],
                "The owner's account before another device synced")
            try await world.recover(world.member)
            try await world.recover(world.second)
        }
        let outcomes = try await world.settle()
        #expect(outcomes.allSatisfy { $0 == .completed }, "Last syncs of the owner's two devices and the member's")

        let end = try await world.desk.view(world)
        checkFormerMember(world, end)
        try await checkFormerMemberDevice(world)

        // The owner's account, seen from outside.
        #expect(world.differences(world.tasks(end.owner), World.ownerRows(unsent: true)) == [], "The owner's account")
        #expect(end.owner.entities["project"]?[world.plan.rawValue]?["name"] == .string(World.planName))
        #expect(end.owner.entities["section"]?[world.section.rawValue]?["name"] == .string(World.sectionName))
        #expect(end.owner.entities["comment"]?[world.comment.rawValue]?["body"] == .string(World.commentText))
        let arrivals = try world.arrivals(in: end.owner)
        #expect(arrivals == World.unsentArrivals, "Each unsent change arrives once")
        let unsent = try #require(world.before[world.first.name]).unsent.map(\.id.rawValue).sorted()
        let arrived = end.owner.ops.map(\.id).filter(Set(unsent).contains).sorted()
        #expect(arrived == unsent, "Each unsent change arrives under the ID it always had")
        // Nobody else has access to the project again.
        #expect(end.owner.projectStatus == 200 && end.owner.projectRole == "owner")
        #expect(end.owner.projectMembers == [world.ownerID])
        #expect(end.owner.shared == [world.common])

        // Both of the owner's devices.
        for device in [world.first, world.second] {
            try await checkProject(world, on: device)
            let (waiting, notice) = (try await world.waiting(on: device), try await device.notice())
            #expect(waiting == [], "Still queued on the \(device.name)")
            #expect(notice == nil, "The \(device.name) warns although nothing is missing")
            let unsentCount = try await device.repository.unsentChangeCount()
            #expect(unsentCount == 0, "What signing out of the \(device.name) would warn about")
        }
        try await world.finish()
    }

    /// Nothing on the server proves who owned the project: whoever sends it first would own it. So
    /// the former owner's devices keep it to themselves, also after a relaunch, once the warning is
    /// dismissed, and when the same backup is put back again. Other changes still go out.
    @Test("The backup does not have the project", arguments: Order.allCases)
    func createdAfterTheBackup(order: Order) async throws {
        let world = try await World("not-in-backup-" + order.rawValue)
        try await world.desk.backup()
        try await world.createProject()
        try await world.shareAndWork()
        try await world.changeOffline()

        let restored = try await world.restore()
        try #require(restored.owner.projectStatus == 404 && restored.member.projectStatus == 404)
        try #require(world.traces(in: restored.owner).isEmpty && world.traces(in: restored.member).isEmpty)

        switch order {
        case .memberFirst:
            try await world.recover(world.member)
            let early = try await world.desk.view(world)
            #expect(world.traces(in: early.member) == [], "In the former member's account before the owner synced")
            try await world.recover(world.second)
            try await world.recover(world.first)
        case .ownerFirst:
            try await world.recover(world.first)
            let early = try await world.desk.view(world)
            #expect(world.traces(in: early.owner) == [], "Made again before another device synced")
            try await world.recover(world.member)
            try await world.recover(world.second)
        }
        // How a run ends that holds something back is not judged here.
        _ = try await world.settle()
        try await checkHeldBack(world, try await world.desk.view(world), "after the restore")
        for device in [world.first, world.second] {
            let notice = try await device.notice()
            #expect(notice == Warning.unconfirmed, "What the \(device.name) says about it")
        }

        // Dismissed on the device with the unsent changes. The other one keeps its warning.
        let wasWarned = try await world.first.dismissNotice()
        #expect(wasWarned, "The first device had no warning to dismiss")
        for device in [world.first, world.second] {
            try await device.relaunch()
            _ = await device.sync()
        }
        try await checkHeldBack(world, try await world.desk.view(world), "after Dismiss")
        try await checkDismissedOnFirst(world, "after Dismiss")

        // A change that has nothing to do with the project.
        try await world.typeLater()
        _ = try await world.settle()
        let later = try await world.desk.view(world)
        try await checkHeldBack(world, later, "after a later private change", typedLater: true)
        try await checkDismissedOnFirst(world, "after a later private change")
        let arrivals = try world.arrivals(of: .typedLater, in: later.owner)
        #expect(arrivals == ["new task": 1, "its title": 1], "The later private change arrives once")
        let queued = try await world.waiting(on: world.first).filter { $0.contains(Item.typedLater.rawValue) }
        #expect(queued == [], "Still queued on the first device")

        // The same backup once more: nothing proves the ownership now either.
        let again = try await world.restore()
        try #require(again.owner.projectStatus == 404 && again.member.projectStatus == 404)
        try #require(world.traces(in: again.owner).isEmpty && world.traces(in: again.member).isEmpty)
        let (first, second, member) = (world.first, world.second, world.member)
        for device in order == .memberFirst ? [member, second, first] : [first, member, second] {
            try await world.recover(device)
        }
        _ = try await world.settle()
        try await checkHeldBack(
            world, try await world.desk.view(world), "after the second restore", typedLater: true)
        // Whether the first device warns again is not decided, only that it never says anything else.
        let (shown, kept) = (try await first.notice(), try await second.notice())
        #expect(shown == nil || shown == Warning.unconfirmed, "What the first device says after the second restore")
        #expect(kept == Warning.unconfirmed, "What the second device says after the second restore")
        try await world.finish()
    }

    /// A project the backup does not have: whole on both of the former owner's devices, which send
    /// nothing of it, and nowhere else.
    private func checkHeldBack(
        _ world: World, _ end: Desk.View, _ moment: String, typedLater: Bool = false
    ) async throws {
        checkFormerMember(world, end, moment)
        try await checkFormerMemberDevice(world, moment)
        let others = World.ownersOther(typedLater: typedLater)
        #expect(
            world.traces(in: end.owner) == [], "Made again in the owner's account without being asked, \(moment)")
        #expect(end.owner.projectStatus == 404, "\(moment)")
        #expect(end.owner.shared == [world.common], "\(moment)")
        #expect(world.differences(world.tasks(end.owner), others) == [], "The rest of the owner's account, \(moment)")

        // Only the first device has the changes that were typed offline.
        for (device, unsent) in [(world.first, true), (world.second, false)] {
            #expect(world.parts(device.network.sentEntities) == [], "Sent by the owner's \(device.name), \(moment)")
            #expect(
                world.parts(device.network.writtenIDs) == [],
                "Named in what the owner's \(device.name) wrote, \(moment)")
            try await checkKeptAside(world, on: device, unsent: unsent, moment)
            try await checkOutOfSight(world, on: device, typedLater: typedLater, moment)
        }
    }

    /// What the device keeps aside, read from its database file without Dayline's own code: the
    /// whole project as it was before the restore, and the changes that were never sent.
    private func checkKeptAside(_ world: World, on device: Device, unsent: Bool, _ moment: String) async throws {
        let place: Comment = "Kept aside on the \(device.name), \(moment)"
        let before = try #require(world.before[device.name])
        let parts = try await device.keptAside()
        #expect(parts.count == 1, place)
        let rows = world.rows(parts.flatMap(\.tasks))
        let expected = World.ownerRows(unsent: unsent).filter { Item.inPlan.names.contains($0.key) }
        #expect(world.differences(rows, expected) == [], place)
        #expect(parts.flatMap(\.projects).map(\.project.id) == [world.plan], place)
        #expect(parts.flatMap(\.projects).map(\.project.name) == [World.planName], place)
        #expect(parts.flatMap(\.projects).allSatisfy { $0.deletedAt == nil }, place)
        #expect(parts.flatMap(\.sections).map(\.name) == [World.sectionName], place)
        #expect(parts.flatMap(\.comments).map(\.body) == [World.commentText], place)
        // Every field with the clock and the device it was written with.
        let fields = Set(parts.flatMap(\.registers))
        #expect(world.names(of: before.fields.subtracting(fields)) == [], "Missing: \(place)")
        #expect(world.names(of: fields.subtracting(before.fields)) == [], "Not there before: \(place)")
        // The same operations: ID, command, field, value, clock and order. None was refused or sent.
        let changes = parts.flatMap(\.changes)
        #expect(changes.map(\.unsent) == before.unsent, place)
        #expect(changes.allSatisfy { Array($0.status.keys) == ["pending"] }, place)
        #expect(before.unsent.isEmpty == !unsent, place)
        let count = try await device.repository.unsentChangeCount()
        #expect(count == max(1, before.commands), "What signing out of the \(device.name) would warn about, \(moment)")
    }

    /// Nothing of the project is in a list, a search, the outbox or any table but `sync_meta`.
    private func checkOutOfSight(_ world: World, on device: Device, typedLater: Bool, _ moment: String) async throws {
        let place: Comment = "On the \(device.name), \(moment)"
        let rows = try await world.tasks(on: device)
        #expect(world.differences(rows, World.ownersOther(typedLater: typedLater)) == [], place)
        let (waiting, shown) = (try await world.waiting(on: device), try await world.shown(on: device))
        #expect(waiting == [], place)
        #expect(shown == [], place)
        let mentions = try await device.mentions(of: world.planWords)
        #expect(mentions == [], place)
        // The search does find what is there.
        let other = try await device.mentions(of: [world.id(.ownerPrivate).rawValue])
        #expect(other.contains("tasks.id") && other.contains("field_registers.entity_id"), place)
    }

    /// The first device's warning was dismissed, the second one's was not.
    private func checkDismissedOnFirst(_ world: World, _ moment: String) async throws {
        let (dismissed, kept) = (try await world.first.notice(), try await world.second.notice())
        #expect(dismissed == nil, "What the first device says \(moment)")
        #expect(kept == Warning.unconfirmed, "What the second device says \(moment)")
    }

    /// A device of the owner has the whole project, the changes typed offline included, in its
    /// database and in the app's lists. Nothing is kept aside any more.
    private func checkProject(_ world: World, on device: Device) async throws {
        let moment = "in the end"
        let rows = try await world.tasks(on: device)
        let expected = World.ownerRows(unsent: true)
        let (project, comment) = (try await device.projectName(world.plan), try await device.commentText(world.comment))
        let (section, isDeleted) = (
            try await device.sectionName(world.section), try await device.isDeleted(world.plan)
        )
        #expect(world.differences(rows, expected) == [], "On the \(device.name), \(moment)")
        #expect(project == World.planName, "On the \(device.name), \(moment)")
        #expect(section == World.sectionName, "On the \(device.name), \(moment)")
        #expect(comment == World.commentText, "On the \(device.name), \(moment)")
        #expect(!isDeleted, "The project is marked as deleted on the \(device.name), \(moment)")
        let (shown, keptAside) = (try await world.shown(on: device), try await device.keptAside())
        #expect(shown == world.planNames(without: [.memberUnsent]), "Shown on the \(device.name), \(moment)")
        #expect(keptAside.isEmpty, "On the \(device.name), \(moment)")
    }

    /// The member's account as the server shows it: its own tasks and the other shared project.
    private func checkFormerMember(_ world: World, _ end: Desk.View, _ moment: String = "in the end") {
        let own = World.membersOwn(unsent: true)
        #expect(world.traces(in: end.member) == [], "In the former member's account, \(moment)")
        #expect(end.member.projectStatus == 404, "\(moment)")
        #expect(
            Set(end.member.taskStatus.values) == [404], "Tasks of the project the former member can open, \(moment)")
        #expect(end.member.shared == [world.common], "\(moment)")
        #expect(world.differences(world.tasks(end.member), own) == [], "The member's own, \(moment)")
        // An operation the member's device sent and the server took, in whichever account it is.
        let written = (end.owner.ops + end.member.ops).filter { $0.actor == world.memberID }
        #expect(world.parts(written.map(\.entityId)) == [], "Written to the server by the former member, \(moment)")
    }

    private func checkFormerMemberDevice(_ world: World, _ moment: String = "in the end") async throws {
        let device = world.member
        #expect(world.parts(device.network.sentEntities) == [], "Sent by the former member, \(moment)")
        let rows = try await world.tasks(on: device)
        let (project, comment) = (try await device.projectName(world.plan), try await device.commentText(world.comment))
        let section = try await device.sectionName(world.section)
        let (waiting, notice) = (try await world.waiting(on: device), try await device.notice())
        let removed = Warning(hasUnconfirmedOwnership: false, hasRemovedProjects: true)
        let own = World.membersOwn(unsent: true)
        #expect(world.differences(rows, own) == [], "On the former member's device, \(moment)")
        #expect(project == nil && section == nil && comment == nil, "On the former member's device, \(moment)")
        #expect(waiting == [], "Still queued on the former member's device, \(moment)")
        let (keptAside, mentions) = (try await device.keptAside(), try await device.mentions(of: world.planWords))
        #expect(keptAside.isEmpty && mentions == [], "On the former member's device, \(moment)")
        #expect(notice == removed, "What the former member's device says about it, \(moment)")
    }
}

// MARK: - The scenario

extension OwnerRestoreLoopbackTests {
    /// The tasks of the scenario. The names appear in the results instead of IDs.
    fileprivate enum Item: String, CaseIterable {
        // Part of the backup, unless the backup does not have the project.
        case kept, retitled, trashed
        // Added to the shared project after the backup, and synced everywhere.
        case later, repeating, second, theirs
        // Typed into the shared project offline, after the last sync before the restore.
        case ownerUnsent, memberUnsent
        // Never shared. Created after the backup.
        case ownerPrivate, neverShared, memberPrivate, memberPrivateUnsent
        // Never shared. Typed by the owner after the warning was dismissed.
        case typedLater

        static let inPlan: [Item] = [
            .kept, .retitled, .trashed, .later, .repeating, .second, .theirs, .ownerUnsent, .memberUnsent,
        ]
    }

    /// What the server and the devices have to agree on.
    fileprivate struct Row: Hashable, CustomStringConvertible {
        var title: String
        var notes: String?
        var priority = TaskItem.defaultPriority
        var due: String?
        var recurrence: String?
        /// `plan`, `other` or `nil` for none.
        var project: String?
        var isInSection = false
        var isCompleted = false
        var isDeleted = false

        var description: String {
            var parts = ["\"\(title)\""]
            if let notes { parts.append("note \"\(notes)\"") }
            if priority != TaskItem.defaultPriority { parts.append("priority \(priority)") }
            if let due { parts.append("due \(due)") }
            if let recurrence { parts.append(recurrence) }
            parts.append(project.map { "project \($0)" } ?? "no project")
            if isInSection { parts.append("in the section") }
            if isCompleted { parts.append("completed") }
            if isDeleted { parts.append("deleted") }
            return parts.joined(separator: ", ")
        }
    }

    fileprivate final class World {
        static let planName = "Synthetic plan"
        static let sectionName = "Synthetic phase"
        static let commentText = "Comment by the owner"
        static let day = CalendarDay(year: 2032, month: 3, day: 15)

        let desk: Desk
        let common: String
        let ownerID: String
        let memberID: String
        let plan = ProjectID.generate()
        /// The owner's project that is never shared.
        let other = ProjectID.generate()
        let section = SectionID.generate()
        let comment = CommentID.generate()
        let ids: [Item: TaskID]
        let first: Device
        let second: Device
        let member: Device
        private let names: [String: String]
        /// The shared project and everything in it.
        private let planParts: [String: String]
        /// What the owner's devices had of it when they last quit before the restore, by device.
        private(set) var before: [String: Local] = [:]

        init(_ scenario: String) async throws {
            let path = try #require(ProcessInfo.processInfo.environment["DAYLINE_OWNER_RESTORE_FIXTURE"])
            desk = try Desk(fixture: URL(fileURLWithPath: path), scenario: scenario)
            let start = try await desk.start()
            common = start.common
            ownerID = start.owner.id
            memberID = start.member.id
            let ids = Dictionary(uniqueKeysWithValues: Item.allCases.map { ($0, TaskID.generate()) })
            self.ids = ids
            names = Dictionary(uniqueKeysWithValues: ids.map { ($0.value.rawValue, $0.key.rawValue) })
            planParts = names.filter { Item.inPlan.names.contains($0.value) }.merging([
                plan.rawValue: "the project", section.rawValue: "its section", comment.rawValue: "its comment",
            ]) { old, _ in old }
            try #require(start.owner.tokens.count == 2 && start.member.tokens.count == 1)
            let folder = desk.folder.appendingPathComponent(scenario + "-devices", isDirectory: true)
            func device(_ name: String, _ account: Desk.Start.Account, _ token: Int) async throws -> Device {
                try await Device(
                    name, port: start.port, user: account.id, token: account.tokens[token],
                    file: folder.appendingPathComponent(name).appendingPathComponent("store.sqlite"))
            }
            first = try await device("first device", start.owner, 0)
            second = try await device("second device", start.owner, 1)
            member = try await device("member's device", start.member, 0)
        }

        private var devices: [Device] { [first, second, member] }

        func id(_ item: Item) throws -> TaskID { try #require(ids[item]) }

        // MARK: Steps

        /// The owner's private project, on both devices.
        func createProject() async throws {
            try await createProject(plan, name: Self.planName)
            try await first.repository.perform(
                StructureCommand(.createSection(section, projectID: plan, name: Self.sectionName)))
            try await create(.kept, on: first, "Kept", notes: "Original note", project: plan, section: section)
            try await create(.retitled, on: first, "Before the offline edit", project: plan)
            try await create(.trashed, on: first, "Trashed after the backup", project: plan)
            try await sync(first, second)
            try #require(try await second.projectName(plan) == Self.planName)
        }

        /// The first invitation, then changes from every side that all three devices have.
        func shareAndWork() async throws {
            try await desk.share(plan)
            try await sync(first, second, member)
            try #require(try await member.projectName(plan) == Self.planName)

            try await create(.later, on: first, "Completed offline", project: plan)
            try await create(.repeating, on: first, "Every week", project: plan) { task in
                task.due = .allDay(Self.day)
                task.serverFacts.recurrence = "every week"
            }
            try await first.repository.perform(.delete(try await first.stored(id(.trashed))))
            let words = TaskComment(
                id: comment, taskID: try id(.kept), authorID: ownerID, body: Self.commentText, createdAt: Date())
            try await first.repository.perform(.addComment(id: .generate(), comment: words))
            try await create(.ownerPrivate, on: first, "Only the owner's")
            try await createProject(other, name: "Never shared")
            try await create(.neverShared, on: first, "In a project never shared", project: other)

            try await create(.second, on: second, "Added on the second device", project: plan)
            try await edit(.kept, on: second) { $0.due = .allDay(Self.day) }
            try await create(.theirs, on: member, "Added by the member", project: plan)
            try await edit(.kept, on: member) { $0.priority = 2 }
            try await create(.memberPrivate, on: member, "Only the member's")
            try await sync(first, second, member)
            try await sync(first, second, member)

            // Everything arrived, on the server and on the devices. Otherwise the rest proves nothing.
            let view = try await desk.view(self)
            let shared = Self.ownerRows(unsent: false).filter { Item.inPlan.names.contains($0.key) }
            let members = shared.merging(Self.membersOwn(unsent: false)) { old, _ in old }
            try #require(differences(tasks(view.owner), Self.ownerRows(unsent: false)) == [])
            try #require(differences(tasks(view.member), members) == [])
            for device in [first, second] {
                try #require(differences(try await tasks(on: device), Self.ownerRows(unsent: false)) == [])
            }
            try #require(differences(try await tasks(on: member), members) == [])
            try #require(view.owner.projectMembers.sorted() == [ownerID, memberID].sorted())
            try #require(view.owner.shared.sorted() == [common, plan.rawValue].sorted())
        }

        /// Changes that no server has seen when the backup is restored. The app quits afterwards.
        func changeOffline() async throws {
            for device in devices { device.network.fault = .offline }
            try await create(.ownerUnsent, on: first, "Typed offline by the owner", project: plan, section: section)
            try await edit(.retitled, on: first) { $0.title = "Retitled offline" }
            try await first.repository.perform(.complete(try await first.stored(id(.later)), at: Date()))
            // The member's first unsent change is a new task. The two edits after it are of tasks
            // that a restored server does not know.
            try await create(.memberUnsent, on: member, "Typed offline by the member", project: plan)
            try await edit(.theirs, on: member) { $0.title = "Retitled offline by the member" }
            try await edit(.later, on: member) { $0.notes = "Note typed offline by the member" }
            try await create(.memberPrivateUnsent, on: member, "Only the member's, typed offline")
            for device in devices {
                let report = await device.sync()
                try #require(report.outcome == .stopped(.offline))
                try await device.relaunch()
            }
            for device in [first, member] { try #require(try await !waiting(on: device).isEmpty) }
            for device in [first, second] { before[device.name] = try await local(on: device) }
        }

        private func local(on device: Device) async throws -> Local {
            let (fields, ops) = try await device.repository.store.read { tx in
                (try tx.fieldRegisters(), try tx.pendingOps(.all, limit: nil))
            }
            return Local(
                fields: Set(fields.filter { planParts[$0.entity.id] != nil }),
                unsent: ops.filter { planParts[$0.entity.id] != nil }.map(Unsent.init))
        }

        func restore() async throws -> Desk.View {
            let before = try await desk.view(self)
            try await desk.restore()
            let restored = try await desk.view(self)
            try #require(!restored.owner.generation.isEmpty && restored.owner.generation != before.owner.generation)
            for device in devices { device.network.forgetSent() }
            return restored
        }

        /// The device finds the restored server on a bad connection: it goes after the first
        /// answer, and then with an upload that the server took but could not confirm. The app
        /// starts anew each time, so only what is on disk counts.
        func recover(_ device: Device) async throws {
            for fault in [Network.Fault.afterNextSync, .duringNextUpload, .none] {
                device.network.fault = fault
                _ = await device.sync()
                try await device.relaunch()
            }
        }

        /// Rounds in which every device hears from the others, the last one after a relaunch.
        func settle() async throws -> [SyncRunReport.Outcome] {
            for _ in 0..<2 {
                for device in devices { _ = await device.sync() }
            }
            var outcomes: [SyncRunReport.Outcome] = []
            for device in devices {
                try await device.relaunch()
                outcomes.append(await device.sync().outcome)
            }
            return outcomes
        }

        /// A private task typed on the first device once its warning is dismissed. The server takes
        /// it, but the answer and the connection are lost, and the app starts anew.
        func typeLater() async throws {
            try await create(.typedLater, on: first, "Typed after the warning")
            first.network.fault = .duringNextUpload
            _ = await first.sync()
            #expect(first.network.fault == .offline, "No upload with the later private change was cut off")
            try await first.relaunch()
            first.network.fault = .none
        }

        /// The launcher tells a case that ran to its end from a skipped one.
        func finish() async throws {
            for device in devices { try await device.close() }
            try Data().write(to: desk.folder.appendingPathComponent(desk.scenario + ".finished"))
        }

        private func sync(_ devices: Device...) async throws {
            for device in devices {
                let report = await device.sync()
                try #require(report.outcome == .completed && report.refused.isEmpty)
            }
        }

        private func createProject(_ id: ProjectID, name: String) async throws {
            let intent = StructureIntent.createProject(
                id, name: name, color: "#3b82f6", parentID: nil, workspaceID: nil)
            try await first.repository.perform(StructureCommand(intent))
        }

        private func create(
            _ item: Item, on device: Device, _ title: String, notes: String? = nil, project: ProjectID? = nil,
            section: SectionID? = nil, _ change: (inout TaskItem) -> Void = { _ in }
        ) async throws {
            var task = TaskItem(
                id: try id(item), title: title, notes: notes, projectID: project, sectionID: section, createdAt: Date())
            change(&task)
            try await device.repository.perform(.create(id: .generate(), task: task))
        }

        private func edit(_ item: Item, on device: Device, _ change: (inout TaskItem) -> Void) async throws {
            let current = try await device.stored(id(item))
            var edited = current
            change(&edited)
            try await device.repository.perform(try #require(Command.update(current, to: edited)))
        }

        // MARK: What has to be there

        /// Every task of the owner's account, with or without the changes typed offline.
        static func ownerRows(unsent: Bool, typedLater: Bool = false) -> [String: Row] {
            var rows: [Item: Row] = [
                .kept: Row(
                    title: "Kept", notes: "Original note", priority: 2, due: day.description, project: "plan",
                    isInSection: true),
                .retitled: Row(title: unsent ? "Retitled offline" : "Before the offline edit", project: "plan"),
                .trashed: Row(title: "Trashed after the backup", project: "plan", isDeleted: true),
                .later: Row(title: "Completed offline", project: "plan", isCompleted: unsent),
                .repeating: Row(
                    title: "Every week", due: day.description, recurrence: "every week", project: "plan"),
                .second: Row(title: "Added on the second device", project: "plan"),
                .theirs: Row(title: "Added by the member", project: "plan"),
            ]
            if unsent {
                rows[.ownerUnsent] = Row(title: "Typed offline by the owner", project: "plan", isInSection: true)
            }
            return rows.named.merging(ownersOther(typedLater: typedLater)) { old, _ in old }
        }

        /// The owner's tasks outside the shared project.
        static func ownersOther(typedLater: Bool) -> [String: Row] {
            var rows: [Item: Row] = [
                .ownerPrivate: Row(title: "Only the owner's"),
                .neverShared: Row(title: "In a project never shared", project: "other"),
            ]
            if typedLater { rows[.typedLater] = Row(title: "Typed after the warning") }
            return rows.named
        }

        static func membersOwn(unsent: Bool) -> [String: Row] {
            var rows: [Item: Row] = [.memberPrivate: Row(title: "Only the member's")]
            if unsent { rows[.memberPrivateUnsent] = Row(title: "Only the member's, typed offline") }
            return rows.named
        }

        /// The owner's offline changes, each with how often the server took it.
        static let unsentArrivals = ["new task": 1, "its title": 1, "new title": 1, "completion": 1]

        func arrivals(in reach: Desk.Reach) throws -> [String: Int] {
            let (new, retitled, later) = (try id(.ownerUnsent), try id(.retitled), try id(.later))
            func count(_ task: TaskID, _ field: String, _ isMeant: (JSONValue) -> Bool) -> Int {
                reach.ops.count { $0.entityId == task.rawValue && $0.field == field && isMeant($0.value) }
            }
            return [
                "new task": count(new, "created_at") { _ in true },
                "its title": count(new, "title") { _ in true },
                "new title": count(retitled, "title") { $0 == .string("Retitled offline") },
                "completion": count(later, "completed_at") { $0 != .null },
            ]
        }

        /// How often the server took a new task.
        func arrivals(of item: Item, in reach: Desk.Reach) throws -> [String: Int] {
            let task = try id(item).rawValue
            func count(_ field: String) -> Int { reach.ops.count { $0.entityId == task && $0.field == field } }
            return ["new task": count("created_at"), "its title": count("title")]
        }

        // MARK: What is there

        /// The shared project's own parts among `entities`, by name.
        func parts(_ entities: some Sequence<String>) -> [String] {
            Set(entities.compactMap { planParts[$0] }).sorted()
        }

        /// What an account holds of the shared project, also a copy that only names the project.
        func traces(in reach: Desk.Reach) -> [String] {
            let naming = Set(reach.ops.filter { $0.value == .string(plan.rawValue) }.map(\.entityId))
            return parts(reach.ops.map(\.entityId)) + naming.filter { planParts[$0] == nil }.map(name).sorted()
        }

        /// Every task the server gives an account, by name.
        func tasks(_ reach: Desk.Reach) -> [String: Row] {
            var rows: [String: Row] = [:]
            for (id, fields) in reach.entities["task"] ?? [:] {
                func text(_ field: String) -> String? {
                    guard case .string(let value)? = fields[field], !value.isEmpty else { return nil }
                    return value
                }
                func isSet(_ field: String) -> Bool { (fields[field] ?? .null) != .null }
                var row = Row(title: text("title") ?? "")
                row.notes = text("description")
                if case .number(let priority)? = fields["priority"] { row.priority = Int(priority) }
                if case .object(let due)? = fields["due"], case .string(let date)? = due["date"] { row.due = date }
                row.recurrence = text("recurrence")
                row.project = text("project_id").map(projectLabel)
                row.isInSection = text("section_id") == section.rawValue
                row.isCompleted = isSet("completed_at")
                row.isDeleted = isSet("deleted_at")
                rows[name(id)] = row
            }
            return rows
        }

        /// Every task in a device's database, shown or not, by name.
        func tasks(on device: Device) async throws -> [String: Row] {
            rows(try await device.allTasks(Array(ids.values)))
        }

        func rows(_ tasks: [TaskItem]) -> [String: Row] {
            var rows: [String: Row] = [:]
            for task in tasks {
                rows[name(task.id.rawValue)] = Row(
                    title: task.title, notes: task.notes.flatMap { $0.isEmpty ? nil : $0 }, priority: task.priority,
                    due: task.due?.date.description, recurrence: task.serverFacts.recurrence,
                    project: task.projectID.map { projectLabel($0.rawValue) },
                    isInSection: task.sectionID == section, isCompleted: task.isCompleted, isDeleted: task.isDeleted)
            }
            return rows
        }

        /// What the app's lists, counts, search and reminders show of the shared project, by name.
        func shown(on device: Device) async throws -> [String] {
            let repository = device.repository
            var tasks: [TaskItem] = []
            for id in ids.values {
                if let task = try await repository.currentTask(id) { tasks.append(task) }
            }
            let inbox = try #require(await firstValue(from: repository.inbox()))
            // Otherwise an empty answer would prove nothing.
            try #require(inbox.contains { $0.id == ids[.ownerPrivate] })
            tasks += inbox
            tasks += try #require(await firstValue(from: repository.project(plan)))
            tasks += try #require(await firstValue(from: repository.completed(.all, limit: 100))).tasks
            for word in ["offline", "Added", "week", "Kept"] {
                tasks += try #require(await firstValue(from: repository.search(word)))
            }
            let reminders = try await repository.reminderSnapshot()
            tasks += reminders.tasks
            var shown = Set(tasks.map(\.id.rawValue) + tasks.compactMap(\.projectID?.rawValue))
            for item in try #require(await firstValue(from: repository.trash())) {
                switch item.id {
                case .task(let id): shown.insert(id.rawValue)
                case .project(let id): shown.insert(id.rawValue)
                }
            }
            shown.formUnion((try await repository.currentProjects() + reminders.projects).map(\.id.rawValue))
            shown.formUnion(try await repository.currentSections(plan).map(\.id.rawValue))
            let comments = try #require(await firstValue(from: repository.comments(of: id(.kept))))
            shown.formUnion(comments.map(\.id.rawValue))
            let completed = try #require(await firstValue(from: repository.completedTaskCounts()))
            shown.formUnion(completed.keys.map(\.rawValue))
            return parts(shown)
        }

        /// The IDs and the texts of the shared project and of everything in it.
        var planWords: [String] {
            let titles = [true, false].flatMap { unsent in
                Self.ownerRows(unsent: unsent).filter { Item.inPlan.names.contains($0.key) }.map(\.value.title)
            }
            return Array(planParts.keys) + Set(titles)
                + ["Original note", "offline by the member", Self.planName, Self.sectionName, Self.commentText]
        }

        /// Everything of the shared project by name, `without` some tasks.
        func planNames(without left: [Item]) -> [String] {
            Set(planParts.values).subtracting(left.names).sorted()
        }

        func names(of fields: Set<FieldRegister>) -> [String] {
            fields.map { "\(name($0.entity.id)): \($0.field) at \($0.ts)" }.sorted()
        }

        /// What a device still has to send, or could not send, by name.
        func waiting(on device: Device) async throws -> [String] {
            let ops = try await device.repository.store.pendingOps(.all, limit: nil)
            return Set(ops.map { "\($0.entity.kind.rawValue) \(name($0.entity.id)): \($0.field)" }).sorted()
        }

        func differences(_ rows: [String: Row], _ expected: [String: Row]) -> [String] {
            Set(rows.keys).union(expected.keys).sorted().compactMap { name in
                switch (rows[name], expected[name]) {
                case (let row?, nil): "\(name) should not be there: \(row)"
                case (nil, _?): "\(name) is missing"
                case (let row?, let wanted?) where row != wanted: "\(name) is \(row) instead of \(wanted)"
                default: nil
                }
            }
        }

        private func name(_ id: String) -> String { names[id] ?? planParts[id] ?? "unknown \(id)" }

        private func projectLabel(_ id: String) -> String {
            switch id {
            case plan.rawValue: "plan"
            case other.rawValue: "other"
            default: "unknown"
            }
        }
    }
}

extension Sequence where Element == OwnerRestoreLoopbackTests.Item {
    fileprivate var names: Set<String> { Set(map(\.rawValue)) }
}

extension Dictionary where Key == OwnerRestoreLoopbackTests.Item {
    fileprivate var named: [String: Value] {
        [String: Value](uniqueKeysWithValues: map { ($0.key.rawValue, $0.value) })
    }
}

// MARK: - Devices

extension OwnerRestoreLoopbackTests {
    /// A change that was never sent, as it was made.
    fileprivate struct Unsent: Hashable, Decodable {
        let id: OpID
        let command: CommandID?
        let register: FieldRegister

        init(_ op: PendingOp) {
            id = op.id
            command = op.commandID
            register = FieldRegister(entity: op.entity, field: op.field, value: op.value, ts: op.ts, device: op.device)
        }
    }

    /// What a device has of the shared project.
    fileprivate struct Local {
        /// The fields the server confirmed.
        var fields: Set<FieldRegister>
        /// In the order they were made.
        var unsent: [Unsent]

        /// How many changes of the user that is.
        var commands: Int { Set(unsent.map(\.command)).count }
    }

    /// What a device keeps aside of a project, in the form it has on disk.
    fileprivate struct KeptAside: Decodable {
        struct Change: Decodable {
            let unsent: Unsent
            /// `pending`, `failed` or `rejected`, with its details.
            let status: [String: JSONValue]

            private enum CodingKeys: CodingKey { case status }

            init(from decoder: any Decoder) throws {
                unsent = try Unsent(from: decoder)
                status = try decoder.container(keyedBy: CodingKeys.self).decode(
                    [String: JSONValue].self, forKey: .status)
            }
        }

        struct ProjectRow: Decodable {
            let project: Project
            let deletedAt: Date?
        }

        let registers: [FieldRegister]
        let changes: [Change]
        let projects: [ProjectRow]
        let sections: [ProjectSection]
        let tasks: [TaskItem]
        let comments: [TaskComment]
    }

    /// One installation: its database on disk and the repository the app opens on it. Automatic
    /// sync is off, so only the test decides when a device syncs.
    fileprivate final class Device {
        let name: String
        let network: Network
        private(set) var repository: LiveRepository
        private let file: URL
        private let open: () throws -> LiveRepository

        init(_ name: String, port: Int, user: String, token: String, file: URL) async throws {
            let network = Network(port: port)
            let address = try #require(URL(string: "http://127.0.0.1:\(port)"))
            let server = try #require(ServerConfiguration(baseURL: address))
            // As the app opens an ordinary account (`OpenedRepository.live`).
            open = {
                let client = OpenTodoClient(
                    server: server, transport: network, auth: OpenTodoTokenAuth(token: .init(token)))
                return try LiveRepository.open(
                    databaseAt: file, client: client.requiringOrdinaryAccount(userID: user),
                    options: LiveRepository.Options(autoSync: false), userID: UserID(user))
            }
            self.name = name
            self.network = network
            self.file = file
            repository = try open()
        }

        func sync() async -> SyncRunReport { await repository.syncEngine.sync() }

        /// As when the app quits: nothing keeps the database open.
        func close() async throws {
            await repository.waitUntilIdle()
            try await repository.closeForUpgrade()
        }

        func relaunch() async throws {
            try await close()
            repository = try open()
        }

        func stored(_ id: TaskID) async throws -> TaskItem { try #require(try await repository.store.task(id)) }

        /// `known` tasks and all others the database has a trace of.
        func allTasks(_ known: [TaskID]) async throws -> [TaskItem] {
            try await repository.store.read { tx in
                var ids = Set(known)
                for register in try tx.fieldRegisters() where register.entity.kind == .task {
                    ids.insert(TaskID(register.entity.id))
                }
                for op in try tx.pendingOps(.all, limit: nil) where op.entity.kind == .task {
                    ids.insert(TaskID(op.entity.id))
                }
                return try ids.compactMap { try tx.task($0) }
            }
        }

        /// Everything the database file keeps aside.
        func keptAside() async throws -> [KeptAside] {
            let stored = try await inFile { db in
                try Data.fetchAll(
                    db, sql: "SELECT value FROM sync_meta WHERE key LIKE 'withheld_project.%' ORDER BY key")
            }
            return try stored.map { try JSONDecoder().decode(KeptAside.self, from: $0) }
        }

        /// The columns of the database file that hold one of `words`, in any table and the full-text
        /// index. Left out is what keeps projects aside, and the lists of IDs that keep them out.
        func mentions(of words: [String]) async throws -> [String] {
            let bookkeeping = [
                "restored_projects", "restore_access_guard", "restore_access_loss", "project_anchors", "former_shares",
            ]
            return try await inFile { db in
                var found: Set<String> = []
                let tables = try String.fetchAll(
                    db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'tasks_fts_%'")
                for table in tables {
                    for row in try GRDB.Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"") {
                        let key: String? = table == "sync_meta" ? row["key"] : nil
                        if let key, key.hasPrefix("withheld_project.") || bookkeeping.contains(key) { continue }
                        for (column, value) in row {
                            let text =
                                switch value.storage {
                                case .string(let text): text
                                case .blob(let data): String(decoding: data, as: UTF8.self)
                                default: ""
                                }
                            guard words.contains(where: text.contains) else { continue }
                            found.insert(key.map { "sync_meta \($0)" } ?? "\(table).\(column)")
                        }
                    }
                }
                return found.sorted()
            }
        }

        /// Reads the file through a connection of its own.
        private func inFile<Value: Sendable>(_ read: @Sendable (Database) throws -> Value) async throws -> Value {
            let queue = try DatabaseQueue(path: file.path)
            let value = try await queue.read(read)
            try queue.close()
            return value
        }

        func projectName(_ id: ProjectID) async throws -> String? {
            try await repository.store.read { try $0.project(id)?.name }
        }

        func isDeleted(_ id: ProjectID) async throws -> Bool {
            try await repository.store.read { try $0.projectDeletedAt(id) != nil }
        }

        func sectionName(_ id: SectionID) async throws -> String? {
            try await repository.store.read { try $0.section(id)?.name }
        }

        func commentText(_ id: CommentID) async throws -> String? {
            try await repository.store.read { try $0.comment(id)?.body }
        }

        /// What the app says about the restore, `nil` for nothing.
        func notice() async throws -> Warning? {
            try await warning().map {
                Warning(hasUnconfirmedOwnership: $0.hasUnconfirmedOwnership, hasRemovedProjects: $0.hasRemovedProjects)
            }
        }

        /// Dismisses that warning as its button does.
        /// - Returns: whether there was one.
        func dismissNotice() async throws -> Bool {
            guard let shown = try await warning() else { return false }
            await repository.dismissRestoreAccessNotice(shown.id)
            return true
        }

        private func warning() async throws -> RestoreAccessNotice? {
            let current = await firstValue(from: repository.restoreAccessNotice())
            return try #require(current, "The warning could not be read")
        }
    }

    /// What ``RestoreAccessNotice`` says, without its own ID.
    fileprivate struct Warning: Equatable {
        /// Projects are held back because the server does not confirm whose they are.
        var hasUnconfirmedOwnership: Bool
        /// Projects are gone from this device.
        var hasRemovedProjects: Bool

        static let unconfirmed = Warning(hasUnconfirmedOwnership: true, hasRemovedProjects: false)
    }

    /// Everything one device sends, to its own server only. It can lose the connection at a chosen
    /// point and remembers which entities it sent or tried to send, whatever became of them.
    fileprivate final class Network: HTTPTransport {
        enum Fault: Sendable {
            case none, offline
            /// The connection goes once a sync has been answered.
            case afterNextSync
            /// The server takes the next upload, but the answer and the connection are lost.
            case duringNextUpload
        }

        private struct State: Sendable {
            var fault = Fault.none
            var sent: Set<String> = []
            var written: Set<String> = []
        }

        private struct Upload: Decodable {
            let ops: [SyncOp]
        }

        private let base = URLSessionTransport(timeout: 30) { $0.connectionProxyDictionary = [:] }
        private let port: Int
        private let state = Mutex(State())

        init(port: Int) { self.port = port }

        var fault: Fault {
            get { state.withLock { $0.fault } }
            set { state.withLock { $0.fault = newValue } }
        }
        /// Also what it tried to send without a connection.
        var sentEntities: Set<String> { state.withLock { $0.sent } }
        /// Every ID in a request that can change something, on any route: also what an op refers
        /// to, and what is deleted without one.
        var writtenIDs: Set<String> { state.withLock { $0.written } }
        func forgetSent() { state.withLock { ($0.sent, $0.written) = ([], []) } }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            guard request.url.scheme == "http", request.url.host() == "127.0.0.1", request.url.port == port else {
                Issue.record("A device wanted to leave its server")
                throw URLError(.unsupportedURL)
            }
            let isSync = request.method == .post && request.url.path == "/api/v1/sync"
            let ops = isSync ? try JSONDecoder().decode(Upload.self, from: request.body ?? Data()).ops : []
            let isRead = request.method == .get || request.method == .head
            let written = isRead ? [] : Self.ids(in: request)
            let fault = state.withLock { state in
                state.sent.formUnion(ops.map(\.entityId))
                state.written.formUnion(written)
                return state.fault
            }
            if fault == .offline { throw URLError(.notConnectedToInternet) }
            let response = try await base.send(request)
            if fault == .afterNextSync, isSync { self.fault = .offline }
            if fault == .duringNextUpload, !ops.isEmpty {
                self.fault = .offline
                throw URLError(.networkConnectionLost)
            }
            return response
        }

        /// Whatever has the form of the IDs that devices generate, in the address and the body.
        private static func ids(in request: HTTPRequest) -> [String] {
            let text = request.url.absoluteString + " " + String(decoding: request.body ?? Data(), as: UTF8.self)
            return text.matches(of: /[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}/).map { String($0.output) }
        }
    }
}

// MARK: - The launcher

extension OwnerRestoreLoopbackTests {
    /// Asks scripts/qa/owner_restore_loopback.py for what only the server's side can do. What
    /// ``view(_:)`` returns was read without Dayline, with tokens no device has.
    fileprivate struct Desk {
        struct Start: Decodable {
            struct Account: Decodable {
                let id: String
                let tokens: [String]
            }

            let port: Int
            let common: String
            let owner: Account
            let member: Account
        }

        /// What one account can reach.
        struct Reach: Decodable {
            let generation: String
            /// The winning values by entity kind, ID and field.
            let entities: [String: [String: [String: JSONValue]]]
            let ops: [SyncOp]
            /// The projects shared with others.
            let shared: [String]
            /// The answer to a request for the project's members, and what it said.
            let projectStatus: Int
            let projectRole: String?
            let projectMembers: [String]
            /// The answers to requests for each task of the project.
            let taskStatus: [String: Int]
        }

        struct View: Decodable {
            let owner: Reach
            let member: Reach
        }

        private struct Fixture: Decodable {
            let folder: String
        }

        private struct Request: Encodable {
            let action: String
            let `case`: String
            var project: String?
            var tasks: [String]?
        }

        private struct Answer<Value: Decodable>: Decodable {
            let value: Value?
            let error: String?
        }

        private struct Done: Decodable {}

        let folder: URL
        let scenario: String

        init(fixture: URL, scenario: String) throws {
            let stored = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixture))
            folder = URL(fileURLWithPath: stored.folder, isDirectory: true)
            self.scenario = scenario
        }

        func start() async throws -> Start { try await ask("start") }
        func backup() async throws { let _: Done = try await ask("backup") }
        func restore() async throws { let _: Done = try await ask("restore") }

        func share(_ project: ProjectID) async throws {
            let _: Done = try await ask("share", project: project.rawValue)
        }

        func view(_ world: World) async throws -> View {
            let tasks = try Item.inPlan.map { try world.id($0).rawValue }
            return try await ask("view", project: world.plan.rawValue, tasks: tasks)
        }

        private func ask<Value: Decodable>(
            _ action: String, project: String? = nil, tasks: [String]? = nil
        ) async throws -> Value {
            let request = Request(action: action, case: scenario, project: project, tasks: tasks)
            let file = folder.appendingPathComponent("requests").appendingPathComponent(UUID().uuidString)
            try JSONEncoder().encode(request).write(to: file.appendingPathExtension("request"), options: .atomic)
            let reply = file.appendingPathExtension("answer")
            let deadline = ContinuousClock.now.advanced(by: .seconds(300))
            while !FileManager.default.fileExists(atPath: reply.path) {
                try #require(ContinuousClock.now < deadline, "The launcher did not answer \(action)")
                try await Task.sleep(for: .milliseconds(50))
            }
            let answer = try JSONDecoder().decode(Answer<Value>.self, from: Data(contentsOf: reply))
            try? FileManager.default.removeItem(at: reply)
            if let error = answer.error { throw Failure(description: error) }
            guard let value = answer.value else { throw Failure(description: "\(action): no value") }
            return value
        }

        struct Failure: Error, CustomStringConvertible {
            let description: String
        }
    }
}
#endif
