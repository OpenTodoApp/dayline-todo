import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The account's team in one window (issue #159): its shared projects with the user's
/// role, who tasks are assigned to, and the "Show tasks assigned to others" switch of
/// Today and Upcoming.
///
/// - **Shared projects** show a people symbol next to their name (``isShared(_:)``).
/// - **Viewer:** a project the user may only view is read-only (``isReadOnly(_:)``): no
///   add field, no edit controls, no reordering; the user's own reminders stay possible.
/// - **Others' tasks:** Today and Upcoming leave out the tasks assigned to someone else
///   unless ``showsOthersTasks`` is on (``visible(_:)``; upstream web/src/lib/dayLists.ts
///   v1.15.0). The Today count and the app badge count what Today lists (owner decision
///   of 2026-12-11; upstream's always leave them out, web/src/lib/sidebarCounts.ts).
///   The switch is the account's synced `user_prefs.today_assignees`
///   (``Repository/showsOthersTasks()``; owner decision, 2026-12-10: follow the server).
/// - **Profile pictures** (issue #397): the user's own (``ownAvatar``) and the members'
///   (``avatar(of:version:)``), from the account's server through the repository; the
///   initials show wherever there is none.
@Observable
@MainActor
public final class TeamModel {
    /// The account's ID and memberships, ``Team/none`` until the first value, with the
    /// archived projects of ``projects`` (``Team/archivedProjects``, issue #418).
    public var team: Team {
        var team = membership
        team.archivedProjects = projects?.archivedIDs ?? []
        return team
    }
    /// The team as the repository sends it.
    private var membership: Team = .none
    /// The window's projects, whose archived ones are read-only and never a target for a
    /// task (issue #418). `nil` where no project list is shown.
    public var projects: ProjectsModel?
    /// `true` while Today and Upcoming show the tasks assigned to others; off until
    /// ``run()`` has read the account's choice.
    public private(set) var showsOthersTasks = false
    /// The signed-in account's own profile picture (issue #397), as bytes the repository
    /// has checked; `nil` while there is none to show (no picture, not loaded, offline),
    /// and then the app shows the account's initial. Follows ``Team/me`` and the picture's
    /// version: the cached picture first, then the one of the current version.
    public private(set) var ownAvatar: Data?
    /// The version of the account's own picture (``Repository/ownAvatarVersion()``): `0`
    /// for none, `nil` while it is not known.
    public private(set) var ownAvatarVersion: Int?

    @ObservationIgnored private let repository: any Repository
    /// The account's choice as last read or written: what ``showsOthersTasks`` goes back to
    /// when the latest choice made here cannot be stored.
    @ObservationIgnored private var storedShowsOthersTasks = false
    /// Choices made here (``setShowsOthersTasks(_:)``) whose write has not ended yet.
    @ObservationIgnored private var switchWritesInFlight = 0
    /// The write of the latest of them, which the next one waits for.
    @ObservationIgnored private var latestSwitchWrite: Task<Void, Never>?
    /// The subscription ``observeSwitch()`` reads. The last write under way cancels it.
    @ObservationIgnored private var switchSubscription: Task<Void, Never>?

    public init(repository: any Repository) {
        self.repository = repository
    }

    /// Today's and Upcoming's menus offer "Show tasks assigned to others": a shared project
    /// has a member other than the user (upstream web/src/app/task-list/ListMenu.tsx).
    public var offersOthersTasksSwitch: Bool { team.hasOtherMembers }

    /// The app offers Assigned to me: the account shares a project ("Assigned to me only
    /// where tasks can be assigned: when the account shares a project", upstream
    /// web/src/app/ViewsView.tsx v1.15.0).
    public var offersAssignedToMe: Bool { team.sharesProjects }

