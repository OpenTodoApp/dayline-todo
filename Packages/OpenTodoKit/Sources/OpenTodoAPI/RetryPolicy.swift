import Foundation
import OpenTodoModel

/// When and how long to wait before retrying a failed request. Pure values: the jitter
/// is passed in, so every decision is reproducible in tests.
///
/// Rules (server-contract.md, "Retry rules" and section 7):
/// - Only requests that are safe to repeat are retried: idempotent methods (`GET`, `HEAD`,
///   `PUT`, `DELETE`), or a `POST` that carries an `Idempotency-Key`
///   (``RetryPolicy/isSafeToRetry(method:hasIdempotencyKey:)``) or is a sync without ops.
///   `PATCH` and a sync with ops are never replayed automatically
///   (``OpenTodoClient/sync(_:)``).
/// - Retried: `tunnelUnavailable`, `timeout`, `server` (5xx) and `rateLimited`. Everything
///   else needs a user action or a different request, and `offline` waits for the network
///   path instead of a timer (the caller's job; the sync engine gives a dropped connection
///   the backoff of a `timeout`, ``DroppedConnection``).
/// - `rateLimited` with a `Retry-After` waits exactly that long, if it is at most
///   ``maximumRetryAfter``; a longer wait is handed back to the caller as the error.
/// - Otherwise exponential backoff: `baseDelay × 2^(attempt − 1)`, capped at `maximumDelay`,
///   with "equal jitter" (half fixed, half random) so clients do not retry in lockstep.
///   Defaults follow the official apps: 1 s doubling to 30 s [SYNC "Exchange"].
public struct RetryPolicy: Sendable, Hashable {
    /// Total attempts including the first one. `1` disables retries.
    public var maximumAttempts: Int
    public var baseDelay: TimeInterval
    public var maximumDelay: TimeInterval
    /// The longest `Retry-After` the client waits for inside one call.
    public var maximumRetryAfter: TimeInterval

    public init(
        maximumAttempts: Int = 3, baseDelay: TimeInterval = 1, maximumDelay: TimeInterval = 30,
        maximumRetryAfter: TimeInterval = 60
    ) {
        self.maximumAttempts = max(1, maximumAttempts)
        self.baseDelay = max(0, baseDelay)
        self.maximumDelay = max(0, maximumDelay)
        self.maximumRetryAfter = max(0, maximumRetryAfter)
    }

    public static let `default` = RetryPolicy()
    /// One attempt, no retries.
    public static let never = RetryPolicy(maximumAttempts: 1)

    /// `true` when repeating the request cannot apply a change twice.
    public static func isSafeToRetry(method: HTTPMethod, hasIdempotencyKey: Bool) -> Bool {
        method.isIdempotent || (method == .post && hasIdempotencyKey)
    }

    /// The backoff before attempt `attempt + 1`, after `attempt` failed attempts.
    /// - Parameter jitter: a random value in `0...1` (clamped).
    public func backoff(afterAttempt attempt: Int, jitter: Double) -> TimeInterval {
        let exponent = Double(max(0, attempt - 1))
        let full = min(maximumDelay, baseDelay * pow(2, min(exponent, 30)))
        let random = min(1, max(0, jitter))
        return full / 2 + full / 2 * random
    }

    /// The delay before the next attempt, or `nil` when the error must be returned now.
    /// - Parameters:
    ///   - error: the classified failure of attempt `attempt`.
    ///   - attempt: the attempt that just failed, starting at 1.
    ///   - safeToRetry: from ``isSafeToRetry(method:hasIdempotencyKey:)`` (or the endpoint).
    ///   - jitter: a random value in `0...1`.
    public func delay(after error: AppError, attempt: Int, safeToRetry: Bool, jitter: Double) -> TimeInterval? {
        guard safeToRetry, attempt < maximumAttempts else { return nil }
        switch error {
        case let .rateLimited(retryAfter):
            guard let retryAfter else { return backoff(afterAttempt: attempt, jitter: jitter) }
            return retryAfter <= maximumRetryAfter ? retryAfter : nil
        case .tunnelUnavailable, .timeout, .server:
            return backoff(afterAttempt: attempt, jitter: jitter)
        case .offline, .certificate, .accessGate, .accessExpired, .accessDenied, .challenge, .unauthorized, .expired,
            .insufficientScope, .contract:
            return nil
        }
    }
}

/// The `Retry-After` header: delay-seconds or an HTTP date (RFC 9110, section 10.2.3).
public enum RetryAfter {
    /// The delay in seconds (never negative), or `nil` when the value is missing or invalid.
    public static func parse(_ value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if value.allSatisfy(\.isASCIIDigit) {
            return Double(value)
        }
        guard let date = parseIMFFixdate(value) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }

    /// `Sun, 06 Nov 1994 08:49:37 GMT`, the only date format servers may send.
    static func parseIMFFixdate(_ value: String) -> Date? {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let parts = value.split(separator: " ")
        guard parts.count == 6, parts[0].hasSuffix(","), parts[5] == "GMT",
            let day = Int(parts[1]), let monthIndex = months.firstIndex(of: parts[2].lowercased()),
            let year = Int(parts[3])
        else { return nil }
        let time = parts[4].split(separator: ":")
        guard time.count == 3, let hour = Int(time[0]), let minute = Int(time[1]), let second = Int(time[2]),
            (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second)
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let components = DateComponents(
            year: year, month: monthIndex + 1, day: day, hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: components),
            calendar.component(.day, from: date) == day
        else { return nil }
        return date
    }
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
