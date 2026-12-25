import Foundation
import OpenTodoAPI
import OpenTodoModel

/// A parser that answers in two steps (issue #427): what the device reads at once, and
/// what the server adds when it answers in time. ``QuickAddModel`` shows the first step
/// while the second is on its way, so recognition never waits for the network.
public protocol QuickAddStagedParsing: QuickAddDeviceReading {
    /// Whether ``refined(_:preview:)`` asks the server now. `false` while the user has recognition on this device
    /// only.
    var asksServer: Bool { get }
    /// What is recognised once the server was asked: its answer, with `preview` for the
    /// words it did not read. `preview` itself when the server is not asked.
    /// - Throws: When the server did not answer (offline, refused, too slow); `preview` then stands.
    func refined(_ line: String, preview: QuickAddParseResult?) async throws -> QuickAddParseResult?
}

/// Quick Add's parser on an account with the parse route (issue #427): the on-device
/// parser first, the server within a time limit.
///
/// - **Preview:** ``LocalQuickAddParser`` reads the line on the device.
/// - **Server:** the route is asked with its own timeout (``timeout``, 3 s by default,
///   instead of the transport's 30 s). Its answer wins for every word it read; the
///   preview fills in the words it left alone (``QuickAddParseMapping/result(for:line:adding:)``).
/// - **Any failure** (offline, Access, sign-in, rate limit, a malformed answer, the
///   timeout) keeps the preview: the line is never left unrecognised because the server
///   could not be asked.
/// - **On this device only** (``QuickAddRecognitionMode/onDevice``): the server is not asked.
public struct LocalFirstQuickAddParser: QuickAddStagedParsing {
    private let local: any QuickAddParsing
    private let server: ServerQuickAddParser
    private let timeout: Duration
    private let mode: @Sendable () -> QuickAddRecognitionMode

    public init(
        local: any QuickAddParsing, server: ServerQuickAddParser, timeout: Duration = .seconds(3),
        mode: @escaping @Sendable () -> QuickAddRecognitionMode = { .defaultValue }
    ) {
        self.local = local
        self.server = server
        self.timeout = timeout
        self.mode = mode
    }

    public var asksServer: Bool { mode() == .automatic }

    public func preview(_ line: String) async -> QuickAddParseResult? {
        try? await local.parse(line)
    }

    public func refined(_ line: String, preview: QuickAddParseResult?) async throws -> QuickAddParseResult? {
        guard mode() == .automatic else { return preview }
        let server = server
        let timeout = timeout
        let answer = try await withThrowingTaskGroup(of: QuickAddParseAnswer?.self) { group in
            group.addTask { try await server.answer(for: line) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw AppError.timeout(cfRay: nil)
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
        // A line the route is not asked about (blank, too long) is the device's alone.
        guard mode() == .automatic, let answer else { return preview }
        return QuickAddParseMapping.result(for: answer, line: line, adding: preview)
    }

    /// Both steps in one: the server's reading when it answers, else the device's.
    public func parse(_ line: String) async throws -> QuickAddParseResult? {
        try Task.checkCancellation()
        let preview = await preview(line)
        do {
            return try await refined(line, preview: preview)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return preview
        }
    }
}

/// Where Quick Add's words are recognised (issue #427), a device-wide choice.
public enum QuickAddRecognitionMode: String, Hashable, Sendable, CaseIterable {
    /// The server when it answers within the time limit, the device otherwise.
    case automatic
    /// Never the server: the line is read on the device and not sent anywhere.
    case onDevice

    public static let key = "quickAdd.recognitionMode"
    public static let defaultValue = QuickAddRecognitionMode.onDevice

    public static func current(in defaults: UserDefaults = .standard) -> QuickAddRecognitionMode {
        defaults.string(forKey: key).flatMap(QuickAddRecognitionMode.init(rawValue:)) ?? defaultValue
    }
}
