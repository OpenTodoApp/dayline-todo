import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

// Issues #54 and #60: what Shortcuts stores (a task, a project, a result's Reopen button)
// names its owner, and is only acted on in that owner's repository. Two accounts hold a
// task `t1` and a project `p1` each; nothing made for one ever reaches the other's.

private let now = Fixtures.referenceDate
private let ownerA = RouteOwner.account(AccountID(rawValue: "account-a"))
private let ownerB = RouteOwner.account(AccountID(rawValue: "account-b"))

/// An account's repository with the task `t1` in the project `p1`, under the account's own
/// title.
private func makeRepository(_ title: String) -> FixtureRepository {
    FixtureRepository(
        projects: [Project(id: "p1", name: "Project of \(title)", position: 1_000)],
        tasks: [TaskItem(id: "t1", title: title, projectID: "p1", createdAt: now)],
        calendar: Fixtures.referenceCalendar, now: { now })
}

/// Complete Task as the intent runs it: the entity's ID routed for the current target, then
/// the write in the target's repository. `nil` when the route is refused (nothing is read
/// or written).
private func complete(_ entityID: String, in target: IntentTarget) async -> CompletionReceipt? {
    guard case let .success(shown) = IntentRouting.task(entityID, for: target.owner) else { return nil }
    let outcome = await CompleteTaskAction.complete(shown, in: target.repository, at: now)
    return CompletionReceipt(outcome, owner: target.owner)
}

/// The Reopen button as the intent runs it; `nil` when the route is refused.
private func reopen(_ receipt: CompletionReceipt, storedOwner: String?, in target: IntentTarget) async
    -> ReopenTaskOutcome?
{
    guard
        case let .success(commands) = IntentRouting.reopening(
            receipt.commandValues, storedOwner: storedOwner, for: target.owner)
    else { return nil }
    return await CompleteTaskAction.reopen(commands, in: target.repository)
}

@Suite("App Intents: identifiers with their owner")
struct IntentIdentifierTests {
    @Test("A task and a project survive the trip through Shortcuts with their owner")
    func roundTrip() throws {
        for owner in [ownerA, ownerB, .demo, .fixtures] {
            let task = TaskRef("t1", owner: owner)
            #expect(TaskRef(intentIdentifier: task.intentIdentifier) == task)
            let project = ProjectRef("p1", owner: owner)
            #expect(ProjectRef(intentIdentifier: project.intentIdentifier) == project)
        }
        // IDs with dots (the separator) stay whole.
        let dotted = TaskRef("a.b.c", owner: ownerA)
        #expect(TaskRef(intentIdentifier: dotted.intentIdentifier) == dotted)
    }

    @Test("A task keeps the mark it was picked with; without one it is stored as since 1.0 (issue #81)")
    func marks() {
        for id in ["t1", "a.b.c"] as [TaskID] {
            let marked = Routed(ShownTask(id, namesake: "1k.9z"), owner: ownerA)
            #expect(Routed<ShownTask>(intentIdentifier: marked.intentIdentifier) == marked)
            #expect(IntentRouting.task(marked.intentIdentifier, for: ownerA) == .success(marked.value))
            #expect(IntentRouting.task(marked.intentIdentifier, for: ownerB) == .failure(.otherOwner))
            #expect(TaskRef(intentIdentifier: marked.intentIdentifier) == nil, "The mark is never dropped")
            #expect(ProjectRef(intentIdentifier: marked.intentIdentifier) == nil)
            let other = Routed(ShownTask(id, namesake: "1k.9y"), owner: ownerA)
            #expect(other.intentIdentifier != marked.intentIdentifier)
        }
        let stored = "intent-task.v1.YWNjb3VudDphY2NvdW50LWE=.t1"
        #expect(Routed(ShownTask("t1"), owner: ownerA).intentIdentifier == stored)
        #expect(IntentRouting.task(stored, for: ownerA) == .success(ShownTask("t1")))
    }

    @Test("The same task ID of two accounts gives two identifiers")
    func distinct() {
        #expect(TaskRef("t1", owner: ownerA).intentIdentifier != TaskRef("t1", owner: ownerB).intentIdentifier)
        // An account whose ID reads "demo" is not the demo.
        let named = RouteOwner.account(AccountID(rawValue: "demo"))
        #expect(TaskRef("t1", owner: named).intentIdentifier != TaskRef("t1", owner: .demo).intentIdentifier)
    }

