import Foundation
import OpenTodoModel
import OpenTodoRepository

// Shortcuts keep what the user picked: a task in Complete Task, a project in Add Task, and
// the Reopen button of a result that is still on screen. Each of them outlives the account
// that was open when it was made, and a server's IDs are only unique within one account
// (issue #54). So everything an App Intent hands to the system names its owner, and is
// only ever acted on in that owner's repository (issue #60).
//
// Within one account a server restore can give a task's ID to another owner's task (issue #81).
// A task picked since then carries the mark that tells the two apart (`ShownTask`).

/// The repository the App Intents use, with the owner whose data it holds.
public struct IntentTarget: Sendable {
    public let repository: any Repository
    public let owner: RouteOwner

    public init(repository: any Repository, owner: RouteOwner) {
        self.repository = repository
        self.owner = owner
    }

    /// Whether `other` is this very target: the same owner on the same repository object.
    /// An undo registered on one target is only performed while it is still the app's
    /// (an account that signed out and in again has another repository).
    public func isSame(as other: IntentTarget?) -> Bool {
        guard let other else { return false }
        return owner == other.owner && (repository as AnyObject) === (other.repository as AnyObject)
    }

    /// Stores the task of Add Task in this account.
    ///
    /// What Shortcuts keeps of a project (``Routed/intentIdentifier``) says neither when it was
    /// picked nor whose it was then. So it counts as picked before every server restore (issue
    /// #81): a project that another owner has under the same ID since one gets no task, also when it
    /// is picked again. The transaction that writes decides, so a sync after the intent looked the
    /// project up counts too, and so does the end of the access to it.
    /// - Throws: What ``Repository/create(_:id:chosenAt:isKnown:)`` throws. Nothing is stored or waits
    ///   then, and the task goes to no other place.
    public func create(_ draft: TaskDraft) async throws {
        let task = TaskItem(draft: draft, id: .generate(), createdAt: Date())
        _ = try await repository.create(task, id: .generate(), chosenAt: RestoreMark(), isKnown: true)
    }
}

/// Why an App Intent may not use what it was given.
public enum IntentRouteRefusal: Error, Hashable, Sendable {
    /// An identifier without an owner, stored by a build before issue #60: nothing says
    /// whose it is, so it is never looked up.
    case unowned
    /// It belongs to another owner than the one whose repository the intents use now. It is
    /// never looked up there, even when that owner has an object with the same ID.
    case otherOwner
}

/// The identifiers App Intents hand to the system (an `AppEntity`'s `id`), with the owner.
enum IntentIdentifier {
    static func encode(kind: String, owner: RouteOwner, value: String) -> String {
        "\(kind).v1.\(Data(owner.storageValue.utf8).base64EncodedString()).\(value)"
    }

    static func decode(kind: String, _ identifier: String) -> (owner: RouteOwner, value: String)? {
        let parts = identifier.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == kind, parts[1] == "v1", !parts[3].isEmpty,
            let data = Data(base64Encoded: String(parts[2])), let text = String(data: data, encoding: .utf8),
            let owner = RouteOwner(storageValue: text)
        else { return nil }
        return (owner, String(parts[3]))
    }

    /// With the mark of a task that has the ID of an earlier one (``ShownTask/namesake``). A version
    /// that doesn't know marks finds no owner in it, and asks for the task again.
    static func encode(kind: String, owner: RouteOwner, namesake: String, value: String) -> String {
        let fields = [owner.storageValue, namesake].map { Data($0.utf8).base64EncodedString() }
        return "\(kind).v2.\(fields[0]).\(fields[1]).\(value)"
    }

    static func decodeMarked(
        kind: String, _ identifier: String
    ) -> (owner: RouteOwner, namesake: String, value: String)? {
        let parts = identifier.split(separator: ".", maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == kind, parts[1] == "v2", !parts[4].isEmpty else { return nil }
        let fields = parts[2...3].compactMap { part in
            Data(base64Encoded: String(part)).flatMap { String(data: $0, encoding: .utf8) }
        }
        guard fields.count == 2, !fields[1].isEmpty, let owner = RouteOwner(storageValue: fields[0]) else { return nil }
        return (owner, fields[1], String(parts[4]))
    }
}

extension Routed where Value == TaskID {
    /// The task as Shortcuts stores it (``init(intentIdentifier:)``). Unlike a Spotlight
    /// identifier it may name the fixtures, which the intents use in demos and UI tests.
    public var intentIdentifier: String {
        IntentIdentifier.encode(kind: "intent-task", owner: owner, value: value.rawValue)
    }

