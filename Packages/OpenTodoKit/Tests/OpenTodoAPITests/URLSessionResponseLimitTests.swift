import Foundation
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoAPI

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct URLSessionResponseLimitTests {
    @Test("An oversized REST reply with a valid JSON prefix never reaches the decoder")
    func oversizedRESTReply() async throws {
        let client = OpenTodoClient(
            server: try #require(ServerConfiguration(baseURL: URL(string: "https://example.invalid")!)),
            transport: transport(),
            auth: NoAuth(), retryPolicy: .never)
        let decodes = Mutex(0)
        let decode: @Sendable (HTTPResponse) throws -> [String: String] = { response in
            decodes.withLock { $0 += 1 }
            return try JSONDecoder().decode([String: String].self, from: response.body)
        }
        let endpoint = Endpoint(method: .get, path: "/api/v1/health", decode: decode)

        let error = await caught { _ = try await client.send(endpoint) }
        #expect(decodes.withLock { $0 } == 0)
        // The server was reached: a reply over the limit is not `offline`.
        #expect(error as? AppError == .contract())
        #expect((error as? AppError)?.isTransient == false)

        let recovery = Endpoint(
            method: .get, path: "/api/v1/health", query: [QueryItem("bytes", "1048576")], decode: decode)
        #expect(try await client.send(recovery) == ["status": "ok"])
        #expect(decodes.withLock { $0 } == 1)
    }

    @Test("The transport fails an oversized reply before the server finishes sending it", .timeLimit(.minutes(1)))
    func failsBeforeEndOfBody() async throws {
        let url = try #require(URL(string: "https://example.invalid/other?unfinished=1"))
        let transport = transport()
        let error = await caught { _ = try await transport.send(HTTPRequest(method: .get, url: url)) }
        #expect((error as? URLError)?.code == .dataLengthExceedsMaximum)
    }

    @Test(
        "Bulk routes allow larger replies behind a base path",
        arguments: [
            (HTTPMethod.post, "sync", 4_194_305), (.get, "tasks", 4_194_305),
            (.get, "projects", 1_048_577), (.get, "sections", 1_048_577), (.get, "labels", 1_048_577),
        ])
    func bulkRoutes(method: HTTPMethod, route: String, byteCount: Int) async throws {
        let url = try #require(URL(string: "https://example.invalid/mount/api/v1/\(route)/?bytes=\(byteCount)"))
        let response = try await transport().send(HTTPRequest(method: method, url: url))
        #expect(response.body.count == byteCount)
    }

    private func transport() -> URLSessionTransport {
        URLSessionTransport(timeout: 5) { $0.protocolClasses = [ResponseProtocol.self] }
    }
}

private final class ResponseProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        let json = Data(#"{"status":"ok"}"#.utf8)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let bodyBytes = query.first { $0.name == "bytes" }?.value.flatMap(Int.init) ?? 1_048_577
        let first = min(bodyBytes, 1_048_576) - json.count
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: json)
        client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: first))
        if bodyBytes > 1_048_576 {
            client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: bodyBytes - 1_048_576))
        }
        if !query.contains(where: { $0.name == "unfinished" }) { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {}
}

#if !canImport(FoundationNetworking)
// Restate Apple's URLProtocol conformance. The fixture adds no stored state.
extension ResponseProtocol: @unchecked Sendable {}
#endif