    @Test("A bare ID of an earlier build, another kind and damaged identifiers name nothing")
    func rejects() {
        let task = TaskRef("t1", owner: ownerA).intentIdentifier
        let project = ProjectRef("p1", owner: ownerA).intentIdentifier
        #expect(TaskRef(intentIdentifier: "t1") == nil)
        #expect(ProjectRef(intentIdentifier: "p1") == nil)
        #expect(TaskRef(intentIdentifier: project) == nil, "A project is not a task")
        #expect(ProjectRef(intentIdentifier: task) == nil)
        // A Spotlight identifier is not a Shortcuts one.
        #expect(TaskRef(intentIdentifier: TaskRef("t1", owner: ownerA).spotlightIdentifier) == nil)
        for damaged in [
            "", "intent-task", "intent-task.v1", "intent-task.v1..t1", "intent-task.v1.not-base64.t1",
            "intent-task.v2." + Data("account:account-a".utf8).base64EncodedString() + ".t1",
            "intent-task.v1." + Data("account:".utf8).base64EncodedString() + ".t1",
            "intent-task.v1." + Data("account:account-a".utf8).base64EncodedString() + ".",
        ] {
            #expect(TaskRef(intentIdentifier: damaged) == nil, "\(damaged)")
            #expect(Routed<ShownTask>(intentIdentifier: damaged) == nil, "\(damaged)")
        }
        // With a mark: `YTE=` is one, and `eA==` is no owner.
        let owner = Data("account:account-a".utf8).base64EncodedString()
        for damaged in [
            "intent-task.v2.\(owner)..t1", "intent-task.v2.\(owner).not-base64.t1", "intent-task.v2..YTE=.t1",
            "intent-task.v2.eA==.YTE=.t1", "intent-task.v2.\(owner).YTE=.", "intent-task.v2.\(owner).YTE=",
            "intent-task.v3.\(owner).YTE=.t1", "intent-project.v2.\(owner).YTE=.t1",
        ] {
            #expect(IntentRouting.task(damaged, for: ownerA) == .failure(.unowned), "\(damaged)")
        }
    }

    @Test("Routing: the owner's own, another owner's, and one without an owner")
    func routing() {
        let task = TaskRef("t1", owner: ownerA).intentIdentifier
        #expect(IntentRouting.task(task, for: ownerA) == .success(ShownTask("t1")))
        #expect(IntentRouting.task(task, for: ownerB) == .failure(.otherOwner))
        #expect(IntentRouting.task(task, for: .demo) == .failure(.otherOwner))
        #expect(IntentRouting.task("t1", for: ownerA) == .failure(.unowned))
        let project = ProjectRef("p1", owner: ownerB).intentIdentifier
        #expect(IntentRouting.project(project, for: ownerB) == .success("p1"))
        #expect(IntentRouting.project(project, for: ownerA) == .failure(.otherOwner))
        #expect(IntentRouting.project("p1", for: ownerB) == .failure(.unowned))
        // The system asks for stored entities by ID: only the open owner's are found.
        let mixed = [task, "t1", TaskRef("t2", owner: ownerB).intentIdentifier, TaskRef("t3", owner: ownerA).intentIdentifier]
        #expect(IntentRouting.tasks(mixed, for: ownerA) == [ShownTask("t1"), ShownTask("t3")])
        #expect(IntentRouting.tasks(mixed, for: ownerB) == [ShownTask("t2")])
        #expect(IntentRouting.projects([project, "p1"], for: ownerA).isEmpty)
    }
}

@Suite("App Intents: two accounts with the same IDs")
struct IntentAccountRoutingTests {
    @Test("The followed repository carries its owner; a window's is on the fixtures; signed out there is none")
    func followedOwner() {
        let a = makeRepository("A")
        var followed = FollowedRepository()
        #expect(followed.target == nil)
        followed.registerWindow(a)
        #expect(followed.target?.owner == .fixtures)
        followed.follow(a, owner: ownerA)
        #expect(followed.target?.owner == ownerA)
        #expect(followed.target.map { $0.repository as AnyObject } === a)
        followed.follow(nil, owner: .demo)
        #expect(followed.target == nil, "Signed out: no target, whatever the owner")
        #expect(followed.repository == nil)
    }

