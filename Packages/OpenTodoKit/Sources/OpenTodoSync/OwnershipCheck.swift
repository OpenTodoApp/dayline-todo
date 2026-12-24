import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Asks the server what a sync run needs to know about the account's own shared projects
/// (issue #81): beforehand what would prove them after a restore (``ProjectAnchors``), and after
/// one whether a withheld project is still the account's own (``ProjectOwnership``).
///
/// It only reads. What it finds counts once the next answer names the same generation
/// (``ExchangeApplier``). A project with a definite answer is not asked for again until the
/// generation changes or the app starts again; one without an answer is, in the next run.
actor OwnershipCheck {
    private let store: any LocalStore
    private let source: any ProjectOwnershipSource
    private var generation: String?
    private var unproven: Set<String> = []
    private var unreadable: Set<ProjectID> = []

    init(store: any LocalStore, source: any ProjectOwnershipSource) {
        self.store = store
        self.source = source
    }

    /// The withheld projects the server proves to be the account's own now, `nil` for none.
    ///
    /// - Throws: `CancellationError`, `AppError.rateLimited`, or what the store throws. Without an
    ///   answer for any other reason the projects stay withheld and the run goes on.
    func proven() async throws -> ProvenProjects? {
        let open = try await store.read { tx -> (generation: String, projects: [String: RestoredProjects.Former])? in
            // Nothing of an account that encrypts is adopted: it was shared in clear text.
            guard try tx.syncMetadata(EncryptedRestoreReplay.encryptionMarkerKey) == nil,
                let generation = try tx.syncCheckpoint().generation
            else { return nil }
            let listed = try SyncMetadata.read(tx).sharedProjects ?? []
            return (generation, try RestoredProjects.read(tx).unproven(listed: listed))
        }
        guard let open else { return nil }
        startOver(for: open.generation)
        var proven = ProvenProjects(generation: open.generation, projects: [])
        for (project, former) in open.projects.sorted(by: { $0.key < $1.key }) where !unproven.contains(project) {
            do {
                if try await ProjectOwnership.isProven(ProjectID(project), former, source: source) {
                    proven.projects.insert(project)
                } else {
                    unproven.insert(project)
                }
            } catch let error as CancellationError {
                throw error
            } catch let error as AppError {
                if case .rateLimited = error { throw error }
                guard Self.isAnswer(error) else { break }
                unproven.insert(project)
            } catch let refusal as OpenTodoRefusal where refusal.statusCode != 401 {
                unproven.insert(project)
            } catch {
                break
            }
        }
        return proven.projects.isEmpty ? nil : proven
    }

    /// The anchors the store does not have yet, `nil` when none was read.
    func missingAnchors() async throws -> ProjectAnchors? {
        guard let missing = try await store.read({ try ProjectAnchors.missing(in: $0) }) else { return nil }
        startOver(for: missing.generation)
        var anchors = ProjectAnchors(generation: missing.generation)
        let projects = missing.projects.filter { !unreadable.contains($0) }.prefix(ProjectAnchors.projectsPerRun)
        for project in projects {
            do {
                anchors.operations[project.rawValue] = try await ProjectOwnership.creationOps(
                    of: project, source: source)
            } catch let error as AppError where !Self.isAnswer(error) {
                break
            } catch is AppError {
                unreadable.insert(project)
            } catch let refusal as OpenTodoRefusal where refusal.statusCode != 401 {
                unreadable.insert(project)
            } catch {
                break
            }
        }
        return anchors.operations.isEmpty ? nil : anchors
    }

    private func startOver(for generation: String) {
        guard self.generation != generation else { return }
        self.generation = generation
        unproven = []
        unreadable = []
    }

    /// `false` when the request may get another answer later.
    private static func isAnswer(_ error: AppError) -> Bool { !error.isTransient && !error.requiresSignIn }
}
