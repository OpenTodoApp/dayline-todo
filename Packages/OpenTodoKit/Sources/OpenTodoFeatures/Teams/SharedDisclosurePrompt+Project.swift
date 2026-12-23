import OpenTodoModel
import OpenTodoRepository

extension SharedDisclosurePrompt {
    /// The shared project itself gets another name, colour or position, or is archived or
    /// restored (issue #81).
    public struct ProjectChange: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case edit, reorder, archive, restore
        }

        public let action: Action
        /// The name before and after; `nil` when it stays. The old one is empty for a project
        /// that had none.
        public let name: FieldChange<String>?
        /// The colour before and after, as stored; `nil` when it stays.
        public let color: FieldChange<String?>?
        /// The names of the projects it is listed among, itself included, in their new order;
        /// else empty. Only this device knows the others.
        public let order: [String]

        init(
            action: Action, name: FieldChange<String>? = nil, color: FieldChange<String?>? = nil, order: [String] = []
        ) {
            self.action = action
            self.name = name
            self.color = color
            self.order = order
        }

        init(_ change: SharedDisclosureRequest.ProjectChange) {
            let order = change.order.map(\.name)
            switch change.kind {
            case let .edit(name, color): self.init(action: .edit, name: name, color: color, order: order)
            case .reorder: self.init(action: .reorder, order: order)
            case .archive: self.init(action: .archive, order: order)
            case .restore: self.init(action: .restore, order: order)
            }
        }
    }
}
