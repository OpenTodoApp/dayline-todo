import Foundation
import OpenTodoCredentials
import OpenTodoModel

// Location reminders on the iPhone (WP-46, issue #93): which `arrive` and `leave` reminders
// the phone watches. The app watches them with Core Location's region monitoring
// (`CLMonitor`); everything here is pure and Linux-tested.
//
// Upstream OpenTodo v1.15.0, docs/location-reminders.md:
// - "Give the task a location with a point on the map first … An address alone has no
//   point." "If the task links a saved location, the reminder follows it when you move the
//   location's pin."
// - "**At most 19 places at a time:** phones watch about 20 regions per app. With more
//   location reminders, the phone watches the 19 nearest and picks again when you travel."
// - "**With end-to-end encryption**, the places reach the phone only while the account is
//   unlocked there; locking removes them until you unlock again."
// docs/android-app.md v1.15.0, "Location reminders": "It watches at most 19 places, the
// nearest to where you are … leaving that circle makes it pick the nearest places again."
// docs/reminders.md: a reminder does not fire "while its task is deleted or while the
// task's project, or any project above it, is in the Trash or archived".
//
// This client cannot unlock an end-to-end encrypted account: an encrypted location (or a
// linked saved location whose values are encrypted) has no readable point, so it is never
// watched (``Reminder/isArmed(task:places:)``). That is upstream's "locked" state.

/// Which way a location reminder fires: on arriving at the place or on leaving it.
public enum LocationReminderDirection: String, Hashable, Sendable, Codable {
    /// `arrive`: "When I arrive".
    case arrive
    /// `leave`: "When I leave".
    case leave

    /// The direction of a reminder kind; `nil` for a time kind or an unknown one.
    public init?(_ kind: ReminderKind?) {
        switch kind {
        case .arrive?: self = .arrive
        case .leave?: self = .leave
        default: return nil
        }
    }

    /// The side of the circle a crossing in this direction ends on.
    public var crossesInto: RegionState {
        switch self {
        case .arrive: .inside
        case .leave: .outside
        }
    }
}

/// Where the device is relative to a watched circle.
public enum RegionState: String, Hashable, Sendable, Codable {
    case inside
    case outside
}

/// One location reminder the phone can watch: a circle around the task's point.
public struct WatchedRegion: Hashable, Sendable {
    /// Every region identifier this client uses starts with it.
    public static let identifierPrefix = "opentodo.region."

    /// The account whose reminder it is (issue #60); `nil` only without a known account.
    public var accountID: AccountID?
    public var reminderID: ReminderID
    public var taskID: TaskID
    public var direction: LocationReminderDirection
    /// The task's point: its own coordinate, or the linked saved location's current one.
    public var center: Coordinate
    /// `radius_m`.
    public var radiusMeters: Int
    /// The task's title, or `nil` when it is end-to-end encrypted.
    public var taskTitle: String?
    /// What the place is called: the location's name, else its address; `nil` for a bare
    /// point.
    public var placeName: String?

    public init(
        reminderID: ReminderID, taskID: TaskID, direction: LocationReminderDirection, center: Coordinate,
        radiusMeters: Int, taskTitle: String? = nil, placeName: String? = nil, accountID: AccountID? = nil
    ) {
        self.accountID = accountID
        self.reminderID = reminderID
        self.taskID = taskID
        self.direction = direction
        self.center = center
        self.radiusMeters = radiusMeters
        self.taskTitle = taskTitle
        self.placeName = placeName
    }

    /// `opentodo.region.a1.<account>.<reminder id>`: one region per reminder, because each
    /// reminder has its own radius. It names the account (issue #60): two accounts can hold
    /// the same reminder ID, and the system may report a crossing of one's circle once the
    /// other is open. Without an account, as earlier builds wrote it,
    /// `opentodo.region.<reminder id>`.
    public var identifier: String { Self.identifier(for: reminderID, account: accountID) }

    /// The start of an identifier that names its account, after ``identifierPrefix``.
    private static let ownedMark = "a1."

    public static func identifier(for reminderID: ReminderID, account: AccountID? = nil) -> String {
        guard let account else { return identifierPrefix + reminderID.rawValue }
        // Base64 has no dot, so the first one ends the account.
        let owner = Data(account.rawValue.utf8).base64EncodedString()
        return identifierPrefix + ownedMark + owner + "." + reminderID.rawValue
    }