    @Test("A task picked in A is completed in A only, also after switching to B and back")
    func completeAcrossSwitch() async throws {
        let (a, b) = (makeRepository("A"), makeRepository("B"))
        var followed = FollowedRepository()
        followed.follow(a, owner: ownerA)
        // The shortcut stores the task while A is open.
        let stored = TaskRef("t1", owner: try #require(followed.target).owner).intentIdentifier

        // The app switches to B; the shortcut runs.
        followed.follow(b, owner: ownerB)
        #expect(await complete(stored, in: try #require(followed.target)) == nil)
        #expect(await b.task("t1")?.isCompleted == false, "B's task with the same ID is untouched")
        #expect(await a.task("t1")?.isCompleted == false)
        // The system resolving the stored entity finds nothing in B.
        let found = await TaskShortcutQuery.tasks(for: IntentRouting.tasks([stored], for: ownerB), in: b)
        #expect(found.isEmpty)

        // Back on A it completes A's task.
        followed.follow(a, owner: ownerA)
        let back = try #require(followed.target)
        let receipt = try #require(await complete(stored, in: back))
        #expect(receipt.owner == ownerA)
        #expect(await a.task("t1")?.isCompleted == true)
        #expect(await b.task("t1")?.isCompleted == false)
    }

    @Test("A saved shortcut refuses a missing or newly archived project before completing")
    func staleProject() async throws {
        let a = makeRepository("A")
        let b = makeRepository("B")
        let orphan = FixtureRepository(tasks: [TaskItem(id: "t1", title: "Removed", projectID: "p1", createdAt: now)])
        let identifier = TaskRef("t1", owner: ownerA).intentIdentifier
        try #require(await TaskShortcutQuery.tasks(for: ["t1"], in: a).count == 1)
        await a.setArchived(true, of: "p1")
        for repository in [a, orphan] {
            #expect(await TaskShortcutQuery.tasks(for: ["t1"], in: repository).isEmpty)
            #expect(await complete(identifier, in: IntentTarget(repository: repository, owner: ownerA)) == nil)
            #expect(await repository.task("t1")?.isCompleted == false)
        }
        #expect(await complete(identifier, in: IntentTarget(repository: b, owner: ownerB)) == nil)
        #expect(await b.task("t1")?.isCompleted == false)
    }

    @Test("A bare task ID stored by an earlier build completes nothing in either account")
    func legacyIdentifier() async throws {
        let (a, b) = (makeRepository("A"), makeRepository("B"))
        for target in [IntentTarget(repository: a, owner: ownerA), IntentTarget(repository: b, owner: ownerB)] {
            #expect(await complete("t1", in: target) == nil)
        }
        #expect(await a.task("t1")?.isCompleted == false)
        #expect(await b.task("t1")?.isCompleted == false)
    }

    @Test("Reopen stays with the account that completed: nothing is undone in B, and A reopens once")
    func reopenIsBound() async throws {
        let (a, b) = (makeRepository("A"), makeRepository("B"))
        let targetA = IntentTarget(repository: a, owner: ownerA)
        let targetB = IntentTarget(repository: b, owner: ownerB)
        let stored = TaskRef("t1", owner: ownerA).intentIdentifier
        let receipt = try #require(await complete(stored, in: targetA))
        #expect(receipt.ownerValue == ownerA.storageValue)
        // B's own task is completed too, so a wrongly routed Reopen would have something to undo.
        let other = try #require(await complete(TaskRef("t1", owner: ownerB).intentIdentifier, in: targetB))

        // The result is still on screen after the switch to B.
        #expect(await reopen(receipt, storedOwner: receipt.ownerValue, in: targetB) == nil)
        #expect(await b.task("t1")?.isCompleted == true)
        #expect(await a.task("t1")?.isCompleted == true)
        // A button of an earlier build names no owner: it reopens nothing anywhere.
        #expect(await reopen(receipt, storedOwner: nil, in: targetA) == nil)
        #expect(await reopen(receipt, storedOwner: "", in: targetA) == nil)
        #expect(await reopen(receipt, storedOwner: "account-a", in: targetA) == nil, "Not a stored owner")
        #expect(await a.task("t1")?.isCompleted == true)

        // In A it takes the completion back, once.
        #expect(await reopen(receipt, storedOwner: receipt.ownerValue, in: targetA) == .reopened)
        #expect(await a.task("t1")?.isCompleted == false)
        #expect(await reopen(receipt, storedOwner: receipt.ownerValue, in: targetA) == .alreadyReopened)
        #expect(await b.task("t1")?.isCompleted == true, "B's completion is its own")
        #expect(await reopen(other, storedOwner: other.ownerValue, in: targetB) == .reopened)
    }

    @Test("Undo is performed only while its target is still the app's: same owner, same repository")
    func undoTarget() {
        let (a, b) = (makeRepository("A"), makeRepository("B"))
        let registered = IntentTarget(repository: a, owner: ownerA)
        var followed = FollowedRepository()
        followed.follow(a, owner: ownerA)
        #expect(registered.isSame(as: followed.target))
        followed.follow(b, owner: ownerB)
        #expect(!registered.isSame(as: followed.target), "Another account")
        followed.follow(nil, owner: .demo)
        #expect(!registered.isSame(as: followed.target), "Signed out")
        // Signed in again: the account's ID is the same, its repository is a new one.
        followed.follow(makeRepository("A"), owner: ownerA)
        #expect(!registered.isSame(as: followed.target))
        // The same repository reported for another owner is not the target either.
        followed.follow(a, owner: ownerB)
        #expect(!registered.isSame(as: followed.target))
    }

    @Test("A project picked in A is never used for a task added in B")
    func projectAcrossSwitch() async throws {
        let (a, b) = (makeRepository("A"), makeRepository("B"))
        let stored = ProjectRef("p1", owner: ownerA).intentIdentifier
        #expect(IntentRouting.project(stored, for: ownerB) == .failure(.otherOwner))
        #expect(IntentRouting.project("p1", for: ownerB) == .failure(.unowned))
        let projectID = try IntentRouting.project(stored, for: ownerA).get()
        try await a.create(TaskDraft(title: "New in A", projectID: projectID))
        #expect((await currentValue(of: a.project("p1")) ?? []).map(\.title).contains("New in A"))
        #expect((await currentValue(of: b.project("p1")) ?? []).map(\.title) == ["B"])
    }
}

@Suite("Widget links: a task is opened for the account it was drawn for")
struct WidgetOpenRequestTests {
    @Test("Only a window of the widget's account takes the task; another account's window never looks it up")
    func ownedTask() throws {
        let link = ExtensionLink.task("t1", account: "account-a")
        let (request, owner) = try #require(OpenRequest.widget(link))
        #expect(request == .task("t1"))
        #expect(owner == ownerA)

        // The app has B open by now: B's window drops it, though B has a task `t1` too.
        var pending = PendingOpenRequests()
        pending.request(request, owner: owner)
        #expect(pending.take(for: ownerB) == nil)
        #expect(pending.take(for: ownerA) == nil, "Dropped, not kept for a later window")

        pending.request(request, owner: owner)
        #expect(pending.take(for: ownerA) == .task("t1"))
    }

