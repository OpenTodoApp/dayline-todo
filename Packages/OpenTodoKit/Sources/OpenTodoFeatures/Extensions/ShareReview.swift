import Observation
import OpenTodoExtensionBridge
import OpenTodoModel

/// The app clears this when it stops following an account. No task text goes in scene storage.
@Observable
@MainActor
public final class ShareReview {
    public private(set) var editor: Editor?
    public private(set) var sealedIssueCount = 0
    /// Shares from before the account was encrypted that wait for a decision, the one in ``editor``
    /// among them (issue #81).
    public private(set) var earlierShareCount = 0
    /// Widget changes from before the account was encrypted. They are shown, never applied.
    public private(set) var earlierWidgetChanges: [EarlierWidgetChange] = []

    public init() {}

    /// Keep only a number for sealed shares, never a draft, a title or a list of IDs.
    /// A partial read can't establish that an earlier problem has gone away.
    /// - Parameters:
    ///   - workspaces: the account's, when the one the share was saved to is gone
    ///     (``ExtensionCommandIntake/workspacesForReview``).
    ///   - earlier: with `sealedReport`, what the unlocked account's extensions saved before it was
    ///     encrypted. `nil` is unknown: what is shown stays until the app clears it, which it does
    ///     as soon as the account is locked or another one opens.
    public func show(
        _ command: ExtensionCommand?, workspaces: [Workspace]? = nil, sealedReport: ExtensionIntakeReport? = nil,
        earlier: EarlierSaves? = nil
    ) {
        if let sealedReport {
            let count = Set(sealedReport.unopened).union(sealedReport.needsEditing).count
            if count > 0 || !sealedReport.stoppedEarly { sealedIssueCount = count }
            if let earlier {
                earlierShareCount = earlier.shares.count
                earlierWidgetChanges = earlier.widgetChanges
                edit(earlier.shares.first, workspaces: earlier.workspaces, isEarlier: true)
            } else if editor?.isEarlier == false {
                editor = nil
            }
            return
        }
        sealedIssueCount = 0
        earlierShareCount = 0
        earlierWidgetChanges = []
        edit(command, workspaces: workspaces, isEarlier: false)
    }

    private func edit(_ command: ExtensionCommand?, workspaces: [Workspace]?, isEarlier: Bool) {
        if let editor, editor.command == command, editor.isEarlier == isEarlier {
            editor.update(workspaces)
        } else {
            editor = command.flatMap { Editor($0, workspaces: workspaces, isEarlier: isEarlier) }
        }
    }

    /// The intake found that `command` was taken in before and wants to remove it
    /// (``ExtensionCommandIntake``). An entry the user has not touched goes, and its editor with it,
    /// in one step, so nothing can be typed into it any more.
    /// - Returns: `false` while something of the user would vanish with it: text they changed, a
    ///   save that is still running, or a message they have not answered.
    public func letGo(of command: ExtensionCommand) -> Bool {
        guard let editor, editor.isEarlier, editor.command == command else { return true }
        guard !editor.saving, !editor.isEdited, editor.earlierResult?.needsAttention != true else { return false }
        self.editor = nil
        return true
    }

    /// All windows edit the same in-memory copy. A refresh for the same command
    /// leaves unsaved edits alone. Each new command gets a separate editor.
    ///
    /// A share whose workspace is gone (issue #60) needs a new Inbox of the same account:
    /// ``places`` lists them, and none is picked for the user.
    @Observable
    @MainActor
    public final class Editor {
        /// An Inbox to pick; without a workspace the only one of a server that has none.
        public struct Place: Identifiable, Hashable, Sendable {
            public let id: ExtensionCommand.Destination
            public let workspace: Workspace?
        }

        public let command: ExtensionCommand
        /// Saved before the account was encrypted: its text stays in memory, so nothing offers to
        /// copy it, and the user can discard it.
        public let isEarlier: Bool
        public var title: String
        public var notes: String
        public var saving = false
        public var failed = false
        /// What the last attempt to add a share from before the encryption came to.
        public var earlierResult: EarlierShareResult?
        /// Empty when the share keeps its destination.
        public private(set) var places: [Place] = []
        /// The picked one of ``places``.
        public var place: ExtensionCommand.Destination?
        /// The user changed something that is stored nowhere yet.
        var isEdited: Bool {
            guard case let .create(_, title, notes) = command.action else { return false }
            return self.title != title || self.notes != notes ?? "" || place != nil
        }
        /// The text can be saved once an Inbox is picked.
        public var needsPlace: Bool { !places.isEmpty && place == nil }
        /// The text as edited, with the limit of the account it goes to.
        public var draft: SharedTaskDraft {
            SharedTaskDraft(
                title: title, notes: notes,
                maximumTextBytes: isEarlier ? SyncValueSize.maximumBytesBeforeEncryption : SyncValueSize.maximumBytes)
        }

        /// A workspace that is gone meanwhile is not offered, and no longer picked.
        fileprivate func update(_ workspaces: [Workspace]?) {
            let current: [Place]
            if let workspaces, !workspaces.isEmpty {
                current = workspaces.map {
                    Place(id: ExtensionCommand.Destination(workspaceID: $0.id), workspace: $0)
                }
            } else {
                current = workspaces == nil ? [] : [Place(id: ExtensionCommand.Destination(), workspace: nil)]
            }
            guard current != places else { return }
            places = current
            if !places.contains(where: { $0.id == place }) { place = nil }
        }

        init?(_ command: ExtensionCommand, workspaces: [Workspace]?, isEarlier: Bool) {
            guard case let .create(_, title, notes) = command.action else { return nil }
            self.command = command
            self.isEarlier = isEarlier
            self.title = title
            self.notes = notes ?? ""
            update(workspaces)
        }
    }
}
