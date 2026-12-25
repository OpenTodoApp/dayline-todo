import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoSync

/// Issue #81: what everything that writes from memory reads before it does. Synthetic data only.
@Suite("Restore protection: which items are out of reach")
struct RestoreProtectionTests {
    private static let reno = EntityRef(kind: .project, id: "reno")
    private static let content: Set<EntityRef> = [
        .task("paint"), .section("walls"), EntityRef(kind: "note", id: "colours"), .comment("c1"),
    ]

    private func write(_ access: RestoreAccessGuard, in tx: any LocalStoreTransaction) throws {
        try access.write(replacing: RestoreAccessGuard.read(tx), in: tx)
    }

    @Test("A guarded project counts with everything known of it, and nothing else")
    func guardedProject() async throws {
        let store = InMemoryLocalStore(deviceID: "device")
        try await store.write { tx in
            #expect(try RestoreProtection.protectedEntities(in: tx).isEmpty)
            var access = RestoreAccessGuard()
            access.withhold("reno", contents: Self.content.union([Self.reno]))
            try write(access, in: tx)
            #expect(try RestoreProtection.protectedEntities(in: tx) == Self.content.union([Self.reno]))
        }
    }

    @Test("A project of others lost in a restore counts from the answer that takes it away")
    func lostProject() async throws {
        let store = InMemoryLocalStore(deviceID: "device")
        try await store.write { tx in
            var access = RestoreAccessGuard()
            access.restart()
            access.judge(listed: ["garden"], left: ["reno"])
            access.remember(Self.content, of: "reno")
            access.remember([.task("plant")], of: "garden")
            try write(access, in: tx)
            #expect(try RestoreProtection.protectedEntities(in: tx) == Self.content.union([Self.reno]))
        }
    }

