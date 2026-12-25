import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// Links to other apps in one window (issue #120, docs/app-links.md): which of them show as
/// links, what happens when one is opened, and the list in Settings.
///
/// ``settings`` is for showing. Whether a link really opens is decided on the stored value at
/// that moment (``Repository/currentAppLinks()``), so an app taken off the list elsewhere
/// cannot be opened from a screen that has not caught up.
@Observable
@MainActor
public final class AppLinksModel {
    /// What to do with a link someone activated.
    public enum Activation: Hashable, Sendable {
        /// Hand the address to the system.
        case open(AppLink)
        /// Show the full address and ask first.
        case ask(Question)
        /// The list does not allow it (any more), or cannot be read.
        case refused
    }

    /// The confirmation before a link opens.
    public struct Question: Hashable, Identifiable, Sendable {
        public let link: AppLink
        /// The list entry that allows the link, and that "Don't ask again" is for.
        public let entry: AppLinkEntry

        public var id: Self { self }
    }

    /// Why the last change in Settings did not happen.
    public enum Problem: Hashable, Sendable {
        case entry(AppLinkEntryProblem)
        /// The change could not be stored on this device.
        case notSaved
    }

    /// Nothing is allowed until the account's list has been read.
    public private(set) var settings = AppLinkSettings.none
    /// Stays until the next change or ``clearProblem()``.
    public private(set) var problem: Problem?

    @ObservationIgnored private let repository: any Repository
    /// Changes made in Settings that are still being stored.
    @ObservationIgnored private var changesInFlight = 0
    /// Counts up when such a change starts and when it ends. A reading of the list that saw
    /// another count may be older than what ``settings`` shows.
    @ObservationIgnored private var changeGeneration = 0

    public init(repository: any Repository) {
        self.repository = repository
    }

    /// Follows the list and this device's choices until the calling task is cancelled. A
    /// choice about an app that another device took off the list is forgotten, so the app is
    /// asked about again should it come back.
    ///
    /// A value arrives a moment after it was read, so one read before a change made here can
    /// arrive after it. A value therefore only says that there is something to read
    /// (``currentSettings(ifUnreadable:)``).
    public func run() async {
        // A page opened again starts without the message of the last time.
        problem = nil
        for await value in repository.appLinks() {
            _ = await currentSettings(ifUnreadable: value)
            if value.hasOutdatedChoices { try? await repository.changeAppLinks(.forgetRemoved) }
        }
    }

    // MARK: Opening

    /// Decides about a link someone activated.
    public func activate(_ link: AppLink) async -> Activation {
        switch await currentSettings().decision(for: link) {
        case .refused: .refused
        case let .ask(entry): .ask(Question(link: link, entry: entry))
        case .open: .open(link)
        }
    }

    /// Decides again once the person has chosen Open, and remembers "Don't ask again".
    /// - Returns: ``Activation/open(_:)`` or ``Activation/refused``.
    public func confirm(_ question: Question, stopsAsking: Bool) async -> Activation {
        guard await currentSettings().allows(question.link) else { return .refused }
        if stopsAsking {
            // The person wants the link open now. If the choice cannot be stored, Dayline
            // asks again the next time.
            try? await repository.changeAppLinks(.stopAsking(question.entry))
            // A sync can remove the app during the write, even if storing the choice failed.
            guard await currentSettings().allows(question.link) else { return .refused }
        }
        return .open(question.link)
    }

    /// Reads what is stored now and shows it. While a change made in Settings is being stored,
    /// the screen keeps showing that change; a reading that overlaps one may miss it and is
    /// not shown. The change reads again when it ends.
    /// - Returns: What is stored, shown or not; `fallback` when it cannot be read.
    private func currentSettings(ifUnreadable fallback: AppLinkSettings = .none) async -> AppLinkSettings {
        let generation = changeGeneration
        let current = (try? await repository.currentAppLinks()) ?? fallback
        if changesInFlight == 0, generation == changeGeneration, current != settings { settings = current }
        return current
    }

    // MARK: Settings

    /// Adds what was typed to the account's list.
    /// - Returns: `true` when it is on the list now; otherwise ``problem`` says why not.
    @discardableResult
    public func add(_ typed: String) async -> Bool {
        switch settings.entry(adding: typed) {
        case let .failure(reason):
            problem = .entry(reason)
            return false
        case let .success(entry):
            return await change(.allow(entry))
        }
    }

    /// Takes an app off the account's list. Its links are text again on every device.
    @discardableResult
    public func remove(_ entry: AppLinkEntry) async -> Bool {
        await change(.remove(entry))
    }

    /// Whether links of `entry` open only after a confirmation on this device.
    @discardableResult
    public func setAsksBeforeOpening(_ asks: Bool, for entry: AppLinkEntry) async -> Bool {
        await change(asks ? .askAgain(entry) : .stopAsking(entry))
    }

    public func clearProblem() { problem = nil }

    /// Shows the change at once and stores it. Then the screen shows what is stored: without
    /// the change when it could not be stored, and with what another device changed meanwhile.
    private func change(_ change: AppLinkChange) async -> Bool {
        problem = nil
        settings = settings.applying(change)
        changesInFlight += 1
        changeGeneration += 1
        var failure: (any Error)?
        do { try await repository.changeAppLinks(change) } catch { failure = error }
        changesInFlight -= 1
        changeGeneration += 1
        _ = await currentSettings(ifUnreadable: failure == nil ? settings : .none)
        guard let failure else { return true }
        problem = (failure as? AppLinkEntryProblem).map(Problem.entry) ?? .notSaved
        return false
    }
}
