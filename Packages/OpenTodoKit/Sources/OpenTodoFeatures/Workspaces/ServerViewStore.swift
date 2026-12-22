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
@MainActor
@Observable
public final class ServerViewStore {
    /// While ``isAvailable`` is `false` this selects a list that does not exist, so it
    /// resolves to no workspace at all.
    public private(set) var views: WorkspaceViews
    /// `false` while the file cannot be read, is damaged or was written by a later build.
    /// Changes are ignored then and the file is left as it is; each one reads it again.
    public private(set) var isAvailable = false

    /// The accounts that may be a source. Empty until the first ``reconcile(accounts:)``.
    @ObservationIgnored private var allowed: Set<RouteOwner> = []
    /// A change that could not be written yet; the next call tries again.
    @ObservationIgnored private var needsSave = false
    /// `nil` keeps everything in memory.
    @ObservationIgnored private let file: ServerFavoritesFile?

    /// - Parameter fileURL: Where the lists are stored; `nil` keeps them in memory only.
    public init(fileURL: URL?) {
        file = fileURL.map { ServerFavoritesFile(fileURL: $0) }
        views = Self.closed
        load()
    }

    /// Removes the sources of every account that is gone, encrypted or not known to be
    /// unencrypted. The lists themselves stay, also without any source.
    ///
    /// - Parameter accounts: Every stored account, whatever its status. Never pass an empty
    ///   list because the account list could not be read: it means nobody is signed in.
    public func reconcile(accounts: [StoredAccount]) {
        let refused = Set(accounts.filter { $0.account.encryptionEnabled != false }.map(\.id))
        allowed = Set(accounts.map(\.id).filter { !refused.contains($0) }.map(RouteOwner.account))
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

    // MARK: Storage

    private struct Stored: Codable {
        static let currentVersion = 1

        var version = Self.currentVersion
        var views: WorkspaceViews
    }

    private struct Unreadable: Error {}

    /// Selects a list that is not there, which `WorkspaceViews` resolves to nothing.
    private static var closed: WorkspaceViews {
        let json = #"{"saved":[],"selection":{"saved":{"_0":"00000000-0000-0000-0000-000000000000"}}}"#
        return (try? JSONDecoder().decode(WorkspaceViews.self, from: Data(json.utf8))) ?? WorkspaceViews()
    }

    private func change(_ apply: (inout WorkspaceViews) -> Void) {
        if !isAvailable { load() }
        guard isAvailable else { return }
        var next = views
        apply(&next)
        // Several servers have no current workspace: a removed selection means all.
        if next.selection == .current { next.select(.all) }
        if next != views {
            views = next
            needsSave = true
        }
        guard needsSave else { return }
        do {
            try file?.save(JSONEncoder().encode(Stored(views: next)))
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
                    Set(stored.views.saved.map(\.id)).count == stored.views.saved.count
                else { throw Unreadable() }
                views = stored.views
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
