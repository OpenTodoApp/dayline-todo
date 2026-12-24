import Foundation
import Observation
import OpenTodoCredentials

/// The saved lists of workspaces across servers (issue #58), kept on this device.
///
/// - The file holds opaque account and workspace IDs and the names the user gave the lists:
///   no server address, credential, workspace name or task.
/// - Only accounts of the last ``reconcile(accounts:)`` that are known to be unencrypted can
///   be a source. An account that has to sign in again keeps its sources.
/// - A list that lost its sources stays empty. It never becomes "all".
/// - A Default for New Tasks that is lost is not the same as Ask Every Time, see
///   ``lostCaptureDefault``.
@MainActor
@Observable
public final class ServerViewStore {
    /// While ``isAvailable`` is `false` this selects a list that does not exist, so it
    /// resolves to no workspace at all.
    public private(set) var views: WorkspaceViews
    /// `false` while the file cannot be read, is damaged or was written by a later build.
    /// Changes are ignored then and the file is left as it is; each one reads it again.
    public private(set) var isAvailable = false
    /// Whether the Default for New Tasks was dropped because its account or workspace is gone,
    /// and the user has not chosen again. ``WorkspaceViews/captureDefault`` is `nil` then, but
    /// not by choice: ask for the destination, also when only one is left.
    ///
    /// - It is stored in the same write as the default, says nothing about what was lost and
    ///   survives a relaunch. Only ``setCaptureDefault(_:)`` ends it, not an account that
    ///   comes back.
    /// - `false` says nothing while ``isAvailable`` is `false`: the default is not known then.
    public private(set) var lostCaptureDefault = false

    /// The accounts that may be a source. Empty until the first ``reconcile(accounts:)``.
    @ObservationIgnored private var allowed: Set<RouteOwner> = []
    @ObservationIgnored private var knowsAccounts = false
    /// A change that could not be written yet; the next call tries again.
    @ObservationIgnored private var needsSave = false
    /// `nil` keeps everything in memory.
    @ObservationIgnored private let file: ServerFavoritesFile?

    /// - Parameter fileURL: Where the lists are stored; `nil` keeps them in memory only.
    public init(fileURL: URL?) {
        file = fileURL.map { ServerFavoritesFile(fileURL: $0) }
        views = .unavailable
        load()
    }

    /// Removes the sources of every account that is gone, encrypted or not known to be
    /// unencrypted. The lists themselves stay, also without any source. A default in such an
    /// account is lost (``lostCaptureDefault``).
    ///
    /// - Parameter accounts: Every stored account, whatever its status. Never pass an empty
    ///   list because the account list could not be read: it means nobody is signed in.
    public func reconcile(accounts: [StoredAccount]) {
        let refused = Set(accounts.filter { $0.account.encryptionEnabled != false }.map(\.id))
        allowed = Set(accounts.map(\.id).filter { !refused.contains($0) }.map(RouteOwner.account))
        knowsAccounts = true
        forgetRefused()
    }

    /// Reads the file again when it could not be read before: Siri and the share sheet ask for the
    /// Default for New Tasks without the user changing anything here.
    public func reloadIfNeeded() {
        guard !isAvailable else { return }
        load()
        // The accounts may have been told while there was nothing to compare them with.
        if isAvailable, knowsAccounts { forgetRefused() }
    }

    private func forgetRefused() {
        change { views in
            var owners = Set(views.saved.flatMap(\.sources).map(\.owner))
            if let owner = views.captureDefault?.owner { owners.insert(owner) }
            for owner in owners.subtracting(allowed) { views.forget(owner) }
        }
    }

    /// Selects a list. A saved list that no longer exists changes nothing.
    public func select(_ selection: WorkspaceViews.Selection) {
        change { $0.select(selection) }
    }

    /// Adds a list, or replaces the one with `id`, and selects it. Sources that are not
    /// allowed are left out. Does nothing for a blank name, without any allowed source, or
    /// when the list with `id` was removed.
    public func save(id: UUID? = nil, name: String, sources: Set<WorkspaceRef>) {
        change { $0.save(id: id, name: name, sources: sources.filter { allowed.contains($0.owner) }) }
    }

    /// Removes a list. If it was selected, everything is shown.
    public func remove(_ id: UUID) {
        change { $0.remove(id) }
    }

    /// The user's own choice, `nil` for Ask Every Time. Either one ends ``lostCaptureDefault``.
    /// A source that is not allowed changes nothing.
    ///
    /// A preference only. The caller must still resolve it against the visible, writable sources.
    public func setCaptureDefault(_ source: WorkspaceRef?) {
        guard source.map({ allowed.contains($0.owner) }) ?? true else { return }
        change(isDefaultChosen: true) { $0.captureDefault = source }
    }

    /// Drops the default if it is exactly `source`, which counts as lost
    /// (``lostCaptureDefault``). The saved lists keep the source and show it as missing.
    ///
    /// The store has no list of workspaces, so only the caller can know this. A workspace that
    /// is just not listed, not synced yet or can't be read is not removed: the default stays
    /// then, and finds its workspace again.
    public func workspaceWasRemoved(_ source: WorkspaceRef) {
        change { views in
            if views.captureDefault == source { views.captureDefault = nil }
        }
    }

    // MARK: Storage

    private struct Stored: Codable {
        static let currentVersion = 1

        var version = Self.currentVersion
        var views: WorkspaceViews
        /// Only written while it is `true`. Files of earlier builds don't have it.
        var lostCaptureDefault: Bool?
    }

    private struct Unreadable: Error {}

    /// - Parameter isDefaultChosen: Whether the user chooses the default with this change. Any
    ///   other change that drops the default loses it, and none ends an earlier loss.
    private func change(isDefaultChosen: Bool = false, _ apply: (inout WorkspaceViews) -> Void) {
        if !isAvailable { load() }
        guard isAvailable else { return }
        var next = views
        apply(&next)
        // Several servers have no current workspace: a removed selection means all.
        if next.selection == .current { next.select(.all) }
        let isDropped = views.captureDefault != nil && next.captureDefault == nil
        let isLost = !isDefaultChosen && (lostCaptureDefault || isDropped)
        if next != views || isLost != lostCaptureDefault {
            views = next
            lostCaptureDefault = isLost
            needsSave = true
        }
        guard needsSave else { return }
        do {
            try file?.save(JSONEncoder().encode(Stored(views: next, lostCaptureDefault: isLost ? true : nil)))
            needsSave = false
        } catch {
            // Kept in memory; the next call writes it.
        }
    }

    private func load() {
        do {
            if let data = try file?.load() {
                let stored = try JSONDecoder().decode(Stored.self, from: data)
                guard stored.version == Stored.currentVersion,
                    stored.views.selection != .current,
                    Set(stored.views.saved.map(\.id)).count == stored.views.saved.count
                else { throw Unreadable() }
                views = stored.views
                lostCaptureDefault = stored.lostCaptureDefault ?? false
            } else {
                var fresh = WorkspaceViews()
                fresh.select(.all)
                views = fresh
            }
            isAvailable = true
        } catch {
            // `views` stays closed and the file is not touched.
        }
    }
}