    /// Turns "Show tasks assigned to others" on or off: the lists follow at once, and the
    /// account's choice is written (``Repository/setShowsOthersTasks(_:)``), which applies
    /// offline too and reaches the other devices through sync. Choices made in quick
    /// succession are written one after the other, so the latest one is stored last. When
    /// that one cannot be stored, the switch goes back to what is.
    /// - Returns: The write, for tests to wait on.
    @discardableResult
    public func setShowsOthersTasks(_ isOn: Bool) -> Task<Void, Never> {
        showsOthersTasks = isOn
        switchWritesInFlight += 1
        let earlier = latestSwitchWrite
        let write = Task {
            await earlier?.value
            if (try? await repository.setShowsOthersTasks(isOn)) != nil { storedShowsOthersTasks = isOn }
            switchWritesInFlight -= 1
            guard switchWritesInFlight == 0 else { return }
            latestSwitchWrite = nil
            if showsOthersTasks != storedShowsOthersTasks { showsOthersTasks = storedShowsOthersTasks }
            switchSubscription?.cancel()
        }
        latestSwitchWrite = write
        return write
    }

    // MARK: Profile pictures (issue #397)

    /// The version of the profile picture of `user`: the account's own
    /// (``ownAvatarVersion``) for the user, else as the memberships list it; `nil` when it
    /// is not known.
    public func avatarVersion(of user: UserID) -> Int? {
        user == team.me ? ownAvatarVersion : team.avatarVersion(of: user)
    }

    /// The profile picture of `user` at `version` (``avatarVersion(of:)``), loaded off the
    /// main actor and cached by the repository; `nil` when there is none to show, and then
    /// the view shows the initials. Someone no membership lists (a former member) has no
    /// picture: nothing is asked for them.
    public nonisolated func avatar(of user: UserID, version: Int?) async -> Data? {
        await repository.avatar(of: user, version: version)
    }

    /// `true` when the picture of `user` could show: the user's own account, or a member a
    /// membership lists with a picture. Views use it to skip loading for everyone else.
    public func mayHaveAvatar(_ user: UserID) -> Bool {
        if user == team.me { return ownAvatarVersion != 0 }
        return (team.avatarVersion(of: user) ?? 0) > 0
    }

    /// Asks the server for the version of the user's own picture now and shows the picture
    /// of that version: Settings calls it when it opens, because elsewhere the version is
    /// asked rarely (``Repository/refreshedOwnAvatarVersion()``). Nothing changes while the
    /// version is not known.
    public func refreshOwnAvatar() async {
        guard let version = await repository.refreshedOwnAvatarVersion(), version != ownAvatarVersion else { return }
        ownAvatarVersion = version
        await loadOwnAvatar()
    }

    /// `true` when `projectID` is shared (the people symbol).
    public func isShared(_ projectID: ProjectID?) -> Bool { team.isShared(projectID) }

    /// `true` when the user may only view `projectID`, or it is archived.
    public func isReadOnly(_ projectID: ProjectID?) -> Bool { team.isReadOnly(projectID) }

    /// `true` when `projectID` is archived: read-only until it is restored (issue #418).
    public func isArchived(_ projectID: ProjectID?) -> Bool { team.isArchived(projectID) }

    /// `true` when the user may only view the project of `task`.
    public func isReadOnly(_ task: TaskItem) -> Bool { team.isReadOnly(task) }

    /// Who `task` is assigned to.
    public func assignee(of task: TaskItem) -> Assignee { team.assignee(of: task) }

    /// The assignee a task row names: another member or someone else, never the user and
    /// never nobody (a row says nothing then). `nil` outside teams.
    public func rowAssignee(of task: TaskItem) -> Assignee? {
        switch team.assignee(of: task) {
        case .nobody, .you: nil
        case let other: other
        }
    }

    /// Whose picture or initial a task row shows at its trailing edge (issue #397, owner
    /// decision of 2026-12-12): the assignee of a task in a shared project, the user
    /// included. `nil` for a task without an assignee and for one outside shared projects,
    /// so such a row does no work for it.
    public func rowAvatar(of task: TaskItem) -> RowAvatar? {
        guard let id = task.assigneeID, team.isShared(task.projectID) else { return nil }
        let name = team.memberName(of: id, in: task.projectID)
        return RowAvatar(userID: id, name: name, isUser: id == team.me)
    }

    /// The assignee a task row draws (``rowAvatar(of:)``).
    public struct RowAvatar: Hashable, Sendable {
        public var userID: UserID
        /// The member's name, for the initial; `nil` when no membership names them.
        public var name: String?
        /// The assignee is the user: the row says "Assigned to you" to VoiceOver.
        public var isUser: Bool

        public init(userID: UserID, name: String?, isUser: Bool) {
            self.userID = userID
            self.name = name
            self.isUser = isUser
        }
    }

