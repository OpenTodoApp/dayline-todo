import Foundation
import OpenTodoAPI
import Testing
@testable import OpenTodoFeatures

@Suite("ServerAddress")
struct ServerAddressTests {
    @Test(
        "Normalises what the user typed",
        arguments: [
            ("opentodo.example.com", "https://opentodo.example.com"),
            ("  opentodo.example.com\n", "https://opentodo.example.com"),
            ("HTTPS://OpenTodo.Example.COM/", "https://opentodo.example.com"),
            ("https://opentodo.example.com:443", "https://opentodo.example.com"),
            ("https://opentodo.example.com:8443/", "https://opentodo.example.com:8443"),
            ("https://opentodo.example.com/todo//", "https://opentodo.example.com/todo"),
            ("https://opentodo.example.com/api/v1/", "https://opentodo.example.com"),
            ("https://opentodo.example.com/todo/API/v1", "https://opentodo.example.com/todo"),
            ("https://opentodo.example.com/?next=1#top", "https://opentodo.example.com"),
        ]
    )
    func normalises(input: String, expected: String) throws {
        let address = try ServerAddress(parsing: input)
        #expect(address.url.absoluteString == expected)
        #expect(address.description == expected)
    }

    @Test("The sign-in field keeps IPv6 brackets when it hides the HTTPS scheme", arguments: [
        "[2001:db8::1]", "[2001:db8::1]:8443/todo", "[fe80::a%25en0]:8081/todo",
    ])
    func ipv6SignInText(_ text: String) throws {
        let address = try ServerAddress(parsing: "https://" + text)
        #expect(address.signInText == text)
        #expect(try ServerAddress(parsing: address.signInText) == address)
    }

    @Test(
        "Rejects input it can't use",
        arguments: [
            ("", ServerAddress.Problem.empty),
            ("   \n", .empty),
            ("http://opentodo.example.com", .notHTTPS),
            ("HTTP://opentodo.example.com", .notHTTPS),
            ("ftp://opentodo.example.com", .invalid),
            ("https://", .invalid),
            ("https://user:secret@opentodo.example.com", .invalid),
            ("open todo.example.com", .invalid),
            ("https://.example.com", .invalid),
        ]
    )
    func rejects(input: String, problem: ServerAddress.Problem) {
        #expect(throws: problem) { try ServerAddress(parsing: input) }
    }

    @Test("Local HTTP addresses normalise and survive storage and editing", arguments: [
        ("http://192.168.1.10:3000", "http://192.168.1.10:3000"),
        ("http://NAS.Local:80/todo/API/v1/?next=1#top", "http://nas.local/todo"),
        ("http://LOCALHOST:8080/", "http://localhost:8080"),
        ("http://localhost:443", "http://localhost:443"),
        ("http://10.0.0.0", "http://10.0.0.0"),
        ("http://172.16.0.0", "http://172.16.0.0"),
        ("http://172.31.255.255", "http://172.31.255.255"),
        ("http://127.255.255.255", "http://127.255.255.255"),
        ("http://[::1]:80", "http://[::1]"),
        ("http://bücher.local", "http://xn--bcher-kva.local"),
        ("http://[fe80::1%25en0]", "http://[fe80::1%25en0]"),
        ("http://[fe80::1]", "http://[fe80::1]"),
        ("http://[febf::1]:8080", "http://[febf::1]:8080"),
        ("http://[fc00::1]", "http://[fc00::1]"),
        ("http://[fdff::1]", "http://[fdff::1]"),
        ("nas.local:80", "https://nas.local:80"),
    ])
    func localRoundTrip(input: String, expected: String) throws {
        let address = try ServerAddress(parsing: input)
        #expect(address.url.absoluteString == expected)
        #expect(ServerConfiguration(baseURL: address.url) != nil)
        #expect(try JSONDecoder().decode(ServerAddress.self, from: JSONEncoder().encode(address)) == address)
        let plist = try PropertyListEncoder().encode(address)
        #expect(try PropertyListDecoder().decode(ServerAddress.self, from: plist) == address)
        #expect(try ServerAddress(parsing: address.signInText) == address)
    }

    @Test("Public, ambiguous or malformed HTTP authorities keep the HTTPS error", arguments: [
        "todo.example.com", "nas", "local", "nas.local.example.com", "localhost.example.com",
        "192.168.1.10.evil.com", "10.0.0.1@evil.com", "user@localhost", "localhost.",
        "host.local.", ".local", "a..local", "172.15.255.255", "172.32.0.0",
        "192.169.0.1", "169.254.1.1", "0.0.0.0", "100.64.0.1", "8.8.8.8",
        "2130706433", "0x7f000001", "0x7f.0.0.1", "0177.0.0.1", "127.1", "10.0.0.256",
        "[::]", "[2001:db8::1]", "[fe7f::1]", "[fec0::1]", "[ff02::1]",
        "[::ffff:127.0.0.1]", "fe80::1", "bücher.example", "ｌｏｃａｌｈｏｓｔ",
        "%6cocalhost", "localhost%2eexample.com", "localHost:65536",
    ])
    func rejectsNonLocalHTTP(authority: String) {
        #expect(throws: ServerAddress.Problem.notHTTPS) { try ServerAddress(parsing: "http://" + authority) }
    }

    @Test("Stored addresses and direct API configuration enforce the local HTTP policy")
    func storedPublicHTTP() throws {
        let url = try #require(URL(string: "http://example.com"))
        #expect(ServerConfiguration(baseURL: url) == nil)
        let stored = Data(#"{"url":"http://example.com"}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ServerAddress.self, from: stored) }
    }

    @Test("Display name has no scheme")
    func displayName() throws {
        #expect(try ServerAddress(parsing: "http://nas.local:8080/todo").displayName == "nas.local:8080/todo")
        #expect(try ServerAddress(parsing: "opentodo.example.com").displayName == "opentodo.example.com")
        #expect(
            try ServerAddress(parsing: "https://opentodo.example.com:8443/todo").displayName
                == "opentodo.example.com:8443/todo")
    }

    @Test("The same server typed differently is equal")
    func equality() throws {
        #expect(try ServerAddress(parsing: "OpenTodo.example.com/") == ServerAddress(parsing: "https://opentodo.example.com"))
    }
}
