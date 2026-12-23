import Foundation
import OpenTodoModel

// The task field `estimate_minutes` from its synced registers (issue #68). Shared by the
// store's migration v21 (back-fill) and the sync engine's row materializer (`TaskField`), so
// both derive the same values.

extension SyncedRows {
    /// An `estimate_minutes` value: a whole number of minutes, or `null` for no estimate. A
    /// number outside ``TaskItem/estimateRange`` reads as no estimate, as a priority outside
    /// 1 to 4 reads as none: the task stays, and nothing is written back.
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that is not a whole number
    ///   or `null` (a string, a fraction, a boolean).
    package static func estimateMinutes(_ value: Data) throws -> Int? {
        do {
            return TaskItem.validEstimate(try JSONDecoder().decode(Int?.self, from: value))
        } catch {
            throw LocalStoreError.corruptValue("task.estimate_minutes")
        }
    }
}
