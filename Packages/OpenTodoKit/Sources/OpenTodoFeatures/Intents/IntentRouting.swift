import Foundation
import OpenTodoModel
import OpenTodoRepository

// Shortcuts keep what the user picked: a task in Complete Task, a project in Add Task, and
// the Reopen button of a result that is still on screen. Each of them outlives the account
// that was open when it was made, and a server's IDs are only unique within one account
// (issue #54). So everything an App Intent hands to the system names its owner, and is
// only ever acted on in that owner's repository (issue #60).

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
    /// The task `identifier` names in `owner`'s data, or why it may not be used.
    public static func task(_ identifier: String, for owner: RouteOwner) -> Result<TaskID, IntentRouteRefusal> {
        guard let ref = TaskRef(intentIdentifier: identifier) else { return .failure(.unowned) }
        return ref.owner == owner ? .success(ref.value) : .failure(.otherOwner)
    }

    /// The project `identifier` names in `owner`'s data, or why it may not be used.
    public static func project(_ identifier: String, for owner: RouteOwner) -> Result<ProjectID, IntentRouteRefusal> {
        guard let ref = ProjectRef(intentIdentifier: identifier) else { return .failure(.unowned) }
        return ref.owner == owner ? .success(ref.value) : .failure(.otherOwner)
    }

    /// The tasks of `identifiers` that are `owner`'s, in the order given. Tasks of another
    /// owner and bare IDs are left out, so the system finds nothing for them.
    public static func tasks(_ identifiers: [String], for owner: RouteOwner) -> [TaskID] {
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
