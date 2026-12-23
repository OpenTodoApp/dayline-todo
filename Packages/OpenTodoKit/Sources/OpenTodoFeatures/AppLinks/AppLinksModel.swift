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

    public init(repository: any Repository) {
        self.repository = repository
    }

    /// Follows the list and this device's choices until the calling task is cancelled. A
    /// choice about an app that another device took off the list is forgotten, so the app is
    /// asked about again should it come back.
    public func run() async {
        // A page opened again starts without the message of the last time.
        problem = nil
        for await value in repository.appLinks() {
            settings = value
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

    private func currentSettings() async -> AppLinkSettings {
        let current = (try? await repository.currentAppLinks()) ?? AppLinkSettings.none
        if current != settings { settings = current }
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

    /// Shows the change at once and stores it. When it cannot be stored, the screen goes back
    /// to what is stored.
    private func change(_ change: AppLinkChange) async -> Bool {
        problem = nil
        settings = settings.applying(change)
        do {
            try await repository.changeAppLinks(change)
            return true
        } catch {
            _ = await currentSettings()
            problem = (error as? AppLinkEntryProblem).map(Problem.entry) ?? .notSaved
            return false
        }
    }
}
