import Foundation

/// How large one synced value may be (audit 7): "64 KB per value counted as the JSON value's
/// UTF-8 bytes (256 KB for a document field such as `task.notes_doc`)" (upstream docs/sync.md
/// v1.15.0, "Limits"). A larger value never reaches the server: `OutboxBatchPlanner.wireOp`
/// leaves its op out, the op fails as unsendable, and the rest of the task syncs without it.
/// So whatever writes a task's text checks it here first.
///
/// A text is measured as the client sends it: as a JSON string, encoded by `JSONEncoder` with
/// sorted keys and slashes left unescaped, as OpenTodoSync's `JSONCoding.encode` writes every op
/// value and the API client writes the request body. The string's two quotes count; `"` and `\`
/// take two bytes, a line break two (`\n`), another control character six (`\u0001`), a
/// character outside ASCII its UTF-8 bytes, and `/` one.
public enum SyncValueSize {
    /// The most bytes one value may take: 65,536.
    public static let maximumBytes = 64 * 1_024
    /// The most bytes a document field (`notes_doc`) may take: 262,144.
    public static let maximumDocumentBytes = 256 * 1_024
    /// The most bytes a text may take, encoded, so that it still fits into ``maximumBytes`` once
    /// an encrypted account has encrypted it: 49,111. Text shared to such an account is checked
    /// with it before it is sealed for the app (OpenTodoExtensionBridge's `SealedShare`).
    ///
    /// The encrypted value is a prefix of 7 bytes and the unpadded base64url of the text's UTF-8
    /// bytes with at most 36 more (nonce, tag and, in the second format, a time stamp). Of
    /// ``maximumBytes`` with its two quotes that leaves 49,109 bytes of text, and the two quotes
    /// counted here. A text with many quotes or line breaks reaches this limit a little early:
    /// they count twice here, but once when they are encrypted.
    public static let maximumBytesBeforeEncryption = 49_111

    /// `text` as JSON, as an op value carries it.
    public static func encoded(_ text: String) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // A string always encodes; the fallback is never used.
        return (try? encoder.encode(text)) ?? Data(text.utf8)
    }

    /// The bytes `text` takes as an op value, its quotes and escapes included.
    public static func encodedBytes(of text: String) -> Int {
        encoded(text).count
    }

    /// `true` when `text` fits into one value of at most `maximumBytes` encoded bytes.
    public static func fits(_ text: String, maximumBytes: Int = maximumBytes) -> Bool {
        // Encoding never makes a text shorter, and grows a UTF-8 byte to six at most (`\u001F`):
        // only a text between the two bounds is encoded to find out.
        let bytes = text.utf8.count
        if bytes + 2 > maximumBytes { return false }
        if 6 * bytes + 2 <= maximumBytes { return true }
        return encodedBytes(of: text) <= maximumBytes
    }

    /// The longest beginning of `text` that fits into `maximumBytes` encoded bytes, of whole
    /// characters (an emoji or a letter with its accents is never split); `text` itself when it
    /// fits.
    public static func longestFittingPrefix(of text: String, maximumBytes: Int = maximumBytes) -> String {
        guard !fits(text, maximumBytes: maximumBytes) else { return text }
        // The ends of the beginnings that may fit: encoded, a beginning takes at least its
        // UTF-8 bytes and the two quotes.
        var ends = [text.startIndex]
        var bytes = 2
        for index in text.indices {
            bytes += text[index].utf8.count
            if bytes > maximumBytes { break }
            ends.append(text.index(after: index))
        }
        // A longer beginning never takes fewer bytes: the longest that fits, by halving.
        var low = 0
        var high = ends.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(String(text[..<ends[middle]]), maximumBytes: maximumBytes) {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return String(text[..<ends[low]])
    }
}

/// A text field of a task that is sent as one value of at most ``SyncValueSize/maximumBytes``.
public enum TaskTextField: String, CaseIterable, Hashable, Sendable {
    case title
    /// The notes, sent as `description`.
    case notes

    /// The fields among `title` and `notes` that are too long to sync, title first. Each is
    /// measured exactly as given; no notes are sent as an empty text.
    /// - Parameter maximumBytes: the most one value may take:
    ///   ``SyncValueSize/maximumBytesBeforeEncryption`` for an encrypted account.
    public static func tooLongToSync(
        title: String, notes: String?, maximumBytes: Int = SyncValueSize.maximumBytes
    ) -> [TaskTextField] {
        var fields: [TaskTextField] = []
        if !SyncValueSize.fits(title, maximumBytes: maximumBytes) { fields.append(.title) }
        if let notes, !SyncValueSize.fits(notes, maximumBytes: maximumBytes) { fields.append(.notes) }
        return fields
    }
}

extension TaskDraft {
    /// The fields too long to sync, title first, measured as a task created from this draft
    /// sends them (``TaskItem/init(draft:id:createdAt:)``): the title trimmed, the notes as
    /// they are. Empty when the task can be sent whole.
    public var fieldsTooLongToSync: [TaskTextField] {
        fieldsTooLongToSync(maximumBytes: SyncValueSize.maximumBytes)
    }

    /// ``fieldsTooLongToSync`` where one value may take at most `maximumBytes`.
    public func fieldsTooLongToSync(maximumBytes: Int) -> [TaskTextField] {
        TaskTextField.tooLongToSync(title: trimmedTitle, notes: notes, maximumBytes: maximumBytes)
    }
}

extension TaskItem {
    /// The fields too long to sync, title first, as the task's `title` and `description`
    /// ops carry them. Empty when the task can be sent whole.
    public var fieldsTooLongToSync: [TaskTextField] {
        TaskTextField.tooLongToSync(title: title, notes: notes)
    }
}
