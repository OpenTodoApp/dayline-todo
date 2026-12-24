import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

/// The two routes that prove who owns a project (issue #81), in the shape of upstream
/// docs/api.md v1.18.0. Synthetic data only.
@Suite("GET /api/v1/projects/{id}/members and /history")
struct ProjectOwnershipTests {
    private static let personal = """
        {"projectId":"p1","role":"owner","ownerId":"u-me","members":[
          {"userId":"u-me","name":"Robin","email":"robin@example.test","role":"owner","via":[]}]}
        """

    @Test("A project that is not shared names the account as owner and only member")
    func members() async throws {
        let transport = StubTransport([Reply.json(200, Self.personal)])
        let answer = try await makeClient(transport).members(of: "p/1")
        #expect(
            answer
                == ProjectMembersAnswer(
                    projectId: "p1", role: "owner", ownerId: "u-me", members: [.init(userId: "u-me", role: "owner")]))
        let request = try #require(transport.requests.first)
        #expect(request.method == .get && request.body == nil)
        #expect(Origin(request.url) == testServer.origin)
        #expect(request.url.absoluteString.hasSuffix("/api/v1/projects/p%2F1/members"))
    }

    @Test("Groups with access are noticed; none and an empty list are the same")
    func grants() async throws {
        for (grants, expected) in [("[]", false), ("null", false), (#"[{"groupId":"g","role":"viewer"}]"#, true)] {
            let body = Self.personal.replacingOccurrences(of: #""members""#, with: #""grants":\#(grants),"members""#)
            let answer = try await makeClient(StubTransport([Reply.json(200, body)])).members(of: "p1")
            #expect(answer.hasGrants == expected)
        }
    }

    @Test(
        "An answer that leaves out who has access is no answer", arguments: ["projectId", "role", "ownerId", "members"])
    func incomplete(key: String) async {
        let body = Self.personal.replacingOccurrences(of: "\"\(key)\":", with: "\"x\":")
        let client = makeClient(StubTransport([Reply.json(200, body)]))
        let error = await caught { _ = try await client.members(of: "p1") }
        #expect(error as? AppError == .contract())
    }

    @Test("A project the account cannot see stays a refusal")
    func notFound() async {
        for route in ["members", "history"] {
            let client = makeClient(StubTransport([Reply.openTodoError(404, "not_found")]))
            let error = await caught {
                if route == "members" {
                    _ = try await client.members(of: "p1")
                } else {
                    _ = try await client.history(of: "p1")
                }
            }
            #expect((error as? OpenTodoRefusal)?.code == .notFound)
            #expect((error as? OpenTodoRefusal)?.statusCode == 404)
        }
    }

    @Test("A page of the history gives the creating operations and where the page before it ends")
    func history() async throws {
        let first = """
            {"entity":"project","id":"p1","more":true,"before":1760090500000,"changeSets":[
              {"ts":1760090500000,"device":"d","userId":"u-me","changes":[
                {"opId":"op-1","field":"name","from":null,"to":"Home","lost":false},
                {"opId":"op-2","field":"created_at","from":null,"to":1760090500000}]},
              {"ts":1760090600000,"changes":[{"opId":"op-3","field":"created_at"},{"opId":"","field":"created_at"}]}]}
            """
        let last = #"{"entity":"project","id":"p1","more":false,"before":5,"changeSets":[]}"#
        let transport = StubTransport([Reply.json(200, first), Reply.json(200, last)])
        let client = makeClient(transport)

        let page = try await client.history(of: "p1")
        #expect(page == ProjectHistoryPage(id: "p1", creationOps: ["op-2", "op-3"], before: 1_760_090_500_000))
        #expect(
            try await client.history(of: "p1", before: page.before) == ProjectHistoryPage(id: "p1", creationOps: []))

        let queries = transport.requests.map { request in
            URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.map {
                "\($0.name)=\($0.value ?? "")"
            }
        }
        #expect(queries == [["limit=200"], ["limit=200", "before=1760090500000"]])
        #expect(transport.requests.first?.url.path == "/api/v1/projects/p1/history")
    }

    @Test(
        "A page that does not say what it is about, or what comes before it, is no answer",
        arguments: [
            #"{"id":"p1","more":false,"changeSets":[]}"#, #"{"entity":"project","more":false,"changeSets":[]}"#,
            #"{"entity":"project","id":"p1","changeSets":[]}"#, #"{"entity":"project","id":"p1","more":false}"#,
            #"{"entity":"project","id":"p1","more":true,"changeSets":[]}"#,
        ])
    func incompletePage(body: String) async {
        let client = makeClient(StubTransport([Reply.json(200, body)]))
        let error = await caught { _ = try await client.history(of: "p1") }
        #expect(error as? AppError == .contract())
    }
}