    /// The reminder a region identifier names, or `nil` when it is not one of this client's.
    public static func reminderID(fromIdentifier identifier: String) -> ReminderID? {
        target(fromIdentifier: identifier)?.reminderID
    }

    /// The reminder a region identifier names and its account; no account in an earlier
    /// build's identifier. `nil` when it is not one of this client's, or damaged.
    public static func target(fromIdentifier identifier: String) -> (accountID: AccountID?, reminderID: ReminderID)? {
        guard identifier.hasPrefix(identifierPrefix) else { return nil }
        let rest = identifier.dropFirst(identifierPrefix.count)
        guard !rest.isEmpty else { return nil }
        guard rest.hasPrefix(ownedMark) else { return (nil, ReminderID(String(rest))) }
        let owned = rest.dropFirst(ownedMark.count)
        let parts = owned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, let data = Data(base64Encoded: String(parts[0])), !data.isEmpty,
            let owner = String(data: data, encoding: .utf8)
        else { return nil }
        return (AccountID(rawValue: owner), ReminderID(String(parts[1])))
    }

    /// The circle as the monitor holds it.
    public var monitored: MonitoredRegion {
        MonitoredRegion(identifier: identifier, center: center, radiusMeters: Double(radiusMeters))
    }

    /// Where `position` is relative to the circle, or `nil` when it is too close to the
    /// edge to tell (within `margin` metres of it).
    public func state(of position: Coordinate, margin: Double = WatchedRegion.edgeMargin) -> RegionState? {
        let distance = Geodesy.distance(from: position, to: center)
        let radius = Double(radiusMeters)
        if distance < radius - margin { return .inside }
        if distance > radius + margin { return .outside }
        return nil
    }

    /// How close to a circle's edge a position counts as unknown: about the accuracy of a
    /// position the phone has without GPS.
    public static let edgeMargin = 50.0
}

/// A circle as the region monitor holds it.
public struct MonitoredRegion: Hashable, Sendable {
    public var identifier: String
    public var center: Coordinate
    public var radiusMeters: Double

    public init(identifier: String, center: Coordinate, radiusMeters: Double) {
        self.identifier = identifier
        self.center = center
        self.radiusMeters = radiusMeters
    }

    /// The same circle, allowing for the rounding of a value that went through the system
    /// and back.
    func isSameCircle(as other: MonitoredRegion) -> Bool {
        identifier == other.identifier && abs(center.latitude - other.center.latitude) < 1e-7
            && abs(center.longitude - other.center.longitude) < 1e-7
            && abs(radiusMeters - other.radiusMeters) < 0.5
    }
}

/// The reminders the phone watches now, out of all that are armed.
public struct LocationReminderPick: Hashable, Sendable {
    /// The watched reminders, nearest first.
    public var watched: [WatchedRegion]
    /// How many location reminders are armed in all.
    public var armedCount: Int

    public init(watched: [WatchedRegion] = [], armedCount: Int = 0) {
        self.watched = watched
        self.armedCount = armedCount
    }

    /// More reminders are armed than the phone can watch ("too many places").
    public var isLimited: Bool { armedCount > watched.count }
}

/// Which location reminders the phone watches (WP-46).
public enum LocationReminderSelection {
    /// "At most 19 places at a time" (upstream docs/location-reminders.md).
    public static let limit = 19