    @Test("Once it is listed or back, its items count no more, except those another one names")
    func releasedProject() async throws {
        let store = InMemoryLocalStore(deviceID: "device")
        try await store.write { tx in
            var access = RestoreAccessGuard()
            access.withhold("reno", contents: Self.content)
            access.withhold("den", contents: [.task("paint"), .task("lamp")])
            access.release("reno")
            try write(access, in: tx)
            #expect(
                try RestoreProtection.protectedEntities(in: tx)
                    == [EntityRef(kind: .project, id: "den"), .task("paint"), .task("lamp")])
            access.judge(listed: ["den"], left: [])
            try write(access, in: tx)
            #expect(try RestoreProtection.protectedEntities(in: tx).isEmpty)
        }
    }

    /// Keeps the account's own `reno` aside, with a section, a task and a comment on it.
    private func keepAside(in tx: any LocalStoreTransaction) throws {
        func register(_ entity: EntityRef, _ field: String, _ value: String) throws {
            try tx.writeFieldRegister(
                FieldRegister(entity: entity, field: field, value: JSONCoding.encode(value), ts: 1, device: "other"))
        }
        try register(Self.reno, "name", "Renovation")
        try register(.section("walls"), "project_id", "reno")
        try register(.task("paint"), "project_id", "reno")
        try register(.comment("c1"), "task_id", "paint")
        try register(.task("milk"), "title", "Milk")

        var restored = RestoredProjects()
        let owner = ProjectMembership(projectID: "reno", role: .owner, ownerID: "u-me", members: [])
        let decision = restored.restart(
            known: ["reno"], directory: [owner], anchors: nil, account: "u-me", memberships: [])
        #expect(decision.withhold == ["reno"])
        let kept = try WithheldProjects.keepAside(
            "reno", departed: [], placements: [:], at: Date(timeIntervalSince1970: 0), in: tx)
        restored.didKeepAside("reno", part: kept.part, changes: kept.changes)
        try restored.write(replacing: RestoredProjects.read(tx), in: tx)
        var access = RestoreAccessGuard()
        access.withhold("reno", contents: kept.entities)
        try write(access, in: tx)
    }

    private static let kept: Set<EntityRef> = [reno, .section("walls"), .task("paint"), .comment("c1")]

    @Test("Listed under another owner, it stays out of reach for a change from before, and only for that")
    func olderChange() async throws {
        let store = InMemoryLocalStore(deviceID: "device")
        try await store.write { tx in
            let before = try RestoreProtection.mark(in: tx)
            try keepAside(in: tx)
            let aside = try RestoreProtection.mark(in: tx)
            #expect(try RestoreProtection.protectedEntities(in: tx) == Self.kept)
            #expect(try RestoreProtection.protectedEntities(since: before, in: tx) == Self.kept)

            var access = try RestoreAccessGuard.read(tx)
            access.judge(listed: ["reno"], left: [])
            try write(access, in: tx)
            #expect(try RestoreProtection.protectedEntities(in: tx).isEmpty)
            #expect(try RestoreProtection.protectedEntities(since: before, in: tx) == Self.kept)
            #expect(try RestoreProtection.protectedEntities(since: RestoreProtection.Mark(), in: tx) == Self.kept)
            #expect(try RestoreProtection.protectedEntities(since: aside, in: tx).isEmpty)
            #expect(try RestoreProtection.protectedEntities(since: RestoreProtection.mark(in: tx), in: tx).isEmpty)

            // Another restore: what the ID stands for has to be found out again.
            var checkpoint = try tx.syncCheckpoint()
            checkpoint.generation = "generation-3"
            try tx.setSyncCheckpoint(checkpoint)
            #expect(try RestoreProtection.protectedEntities(since: aside, in: tx) == Self.kept)
        }
    }

    /// A widget is set to a project outside the store (issue #128): what it kept has to stop meaning the
    /// ID whenever a change from before would.
    @Test("What tells two projects of one ID apart changes with their owner, and only for that project")
    func namesakes() async throws {
        let store = InMemoryLocalStore(deviceID: "device")
        try await store.write { tx in
            #expect(RestoreProtection.Mark().namesake(of: "reno") == nil)
            #expect(try RestoreProtection.mark(in: tx).namesake(of: "reno") == nil)
            try keepAside(in: tx)
            let other = try #require(try RestoreProtection.mark(in: tx).namesake(of: "reno"))
            #expect(!other.contains("reno"))
            #expect(try RestoreProtection.mark(in: tx).namesake(of: "garden") == nil)
            #expect(try RestoreProtection.mark(in: tx).namesake(of: "reno") == other, "The same until the next restore")

            var checkpoint = try tx.syncCheckpoint()
            checkpoint.generation = "generation-3"
            try tx.setSyncCheckpoint(checkpoint)
            let next = try RestoreProtection.mark(in: tx).namesake(of: "reno")
            #expect(next != nil)
            #expect(next != other)
        }
    }

    @Test("When it cannot be read what was kept aside, an older change is stopped")
    func unreadablePart() async throws {
        let store = InMemoryLocalStore(deviceID: "device")
        try await store.write { tx in
            let before = try RestoreProtection.mark(in: tx)
            try keepAside(in: tx)
            let key = try #require(RestoredProjects.read(tx).withheld["reno"]?.parts.first)
            try tx.setSyncMetadata(Data("{}".utf8), for: key)
            // The guard still has the IDs.
            #expect(try RestoreProtection.protectedEntities(since: before, in: tx) == Self.kept)
            try write(RestoreAccessGuard(), in: tx)
            #expect(throws: LocalStoreError.corruptValue("sync_meta.\(key)")) {
                try RestoreProtection.protectedEntities(since: before, in: tx)
            }
            #expect(try RestoreProtection.protectedEntities(since: RestoreProtection.mark(in: tx), in: tx).isEmpty)
        }
    }

    @Test("A project counts as undecided until the restored server lists the memberships")
    func undecided() async throws {
        let store = InMemoryLocalStore(deviceID: "device")
        try await store.write { tx in
            var restored = RestoredProjects()
            _ = restored.restart(known: ["reno"], directory: [], anchors: nil, account: "u-me", memberships: nil)
            try restored.write(replacing: RestoredProjects(), in: tx)
            #expect(try RestoreProtection.undecidedProjects(in: tx) == [Self.reno])
            #expect(try RestoreProtection.protectedEntities(in: tx).isEmpty)
        }
    }
}