    /// Why moving `task` to `projectID` is not possible, `nil` when it is: out of or into a
    /// project the user may only view. A move into or out of a shared project is possible:
    /// the repository copies the task there (issue #334).
    public func moveRefusal(of task: TaskItem, to projectID: ProjectID?) -> UnsupportedWrite? {
        let move = Command.move(
            id: "check", taskID: task.id, from: task.placement, to: TaskPlacement(projectID: projectID))
        return team.refusal(for: move, current: task)
    }

    /// `true` when the user may add and move tasks in `projectID` (``Team/canWriteTasks(in:)``).
    public func canWriteTasks(in projectID: ProjectID?) -> Bool { team.canWriteTasks(in: projectID) }

    /// The projects a task can be added to or moved to: `rows` without the ones the user
    /// may only view, which the server refuses (issue #334). Shared projects the user may
    /// edit stay: a move into or out of one is a copy (``moveRefusal(of:to:)``).
    public func taskTargets(_ rows: [ProjectRow]) -> [ProjectRow] {
        rows.filter { team.canWriteTasks(in: $0.id) }
    }

    /// The user whose others' tasks ``visible(_:)`` leaves out; `nil` while it leaves out
    /// none. The same value leaves out the same tasks (``Team/isAssignedToSomeoneElse(_:)``
    /// compares with the user's ID alone), so a list filtered with it can be kept.
    var hidesOthersTasksFor: UserID? { showsOthersTasks ? nil : membership.me }

    /// `buckets` as Today shows them: without others' tasks unless ``showsOthersTasks``.
    public func visible(_ buckets: TodayBuckets) -> TodayBuckets {
        showsOthersTasks ? buckets : team.withoutOthersTasks(buckets)
    }

    /// `days` as Upcoming shows them: without others' tasks unless ``showsOthersTasks``.
    public func visible(_ days: [UpcomingDay]) -> [UpcomingDay] {
        showsOthersTasks ? days : team.withoutOthersTasks(days)
    }

    /// `tasks` without others' tasks unless ``showsOthersTasks``.
    public func visible(_ tasks: [TaskItem]) -> [TaskItem] {
        showsOthersTasks ? tasks : team.withoutOthersTasks(tasks)
    }

    /// Follows the team and the account's switch until the calling task is cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeTeam() }
            group.addTask { await self.observeSwitch() }
            group.addTask { await self.observeOwnAvatar() }
        }
    }

    private func observeTeam() async {
        for await team in repository.team() where team != membership {
            let hadMe = membership.me
            membership = team
            if team.me != hadMe { await loadOwnAvatar() }
        }
    }

    private func observeOwnAvatar() async {
        for await version in repository.ownAvatarVersion() {
            ownAvatarVersion = version
            await loadOwnAvatar()
        }
    }

    /// Reads the user's own picture for the account and version known now. An answer that
    /// arrives after either changed is dropped: the load that follows the change decides.
    private func loadOwnAvatar() async {
        guard let me = team.me else {
            ownAvatar = nil
            return
        }
        let version = ownAvatarVersion
        let picture = await repository.avatar(of: me, version: version)
        guard team.me == me, ownAvatarVersion == version else { return }
        if picture != ownAvatar { ownAvatar = picture }
    }

    /// Follows the account's choice, which another window or device can change too.
    ///
    /// A value read before a choice made here was written can arrive after it and would turn
    /// the switch back. So values are ignored until the last write has ended, and that write
    /// cancels the subscription. A new one starts with the value as it is then: the old one
    /// would not repeat a value it has sent before, even if it was ignored here. A stream that
    /// ends by itself is not asked again.
    private func observeSwitch() async {
        var isOutdated = true
        while isOutdated, !Task.isCancelled {
            let subscription = Task {
                for await isOn in repository.showsOthersTasks() {
                    guard !Task.isCancelled else { return }
                    guard switchWritesInFlight == 0 else { continue }
                    storedShowsOthersTasks = isOn
                    if isOn != showsOthersTasks { showsOthersTasks = isOn }
                }
            }
            switchSubscription = subscription
            await withTaskCancellationHandler {
                await subscription.value
            } onCancel: {
                subscription.cancel()
            }
            isOutdated = subscription.isCancelled
        }
    }
}
