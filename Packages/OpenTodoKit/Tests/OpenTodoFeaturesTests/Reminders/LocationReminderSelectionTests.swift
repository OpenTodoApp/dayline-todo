import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Which location reminders the phone watches (WP-46; upstream docs/location-reminders.md
/// v1.15.0: armed reminders with a point, "the 19 nearest").
@Suite("Location reminder selection")
struct LocationReminderSelectionTests {
    private func armed(_ snapshot: ReminderSnapshot) -> [String] {
        LocationReminderSelection.armed(snapshot).map(\.reminderID.rawValue)
    }

    @Test("Only armed arrive and leave reminders with a point on the map are watched")
    func armedOnly() {
        let snapshot = ReminderSnapshot(
            tasks: [
                placeTask("t"), placeTask("done", completed: true), placeTask("gone", deleted: true),
                placeTask("address", at: nil, name: nil), reminderTask("bare"),
            ],
            reminders: [
                locationReminder("arrive", task: "t"),
                locationReminder("leave", task: "t", kind: .leave, radius: 300),
                locationReminder("dismissed", task: "t", dismissed: true),
                locationReminder("deleted", task: "t", deleted: true),
                locationReminder("no-radius", task: "t", radius: nil),
                locationReminder("too-small", task: "t", radius: 50),
                timeReminder("time", task: "t", fireAt: reminderNow.adding(minutes: 5)),
                locationReminder("on-done", task: "done"),
                locationReminder("on-gone", task: "gone"),
                locationReminder("no-point", task: "address"),
                locationReminder("no-location", task: "bare"),
                locationReminder("no-task", task: "missing"),
            ])
        #expect(armed(snapshot) == ["arrive", "leave"])
        let leave = LocationReminderSelection.armed(snapshot).last
        #expect(leave?.direction == .leave)
        #expect(leave?.radiusMeters == 300)
        #expect(leave?.placeName == "Post office")
        #expect(leave?.taskTitle == "Task t")
        #expect(leave?.identifier == "opentodo.region.leave")
    }

    @Test("A circle's identifier names its account and reminder; an earlier build's names no account")
    func accountBoundIdentifiers() {
        let account = AccountID(rawValue: "local.1/ä")
        let owned = WatchedRegion.identifier(for: "r.1", account: account)
        #expect(owned != WatchedRegion.identifier(for: "r.1", account: AccountID(rawValue: "local-2")))
        let target = WatchedRegion.target(fromIdentifier: owned)
        #expect(target?.accountID == account)
        #expect(target?.reminderID == "r.1")
        #expect(WatchedRegion.reminderID(fromIdentifier: owned) == "r.1")
        let unowned = WatchedRegion.target(fromIdentifier: "opentodo.region.r1")
        #expect(unowned?.accountID == nil)
        #expect(unowned?.reminderID == "r1")
        for damaged in ["", "a1.", "a1.%%.r", "a1.YQ==."] {
            #expect(WatchedRegion.reminderID(fromIdentifier: WatchedRegion.identifierPrefix + damaged) == nil)
        }
        #expect(WatchedRegion.reminderID(fromIdentifier: "other.r1") == nil)
    }

    @Test("A task in a project in the Trash, or an unknown project, is not watched")
    func projectChain() {
        let parent = Project(id: "parent", name: "Errands")
        let child = Project(id: "child", name: "Shops", parentID: "parent")
        let snapshot = ReminderSnapshot(
            tasks: [placeTask("shown", projectID: "child"), placeTask("trashed", projectID: "trashed")],
            reminders: [locationReminder("a", task: "shown"), locationReminder("b", task: "trashed")],
            projects: [parent, child])
        #expect(armed(snapshot) == ["a"])
        #expect(
            armed(ReminderSnapshot(tasks: snapshot.tasks, reminders: snapshot.reminders, projects: [child])).isEmpty)
    }

    @Test("A task in an archived project, or below one, is not watched; restored, it is")
    func archivedProjects() {
        // Upstream docs/reminders.md, "Trash and archived projects" (issue #418).
        let trip = Project(id: "trip", name: "Trip", isArchived: true)
        let photos = Project(id: "photos", name: "Photos", parentID: "trip")
        let tasks = [placeTask("inTrip", projectID: "trip"), placeTask("inPhotos", projectID: "photos"), placeTask("inbox")]
        let reminders = [
            locationReminder("a", task: "inTrip"), locationReminder("b", task: "inPhotos"),
            locationReminder("c", task: "inbox"),
        ]
        #expect(armed(ReminderSnapshot(tasks: tasks, reminders: reminders, projects: [trip, photos])) == ["c"])

        var restored = trip
        restored.isArchived = false
        #expect(
            Set(armed(ReminderSnapshot(tasks: tasks, reminders: reminders, projects: [restored, photos])))
                == ["a", "b", "c"])
    }

    @Test("A linked saved location's current point is watched; an encrypted location never is")
    func savedLocationsAndEncryption() {
        let place = Place(id: "office", name: "Office", geo: .coordinate(point(north: 1_000)))
        var encrypted = placeTask("secret")
        encrypted.location = .encrypted("enc:v1:abc")
        let snapshot = ReminderSnapshot(
            tasks: [placeTask("linked", at: point(), placeID: "office"), encrypted],
            reminders: [locationReminder("a", task: "linked"), locationReminder("b", task: "secret")],
            places: [place])
        let regions = LocationReminderSelection.armed(snapshot)
        #expect(regions.map(\.reminderID.rawValue) == ["a"])
        #expect(regions.first?.center == point(north: 1_000), "follows the place's pin")
        #expect(regions.first?.placeName == "Office")

        let locked = Place(id: "office", name: "enc:v1:xyz", geo: .encrypted("enc:v1:geo"))
        #expect(
            armed(ReminderSnapshot(tasks: snapshot.tasks, reminders: snapshot.reminders, places: [locked])).isEmpty,
            "a saved location that cannot be read has no point: watched only while unlocked")
        #expect(
            armed(ReminderSnapshot(tasks: snapshot.tasks, reminders: snapshot.reminders)) == ["a"],
            "a deleted saved location: the task keeps the point it had")
    }

    @Test("An encrypted title is never carried into the notification")
    func encryptedTitle() {
        let snapshot = ReminderSnapshot(
            tasks: [placeTask("t", title: "enc:v1:abc")], reminders: [locationReminder("a", task: "t")])
        #expect(LocationReminderSelection.armed(snapshot).first?.taskTitle == nil)
    }

    @Test("The 19 nearest to the position, ties by reminder ID")
    func nearest19() {
        let tasks = (0..<30).map { placeTask(String(format: "t%02d", $0), at: point(east: Double($0) * 1_000)) }
        let reminders = (0..<30).map {
            locationReminder(String(format: "r%02d", 29 - $0), task: String(format: "t%02d", $0))
        }
        let snapshot = ReminderSnapshot(tasks: tasks, reminders: reminders)

        let atStart = LocationReminderSelection.pick(snapshot, near: point())
        #expect(atStart.watched.count == 19)
        #expect(atStart.armedCount == 30)
        #expect(atStart.isLimited)
        #expect(atStart.watched.first?.reminderID == "r29", "the nearest first")
        #expect(atStart.watched.last?.reminderID == "r11")

        // Travelling east picks again: now the far end is nearest.
        let atEnd = LocationReminderSelection.pick(snapshot, near: point(east: 29_000))
        #expect(atEnd.watched.first?.reminderID == "r00")
        #expect(Set(atEnd.watched.map(\.reminderID)) == Set((0..<19).map { ReminderID(String(format: "r%02d", $0)) }))

        let tie = LocationReminderSelection.nearest(
            [
                WatchedRegion(
                    reminderID: "b", taskID: "t", direction: .arrive, center: point(north: 100), radiusMeters: 150),
                WatchedRegion(
                    reminderID: "a", taskID: "t", direction: .arrive, center: point(north: -100), radiusMeters: 150),
            ], to: point(), limit: 1)
        #expect(tie.watched.map(\.reminderID) == ["a"])
    }

    @Test("Without a position: the first 19 by reminder ID; with fewer, all of them")
    func withoutPosition() {
        let regions = (0..<25).map {
            WatchedRegion(
                reminderID: ReminderID(String(format: "r%02d", 24 - $0)), taskID: "t", direction: .arrive,
                center: point(east: Double($0) * 10), radiusMeters: 150)
        }
        let pick = LocationReminderSelection.nearest(regions, to: nil)
        #expect(pick.watched.map(\.reminderID.rawValue) == (0..<19).map { String(format: "r%02d", $0) })
        let few = LocationReminderSelection.nearest(Array(regions.prefix(3)), to: nil)
        #expect(few.watched.count == 3)
        #expect(!few.isLimited)
    }

    @Test("Great-circle distance")
    func distance() {
        #expect(abs(Geodesy.distance(from: point(), to: point(north: 1_000)) - 1_000) < 0.5)
        #expect(abs(Geodesy.distance(from: point(), to: point(east: 2_500)) - 2_500) < 0.5)
        let quarter = Geodesy.distance(
            from: Coordinate(latitude: 0, longitude: 0), to: Coordinate(latitude: 0, longitude: 90))
        #expect(abs(quarter - 10_007_557) < 10)
        #expect(Geodesy.distance(from: point(), to: point()) == 0)
    }

    @Test("Inside, outside, or too close to the edge to tell")
    func sides() {
        let region = WatchedRegion(reminderID: "r", taskID: "t", direction: .arrive, center: point(), radiusMeters: 150)
        #expect(region.state(of: point(north: 50)) == .inside)
        #expect(region.state(of: point(north: 300)) == .outside)
        #expect(region.state(of: point(north: 150)) == nil)
        #expect(region.state(of: point(north: 120)) == nil)
    }

    @Test("Region identifiers name their reminder; others are not this client's")
    func identifiers() {
        #expect(WatchedRegion.identifier(for: "abc-1") == "opentodo.region.abc-1")
        #expect(WatchedRegion.reminderID(fromIdentifier: "opentodo.region.abc-1") == "abc-1")
        #expect(WatchedRegion.reminderID(fromIdentifier: "opentodo.region.") == nil)
        #expect(WatchedRegion.reminderID(fromIdentifier: "other") == nil)
    }

    @Test("The plan leaves unchanged circles alone, replaces moved ones and removes the rest")
    func plan() {
        func region(_ id: String, north: Double, radius: Int = 150) -> WatchedRegion {
            WatchedRegion(
                reminderID: ReminderID(id), taskID: "t", direction: .arrive, center: point(north: north),
                radiusMeters: radius)
        }
        let monitored = [
            region("same", north: 1_000).monitored,
            region("moved", north: 2_000).monitored,
            region("resized", north: 3_000).monitored,
            region("gone", north: 4_000).monitored,
            MonitoredRegion(identifier: "foreign", center: point(), radiusMeters: 100),
        ]
        let wanted = [
            region("same", north: 1_000), region("moved", north: 2_500), region("resized", north: 3_000, radius: 300),
            region("new", north: 0), region("new", north: 0),
        ]
        let plan = LocationRegionPlan.diff(monitored: monitored, wanted: wanted, position: point(north: 2_500))
        #expect(plan.remove == ["foreign", "opentodo.region.gone"])
        #expect(
            plan.add.map(\.region.identifier)
                == ["opentodo.region.moved", "opentodo.region.resized", "opentodo.region.new"])
        #expect(plan.add.map(\.assumed) == [.inside, .outside, .outside], "each circle starts from where the phone is")

        let unknown = LocationRegionPlan.diff(monitored: [], wanted: [region("a", north: 0)], position: nil)
        #expect(unknown.add.map(\.assumed) == [nil])
        #expect(
            LocationRegionPlan.diff(
                monitored: monitored.prefix(1).map { $0 }, wanted: [region("same", north: 1_000)], position: nil
            ).isEmpty)
    }
}
