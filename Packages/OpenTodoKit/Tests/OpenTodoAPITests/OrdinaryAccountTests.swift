import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

@Suite("Ordinary accounts and remote encryption changes")
struct OrdinaryAccountTests {
    private let ordinary = #"{"user":{"id":"a"},"encryption":{"enabled":false}}"#
    private let encrypted = #"{"user":{"id":"a"},"encryption":{"enabled":true}}"#

    @Test("Never send private data with an enabled, unknown or mismatched profile")
    func blocked() async throws {
        for profile in [
            encrypted, #"{"user":{"id":"a"}}"#, #"{"user":{"id":"a"},"encryption":{"enabled":0}}"#,
            #"{"user":{"id":"b"},"encryption":{"enabled":false}}"#, #"{"encryption":{"enabled":false}}"#,
        ] {
            let wire = StubTransport(always: Reply.json(200, profile))
            let client = makeClient(wire).requiringOrdinaryAccount(userID: "a")
            let sync = SyncRequest(device: "test", cursor: 9, ops: [])
            #expect(await caught { _ = try await client.sync(sync) } != nil)
            for endpoint in [
                Endpoint(method: .get, path: "/api/v1/maps/search", query: [.init("q", "private")]) {
                    _ in true
                },
                Endpoint(method: .post, path: "/api/v1/quick-add/parse", body: Data("private".utf8)) { _ in true },
            ] {
                #expect(await caught { _ = try await client.send(endpoint) } != nil)
            }
            #expect(wire.requests.count == 3)
            #expect(wire.requests.allSatisfy { $0.url.path.hasSuffix("/me") && $0.body == nil && $0.url.query == nil })
        }
    }

    @Test("Check again before a retry when encryption was enabled in the meantime")
    func retry() async throws {
        let wire = StubTransport([
            Reply.json(200, ordinary), Reply.json(503, "{}"), Reply.json(200, encrypted),
        ])
        let client = makeClient(wire).requiringOrdinaryAccount(userID: "a")
        let sync = SyncRequest(device: "test", cursor: 1, ops: [])
        #expect(await caught { _ = try await client.sync(sync) } as? AppError == .expired)
        #expect(wire.requests.map { $0.url.lastPathComponent } == ["me", "sync", "me"])
        #expect(Set(wire.requests.compactMap { $0.headers["Authorization"] }).count == 1)
    }

    @Test("Ordinary queries go through after a positive profile check")
    func ordinarySearch() async throws {
        let wire = StubTransport([Reply.json(200, ordinary), Reply.json(200, "{}")])
        let client = makeClient(wire).requiringOrdinaryAccount(userID: "a")
        let probe = Endpoint(method: .get, path: "/api/v1/maps/search", query: [.init("q", "park")]) {
            _ in true
        }
        let result = try await client.send(probe)
        #expect(result)
        #expect(wire.requests.map { $0.url.lastPathComponent } == ["me", "search"])
    }
}
