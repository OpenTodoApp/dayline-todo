import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The teams' texts (issue #159), from Teams.xcstrings (``TeamStrings``). German follows
/// the OpenTodo web app's wording.
enum TeamText {
    static var assignedToMe: Text { Text("Assigned to me", tableName: "Teams") }
    static var nothingAssigned: Text { Text("Nothing is assigned to you.", tableName: "Teams") }
    static var showOthersTasks: Text { Text("Show tasks assigned to others", tableName: "Teams") }
    static var viewerNote: Text { Text("You can view this project", tableName: "Teams") }
    static var archivedNote: Text {
        Text("This project is archived. Restore it to change it.", tableName: "Teams")
    }
    static var sharedProject: Text { Text("Shared project", tableName: "Teams") }
    static var assignee: Text { Text("Assignee", tableName: "Teams") }
    static var personalScope: Text { Text("In a personal project only you can be assigned.", tableName: "Teams") }

    /// Who a task is assigned to, as the Assignee row and the picker name them.
    static func name(of assignee: Assignee) -> Text {
        switch assignee {
        case .nobody: Text("Unassigned", tableName: "Teams")
        case .you: Text("You", tableName: "Teams")
        case let .member(member) where !member.name.isEmpty: Text(verbatim: member.name)
        case .member, .someoneElse: Text("Someone else", tableName: "Teams")
        }
    }

    /// A member in the picker: "You" for the user, else the name.
    static func name(of member: ProjectMember, me: UserID?) -> Text {
        if member.id == me { return Text("You", tableName: "Teams") }
        if member.name.isEmpty { return Text("Someone else", tableName: "Teams") }
        return Text(verbatim: member.name)
    }

    /// The name a task row shows for someone other than the user, `nil` for none.
    static func rowName(of assignee: Assignee?) -> String? {
        switch assignee {
        case nil, .nobody?, .you?: nil
        case let .member(member)? where !member.name.isEmpty: member.name
        case .member?, .someoneElse?: String(localized: "Someone else", table: "Teams")
        }
    }

    /// A member's role as a string, `nil` for a role this app does not name: for texts
    /// that are put together in code (a comment's author line, VoiceOver values).
    static func roleName(_ role: ProjectRole?) -> String? {
        switch role {
        case .owner?: String(localized: "Owner", table: "Teams")
        case .admin?: String(localized: "Admin", table: "Teams")
        case .editor?: String(localized: "Editor", table: "Teams")
        case .viewer?: String(localized: "Viewer", table: "Teams")
        default: nil
        }
    }

    /// Who a task is assigned to with their role in the task's project, as the Assignee
    /// chip shows and reads it (issue #397): "Alex (Owner)", "You (Editor)"; the name alone
    /// where there is no role to name (nobody, a personal project, someone who left).
    static func nameAndRole(of assignee: Assignee, role: ProjectRole?) -> Text {
        let name = TeamText.name(of: assignee)
        guard assignee != .nobody, let role = TeamText.role(role) else { return name }
        return Text("\(name) (\(role))", tableName: "Teams")
    }

    /// A member's role, `nil` for a role this app does not name.
    static func role(_ role: ProjectRole?) -> Text? {
        switch role {
        case .owner?: Text("Owner", tableName: "Teams")
        case .admin?: Text("Admin", tableName: "Teams")
        case .editor?: Text("Editor", tableName: "Teams")
        case .viewer?: Text("Viewer", tableName: "Teams")
        default: nil
        }
    }
}

/// The people symbol next to a shared project's name (owner decision Q5), as the web app
/// shows it. VoiceOver reads "Shared project".
struct SharedProjectSymbol: View {
    var body: some View {
        Image(systemName: "person.2.fill")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityLabel(TeamText.sharedProject)
            .accessibilityIdentifier("shared-project-symbol")
    }
}

/// "You can view this project": at the top of a project the user may only view (owner
/// decision Q6). The add field, edit controls and reordering are off there.
///
/// An archived project is read-only too (issue #418); its note says how to change that.
struct ViewerNote: View {
    /// The project is archived: the note says so, instead of "You can view this project".
    var isArchived = false

