import Foundation
import OpenTodoModel
import Testing

@Suite("Task origin")
struct TaskOriginTests {
    private func source(_ fields: [String: String]) throws -> TaskOrigin.Source {
        let origin = TaskOrigin(register: try JSONEncoder().encode(fields))
        guard case let .source(value) = origin else {
            throw UnexpectedOrigin()
        }
        return value
    }

    private struct UnexpectedOrigin: Error {}

    @Test("An issue keeps its reference, title and real destination")
    func issue() throws {
        let value = try source([
            "kind": "issue", "id": "ABC-12", "provider": "jira", "title": " Fix this ",
            "url": "https://issues.example.com/browse/ABC-12?from=task#notes",
        ])
        #expect(value.title == "Fix this")
        #expect(value.reference == "jira ABC-12")
        #expect(value.webURL?.host == "issues.example.com")
        #expect(value.webURL?.fragment == "notes")
        let plain = try source(["kind": "url", "url": "http://example.org/a%20b"])
        #expect(plain.webURL?.absoluteString == "http://example.org/a%20b")
    }

    @Test("Non-web schemes and misleading or malformed links never open", arguments: [
        "file:///tmp/x", "javascript:alert(1)", "data:text/html,test", "opentodo://task/t",
        "obsidian://open?vault=Work", "mailto:a@example.com", "zotero://select/items/ABC",
        "https:///missing-host", "https://trusted.example@evil.example/path",
        "https://example.com:99999/", "https://example.com/a b", "https://example.com/\u{202e}txt",
        "https://example.com/%E2%80%AEtxt", "http://example.com/%0a", "https://example.com\\@other.example",
    ])
    func rejected(url: String) throws {
        let value = try source(["kind": "url", "url": url, "title": "Original"])
        #expect(value.webURL == nil)
        #expect(value.title == "Original")
    }

    @Test("A place in another app is kept apart from web links and named after the app")
    func appLinks() throws {
        // The provider says how the task arrived, not where the link leads.
        let value = try source(["kind": "url", "provider": "caldav", "url": "zotero://select/items/ABC", "title": "Paper"])
        #expect(value.appLink?.address == "zotero://select/items/ABC")
        #expect(value.reference == "Zotero")
        #expect(value.title == "Paper")
        #expect(value.webURL == nil)
        let named = try source(["kind": "url", "id": "Chapter 2", "url": "things:///show?id=2"])
        #expect(named.reference == "Chapter 2")
        // Every kind can carry one; an issue keeps its own reference.
        let issue = try source(["kind": "issue", "provider": "jira", "id": "ABC-1", "url": "jira-app://ABC-1"])
        #expect(issue.appLink?.scheme == "jira-app")
        #expect(issue.reference == "jira ABC-1")
        let mail = try source(["kind": "email", "title": "Hello", "url": "mid:42@example.org"])
        #expect(mail.appLink?.scheme == "mid")
    }

    @Test("Refused, web and malformed addresses are no app links", arguments: [
        "https://example.com/", "mailto:a@example.com", "javascript:alert(1)", "file:///tmp/x", "opentodo://task/t",
        "zotero:", "zotero://a b", "zotero://a\u{202e}b", "no address",
    ])
    func noAppLink(url: String) throws {
        #expect(try source(["kind": "url", "url": url]).appLink == nil)
    }

    @Test("Sources without a web link remain readable", arguments: ["email", "import", "note", "form", "obsidian"])
    func text(kind: String) throws {
        let value = try source(["kind": kind, "title": "Original", "id": "opaque"])
        #expect(value.title == "Original")
        #expect(value.reference == nil)
        #expect(value.webURL == nil)
    }

    @Test("Absent and malformed values are hidden, ciphertext is replaced")
    func encrypted() {
        for raw in ["null", "[]", "{}", "bad", #"{"kind":"url","title":4}"#] {
            #expect(TaskOrigin(register: Data(raw.utf8)) == .absent)
        }
        for raw in [#""enc:v1:secret""#, #"{"kind":"email","title":"enc:v2:secret"}"#,
                    #"{"kind":"url","url":"enc:v3:secret","title":"Private"}"#] {
            #expect(TaskOrigin(register: Data(raw.utf8)) == .encrypted)
        }
    }
}