    /// Every location reminder of `snapshot` that is armed: ``Reminder/isArmed(task:places:)``
    /// (a valid `arrive` or `leave` reminder, not deleted, not dismissed, on an open task
    /// that is not deleted, with a readable point) and the task's project chain not in the
    /// Trash and not archived (``ReminderSelection/isProjectChainShown(_:projects:)``). One region per
    /// reminder, ordered by reminder ID; each names `account`, whose snapshot it is.
    public static func armed(_ snapshot: ReminderSnapshot, account: AccountID? = nil) -> [WatchedRegion] {
        let tasks = Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let places = Dictionary(snapshot.places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<ReminderID> = []
        let regions = snapshot.reminders.compactMap { reminder -> WatchedRegion? in
            guard seen.insert(reminder.id).inserted, let task = tasks[reminder.taskID],
                reminder.isArmed(task: task, places: places),
                ReminderSelection.isProjectChainShown(task.projectID, projects: projects),
                let direction = LocationReminderDirection(reminder.kind), let radius = reminder.radiusMeters,
                let location = task.location?.resolved(with: places), let center = location.coordinate
            else { return nil }
            return WatchedRegion(
                reminderID: reminder.id, taskID: task.id, direction: direction, center: center, radiusMeters: radius,
                taskTitle: task.isTitleEncrypted ? nil : task.title, placeName: location.name ?? location.address,
                accountID: account)
        }
        return regions.sorted { $0.reminderID < $1.reminderID }
    }

    /// The `limit` regions nearest to `position` (by distance to the circle's centre, ties
    /// by reminder ID). Without a position, the first `limit` by reminder ID, so the choice
    /// stays the same until a position is known.
    public static func nearest(
        _ regions: [WatchedRegion], to position: Coordinate?, limit: Int = limit
    ) -> LocationReminderPick {
        let count = max(0, limit)
        guard let position else {
            let ordered = regions.sorted { $0.reminderID < $1.reminderID }
            return LocationReminderPick(watched: Array(ordered.prefix(count)), armedCount: regions.count)
        }
        let measured = regions.map { (region: $0, distance: Geodesy.distance(from: position, to: $0.center)) }
        let ordered = measured.sorted { a, b in
            a.distance != b.distance ? a.distance < b.distance : a.region.reminderID < b.region.reminderID
        }
        return LocationReminderPick(watched: ordered.prefix(count).map(\.region), armedCount: regions.count)
    }

    /// ``armed(_:)`` then ``nearest(_:to:limit:)``.
    public static func pick(_ snapshot: ReminderSnapshot, near position: Coordinate?, limit: Int = limit)
        -> LocationReminderPick
    {
        nearest(armed(snapshot), to: position, limit: limit)
    }
}

/// What turns the monitored circles into the wanted ones.
public struct LocationRegionPlan: Hashable, Sendable {
    /// One circle to add (or to replace, under the same identifier), with where the device
    /// is relative to it, when known: the monitor then reports only a change from there.
    public struct Addition: Hashable, Sendable {
        public var region: MonitoredRegion
        public var assumed: RegionState?

        public init(region: MonitoredRegion, assumed: RegionState?) {
            self.region = region
            self.assumed = assumed
        }
    }

    /// Identifiers to stop watching: no longer wanted, or not this client's.
    public var remove: [String]
    /// Circles to add: new ones, and wanted ones whose centre or radius changed.
    public var add: [Addition]

    public init(remove: [String] = [], add: [Addition] = []) {
        self.remove = remove
        self.add = add
    }

    public var isEmpty: Bool { remove.isEmpty && add.isEmpty }

    /// The changes from `monitored` to `wanted`. A circle that is monitored as wanted is
    /// left alone, so the monitor keeps its state. `position` gives each added circle its
    /// assumed state.
    public static func diff(
        monitored: [MonitoredRegion], wanted: [WatchedRegion], position: Coordinate?
    ) -> LocationRegionPlan {
        let wantedByID = Dictionary(wanted.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        var kept: Set<String> = []
        var remove: [String] = []
        for region in monitored {
            if let target = wantedByID[region.identifier], target.monitored.isSameCircle(as: region) {
                kept.insert(region.identifier)
            } else if wantedByID[region.identifier] == nil {
                remove.append(region.identifier)
            }
        }
        var seen: Set<String> = []
        let add = wanted.compactMap { region -> Addition? in
            guard seen.insert(region.identifier).inserted, !kept.contains(region.identifier) else { return nil }
            return Addition(region: region.monitored, assumed: position.flatMap { region.state(of: $0) })
        }
        return LocationRegionPlan(remove: Array(Set(remove)).sorted(), add: add)
    }
}

/// Distances on the earth.
public enum Geodesy {
    /// The mean earth radius in metres (IUGG).
    static let earthRadius = 6_371_008.8

    /// The great-circle distance in metres (haversine formula).
    public static func distance(from a: Coordinate, to b: Coordinate) -> Double {
        let toRadians = Double.pi / 180
        let lat1 = a.latitude * toRadians
        let lat2 = b.latitude * toRadians
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * toRadians
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }
}