    var body: some View {
        Label {
            (isArchived ? TeamText.archivedNote : TeamText.viewerNote)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: isArchived ? "archivebox" : "eye")
        }
        .font(.subheadline)
        .foregroundStyle(.secondaryText)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("viewer-note")
    }
}

/// "Show tasks assigned to others" in Today's and Upcoming's menus (owner decision Q4):
/// shown while a shared project has another member; the account's synced choice
/// (`user_prefs.today_assignees`). An encrypted session shows the choice and can't change
/// it (``EncryptedSession``).
struct OthersTasksToggle: View {
    let team: TeamModel

    @Environment(\.isEncryptedSession) private var isEncryptedSession

    var body: some View {
        if team.offersOthersTasksSwitch {
            Toggle(
                isOn: Binding(get: { team.showsOthersTasks }, set: { team.setShowsOthersTasks($0) })
            ) {
                Label {
                    TeamText.showOthersTasks
                } icon: {
                    Image(systemName: "person.2")
                }
            }
            .disabled(isEncryptedSession)
            .accessibilityIdentifier("show-others-tasks")
            if isEncryptedSession { EncryptedSession.unsupportedChange }
        }
    }
}

/// The choices of the member picker (T4): Unassigned, then the user ("You"), then the
/// other members of the task's shared project by name, each with a checkmark on the
/// current one. In a personal project only "You" (``TaskAssignment``).
struct AssigneeChoices: View {
    let assignment: TaskAssignment
    let me: UserID?
    let onChoose: (UserID?) -> Void

    var body: some View {
        choice(nil, isCurrent: assignment.assignee == .nobody) {
            TeamText.name(of: .nobody)
        } avatar: {
            Image(systemName: "person.crop.circle.dashed")
                .resizable()
                .foregroundStyle(.secondary)
                .frame(width: avatarSize, height: avatarSize)
        }
        ForEach(assignment.members) { member in
            choice(member.id, isCurrent: isCurrent(member)) {
                TeamText.name(of: member, me: me)
            } detail: {
                assignment.canAssignOthers ? TeamText.role(member.role) : nil
            } avatar: {
                // The member's picture or initial (issue #397); the name and the role
                // beside it say who it is.
                PersonAvatar(userID: member.id, name: member.name, diameter: Self.avatarDiameter)
            }
        }
    }

    private static let avatarDiameter: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var avatarScale: CGFloat = 1
    /// The size ``PersonAvatar`` draws at, for the symbol in Unassigned's place.
    private var avatarSize: CGFloat { min(Self.avatarDiameter * avatarScale, 44) }

    private func isCurrent(_ member: ProjectMember) -> Bool {
        switch assignment.assignee {
        case .you: member.id == me
        case let .member(current): current.id == member.id
        case let .someoneElse(id): id == member.id
        case .nobody: false
        }
    }

    private func choice(
        _ id: UserID?, isCurrent: Bool, title: () -> Text, detail: () -> Text? = { nil },
        @ViewBuilder avatar: () -> some View
    ) -> some View {
        let title = title()
        let detail = detail()
        let avatar = avatar()
        let nameInset = avatarSize + 8
        return Button {
            onChoose(id)
        } label: {
            HStack(spacing: 8) {
                avatar
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    title
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        detail
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                    }
                }
                Spacer(minLength: 8)
                if isCurrent {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.accentText)
                        .accessibilityHidden(true)
                }
            }
            // Every row's separator starts at the name, after the avatar and the spacing. Left
            // to the list it starts at the row's first text: the name under Unassigned's
            // symbol, but the initial inside a member's circle (issue #428). On the row, not on
            // the names: the stack around them didn't pass a guide of theirs on (issue #3).
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + nameInset }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("assignee-\(id?.rawValue ?? "nobody")")
    }
}

extension EnvironmentValues {
    /// The window's team (``TaskLists/team``, issue #159): task rows name the assignee and
    /// turn read-only in a project the user may only view; project rows show the people
    /// symbol. `nil` (previews) shows neither. The shells set it at their root.
    @Entry var teamModel: TeamModel? = nil
}