    @Test("The same for the list a widget is set to (issue #128)")
    func ownedList() throws {
        let place = WidgetListPlace.project("p1", namesake: nil)
        let (request, owner) = try #require(
            OpenRequest.widget(.list(WidgetListID(account: "account-a", place: place))))
        #expect(request == .list(place))
        #expect(owner == ownerA)

        var pending = PendingOpenRequests()
        pending.request(request, owner: owner)
        #expect(pending.take(for: ownerB) == nil, "B can have a project `p1` too")
        #expect(pending.take(for: ownerA) == nil, "Dropped, not kept for a later window")
        pending.request(request, owner: owner)
        #expect(pending.take(for: ownerA) == .list(place))

        // It is looked up first: nothing opens by the request alone, and no other place instead.
        let shown = NavigationState()
        #expect(shown.opening(.list(place)) == shown)
    }

    @Test("A task link without an account opens Today; Today needs no owner; Quick Add is no place")
    func others() throws {
        for link in [ExtensionLink.unownedTask, .today] {
            let (request, owner) = try #require(OpenRequest.widget(link))
            #expect(request == .today)
            #expect(owner == nil)
            var pending = PendingOpenRequests()
            pending.request(request, owner: owner)
            #expect(pending.take(for: ownerB) == .today)
        }
        // The link an earlier build's widget wrote, as the app receives it.
        let url = try #require(URL(string: "opentodo-extension://task/t1"))
        let legacy = try #require(ExtensionLink(url: url))
        #expect(OpenRequest.widget(legacy)?.request == .today)
        #expect(OpenRequest.widget(.quickAdd) == nil)
    }
}