    /// `nil` for anything else, the bare task ID an earlier build stored included.
    public init?(intentIdentifier: String) {
        guard let (owner, value) = IntentIdentifier.decode(kind: "intent-task", intentIdentifier) else { return nil }
        self.init(TaskID(value), owner: owner)
    }
}

extension Routed where Value == ShownTask {
    /// The task as Shortcuts stores it, with its mark. Without one it is the identifier of the
    /// ``TaskRef``, as every version since 1.0 stores it.
    public var intentIdentifier: String {
        guard let namesake = value.namesake else { return TaskRef(value.id, owner: owner).intentIdentifier }
        return IntentIdentifier.encode(
            kind: "intent-task", owner: owner, namesake: namesake, value: value.id.rawValue)
    }

    /// `nil` for anything else, the bare task ID an earlier build stored included.
    public init?(intentIdentifier: String) {
        if let task = TaskRef(intentIdentifier: intentIdentifier) {
            self.init(ShownTask(task.value), owner: task.owner)
        } else if let marked = IntentIdentifier.decodeMarked(kind: "intent-task", intentIdentifier) {
            self.init(ShownTask(TaskID(marked.value), namesake: marked.namesake), owner: marked.owner)
        } else {
            return nil
        }
    }
}

extension Routed where Value == ProjectID {
    /// The project as Shortcuts stores it (``init(intentIdentifier:)``).
    public var intentIdentifier: String {
        IntentIdentifier.encode(kind: "intent-project", owner: owner, value: value.rawValue)
    }

    /// `nil` for anything else, the bare project ID an earlier build stored included.
    public init?(intentIdentifier: String) {
        guard let (owner, value) = IntentIdentifier.decode(kind: "intent-project", intentIdentifier) else {
            return nil
        }
        self.init(ProjectID(value), owner: owner)
    }
}

/// Decides whose repository an App Intent may act on (issues #54 and #60): only the
/// current target's, and only for what that target's owner handed out.
public enum IntentRouting {
    /// The task `identifier` names in `owner`'s data, or why it may not be used. Its ID can stand for
    /// another task by now: ``Repository/isAnother(_:)`` tells.
    public static func task(_ identifier: String, for owner: RouteOwner) -> Result<ShownTask, IntentRouteRefusal> {
        guard let ref = Routed<ShownTask>(intentIdentifier: identifier) else { return .failure(.unowned) }
        return ref.owner == owner ? .success(ref.value) : .failure(.otherOwner)
    }

    /// The project `identifier` names in `owner`'s data, or why it may not be used.
    public static func project(_ identifier: String, for owner: RouteOwner) -> Result<ProjectID, IntentRouteRefusal> {
        guard let ref = ProjectRef(intentIdentifier: identifier) else { return .failure(.unowned) }
        return ref.owner == owner ? .success(ref.value) : .failure(.otherOwner)
    }

    /// The tasks of `identifiers` that are `owner`'s, in the order given. Tasks of another
    /// owner and bare IDs are left out, so the system finds nothing for them.
    public static func tasks(_ identifiers: [String], for owner: RouteOwner) -> [ShownTask] {
        identifiers.compactMap { try? task($0, for: owner).get() }
    }

    /// The projects of `identifiers` that are `owner`'s, in the order given.
    public static func projects(_ identifiers: [String], for owner: RouteOwner) -> [ProjectID] {
        identifiers.compactMap { try? project($0, for: owner).get() }
    }

    /// The commands a Reopen button made for the owner stored as `storedOwner`
    /// (``CompletionReceipt/ownerValue``) may undo in `owner`'s repository. A button without
    /// an owner (a result shown by an earlier build) and one of another owner undo nothing:
    /// their command IDs are never looked up here.
    public static func reopening(
        _ commands: [String], storedOwner: String?, for owner: RouteOwner
    ) -> Result<[CommandID], IntentRouteRefusal> {
        guard let storedOwner, let made = RouteOwner(storageValue: storedOwner) else { return .failure(.unowned) }
        guard made == owner else { return .failure(.otherOwner) }
        return .success(CompletionReceipt.commands(from: commands))
    }
}
