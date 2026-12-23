import Foundation

/// One field of a change the server refused for good, with the value the user wanted
/// (issue #299): what "Keep Server's Version" shows before the user's input is removed.
///
/// The task and its reminders show the server's values; the user's values exist only in
/// the outbox until the user keeps the server's version or edits the field again
/// (docs/design.md, "States every screen must handle" › Conflict). Built by
/// `RefusedChangeSummary` (OpenTodoFeatures) from a `RejectedChange`; put into words by
/// `RefusedChangePresentation` (OpenTodoDesignSystem).
public struct RefusedChangeItem: Hashable, Sendable {
    /// What the user changed, as the task detail names it.
    public enum Field: String, Hashable, Sendable, CaseIterable {
        /// The task itself was new: the server refused to create it.
        case newTask
        case title
        case notes
        /// The plan: due date, start (Someday, a later start day) and This Evening, and how
        /// long the task takes (issue #68).
        case when
        case deadline
        case priority
        case project
        case section
        case labels
        case location
        /// Morning or Afternoon.
        case partOfDay
        case sector
        /// Completed or reopened.
        case completion
        /// Deleted or restored.
        case deletion
        /// The task's place in a list: its order, parent task or workspace.
        case placement
        /// One of the task's reminders.
        case reminder
    }

    /// The user's value, in terms the presentation can put into words in any language.
    public enum Value: Hashable, Sendable {
        /// Text as the user typed it or a name as the app shows it: a title, notes, a
        /// project, section, label or location name, a time sector.
        case text(String)
        /// No value: no notes, no project, no deadline, no labels, …
        case none
        /// No date and nothing deferred: "No Date".
        case noDate
        case someday
        case thisEvening
        /// A due date (with its time, when it has one).
        case due(Due)
        /// No due date, deferred to a later start day.
        case starts(CalendarDay)
        /// A day, such as a deadline.
        case day(CalendarDay)
        /// How long the task takes, in minutes (issue #68).
        case minutes(Int)
        /// 1 to 3, or 4 for no priority.
        case priority(Int)
        case morning
        case afternoon
        /// `true`: completed; `false`: reopened.
        case completed(Bool)
        /// `true`: deleted; `false`: restored.
        case deleted(Bool)
        /// A value without words of its own (a task's order in a list).
        case changed
        /// A location reminder: on arriving (`arrive`) or leaving, within the radius in
        /// metres when known.
        case locationReminder(arrive: Bool, radiusMeters: Int?)
        /// A reminder at a moment.
        case reminderTime(Date)
        /// A reminder that was removed.
        case reminderRemoved
        /// `true`: dismissed; `false`: armed again.
        case reminderDismissed(Bool)
    }

    public var field: Field
    public var value: Value

    public init(field: Field, value: Value) {
        self.field = field
        self.value = value
    }
}

/// A change to a project, a section or a label that the server refused for good, with
/// what the user entered (issue #26).
///
/// The lists show the server's version again: the refused ops have left the outbox and
/// are never sent again. What the user entered is kept in the account's own store until
/// the user discards it, and is listed only while the item is still in the account: an
/// item that was deleted, or whose shared project left the account, lists nothing.
public struct RefusedStructureChange: Hashable, Sendable, Identifiable {
    /// Dayline stopped the rename locally after learning the server name is encrypted.
    package static let protectedNameReason = "protected_name"

    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case project
        case section
        case label
    }

    /// The refused command.
    public var id: CommandID
    public var kind: Kind
    /// The project's, section's or label's ID.
    public var entityID: String
    /// Its name as the lists show it again.
    public var currentName: String
    /// The project whose role decides who may change it: the project itself, a section's
    /// project, `nil` for a label.
    public var projectID: ProjectID?
    /// The server's reason code (`forbidden`, `invalid`, …).
    public var reason: String
    /// The name the user entered, when the server refused the name.
    public var name: String?
    /// The colour the user chose, when the server refused the colour.
    public var color: String?
    /// The server refused to create the item: it exists on this device only.
    public var isNew: Bool
    /// What the server refused to do with the project: `true` to archive it, `false` to
    /// restore it; `nil` for any other change (issue #418).
    public var archived: Bool?
    /// The names of the other projects the same archive was refused for. A project that is
    /// not listed was archived.
    public var otherNames: [String]

    public init(
        id: CommandID, kind: Kind, entityID: String, currentName: String, projectID: ProjectID? = nil,
        reason: String, name: String? = nil, color: String? = nil, isNew: Bool = false, archived: Bool? = nil,
        otherNames: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.entityID = entityID
        self.currentName = currentName
        self.projectID = projectID
        self.reason = reason
        self.name = name
        self.color = color
        self.isNew = isNew
        self.archived = archived
        self.otherNames = otherNames
    }

    /// `true` when the user may enter the value again: there is a name or a colour to
    /// enter, the item exists on the server, and `rights` (the user's current role in
    /// ``projectID``) allow the change. A label belongs to the account, not to a project;
    /// a section has a name only.
    public func canCorrect(with rights: ProjectRights) -> Bool {
        guard !isNew, name != nil || color != nil else { return false }
        if name != nil, EncryptedValue.isEncrypted(currentName) { return false }
        return switch kind {
        case .project: rights.canEditProject
        case .section: name != nil && rights.canEditSections
        case .label: true
        }
    }
}
