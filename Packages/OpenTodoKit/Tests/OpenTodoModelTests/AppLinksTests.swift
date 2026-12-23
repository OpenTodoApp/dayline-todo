import Foundation
import OpenTodoModel
import Testing

/// Links to other apps (issue #120): what counts as one, what may be on the account's list,
/// and what the list and this device's choices allow.
@Suite("App links")
struct AppLinksTests {
    private func link(_ address: String) throws -> AppLink { try #require(AppLink(address), "\(address)") }
    private func entry(_ text: String) throws -> AppLinkEntry { try #require(AppLinkEntry(text), "\(text)") }

    // MARK: The address

    @Test("An address of another app is an app link")
    func links() throws {
        for (address, scheme, action) in [
            ("things:///show?id=today", "things", ""),
            ("bear://x-callback-url/open-note?id=7", "bear", "x-callback-url"),
            ("Obsidian://Open?vault=Work", "obsidian", "open"),
            ("mid:42@example.org", "mid", "42@example.org"),
            ("x-app.v2+beta://a", "x-app.v2+beta", "a"),
            ("note:https://example.org/x", "note", "https:"),
        ] {
            let link = try link(address)
            #expect(link.scheme == scheme)
            #expect(link.action == action, "\(address)")
            #expect(link.address == address)
            #expect(link.url.absoluteString == address)
        }
    }

    @Test(
        "Anything else is not",
        arguments: [
            "", "things", "things:", ":x", "2do://x", "two words://x", "-x://a", "bücher://a",
            "abcdefghijklmnopqrstuvwxyz1234567://x",
        ])
    func notLinks(address: String) {
        #expect(AppLink.scheme(of: address) == nil)
        #expect(AppLink(address) == nil)
    }

    @Test(
        "Schemes that run code, read files or have rules of their own are refused, in any case",
        arguments: [
            "javascript", "data", "vbscript", "file", "blob", "about", "filesystem", "view-source", "intent",
            "opentodo", "chrome", "chrome-extension", "moz-extension", "resource", "jar", "ms-appx", "ms-appx-web",
            "ms-msdt", "search-ms", "search", "ms-officecmd", "jnlp", "ms-cxh", "ms-cxh-full", "http", "https",
            "mailto", "opentodo-extension", "opentodo-app-link",
        ])
    func refusedSchemes(scheme: String) {
        #expect(AppLink("\(scheme):x/y") == nil)
        #expect(AppLink("\(scheme.uppercased())://x/y") == nil)
        #expect(AppLinkEntry(scheme) == nil)
        #expect(AppLinkEntry("\(scheme):open") == nil)
        #expect(AppLinkSettings.none.entry(adding: scheme) == .failure(.refused))
        #expect(AppLinkSettings.none.entry(adding: "\(scheme.uppercased())://") == .failure(.refused))
    }

    @Test(
        "A character that does not show as itself refuses the whole address",
        arguments: [
            " ", "\t", "\n", "\r", "\0", "\u{7f}", "\u{85}", "\u{a0}", "\u{ad}", "\u{200b}", "\u{200f}", "\u{2028}",
            "\u{2029}", "\u{202e}", "\u{2066}", "\u{3000}", "\u{feff}",
        ])
    func hiddenCharacters(character: String) {
        #expect(AppLink("things://a\(character)b") == nil)
        #expect(AppLink("things://ab\(character)") == nil)
        #expect(AppLink("\(character)things://ab") == nil)
    }

    @Test("The address has at most 2,048 bytes")
    func length() {
        let start = "things://"
        let longest = start + String(repeating: "a", count: 2_048 - start.count)
        #expect(AppLink(longest) != nil)
        #expect(AppLink(longest + "a") == nil)
        // Bytes, not characters.
        #expect(AppLink(start + String(repeating: "ü", count: 1_020)) == nil)
    }

    @Test("The shown address is the one that opens, with everything outside ASCII encoded")
    func shownAddress() throws {
        let link = try link("things://show/Büro|\u{05d0}")
        #expect(link.address == link.url.absoluteString)
        #expect(link.address.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(link.address.hasPrefix("things://show/B%C3%BCro"))
        #expect(link.appName == "Things")
    }

    @Test("In displayed text a link never carries the address itself, and only Dayline reads it back")
    func inAppURL() throws {
        for address in ["things:///show?id=a%20b&x=1#y", "mid:42@example.org", "note:https://example.org/x"] {
            let link = try link(address)
            let url = link.inAppURL
            #expect(url.scheme == "opentodo-app-link")
            #expect(!url.absoluteString.contains(address))
            #expect(AppLink(inAppURL: url) == link)
            // As the address of a link in a note it is refused.
            #expect(AppLink(url.absoluteString) == nil)
        }
        for other in ["things://x", "https://example.org", "opentodo-app-link:x", "opentodo-app-link:javascript%3Ax"] {
            #expect(AppLink(inAppURL: try #require(URL(string: other))) == nil, "\(other)")
        }
    }

    // MARK: The entries

    @Test("An entry is a scheme, or a scheme and an action, in lower case")
    func entries() throws {
        #expect(try entry("things").action == nil)
        #expect(try entry("obsidian:open").scheme == "obsidian")
        #expect(try entry("obsidian:open").action == "open")
        #expect(try entry("obsidian:open").text == "obsidian:open")
        for text in [
            "", "Things", "things:", "things:Open", "a:b:c", "things:-x", "things:a b", " things", "things://",
        ] {
            #expect(AppLinkEntry(text) == nil, "\(text)")
        }
        #expect(AppLinkEntry(String(repeating: "a", count: 32)) != nil)
        #expect(AppLinkEntry(String(repeating: "a", count: 33)) == nil)
    }

    @Test("What someone types is read as they mean it")
    func typedEntries() throws {
        let settings = AppLinkSettings(entries: [try entry("bear")])
        #expect(settings.entry(adding: " Things:// ") == .success(try entry("things")))
        #expect(settings.entry(adding: "things:") == .success(try entry("things")))
        #expect(settings.entry(adding: "Obsidian:Open") == .success(try entry("obsidian:open")))
        #expect(settings.entry(adding: "BEAR://") == .failure(.duplicate))
        #expect(settings.entry(adding: "") == .failure(.invalid))
        #expect(settings.entry(adding: "two words") == .failure(.invalid))
        #expect(settings.entry(adding: "https://example.org") == .failure(.refused))
        #expect(settings.entry(adding: "javascript:alert") == .failure(.refused))
    }

    @Test("The list holds twenty entries")
    func fullList() throws {
        let twenty = try (1...20).map { try entry("app\($0)") }
        let settings = AppLinkSettings(entries: twenty)
        #expect(settings.entry(adding: "things") == .failure(.full))
        #expect(settings.applying(.allow(try entry("things"))) == settings)
        #expect(AppLinkSettings(entries: twenty + [try entry("things")]).entries == twenty)
    }

    // MARK: What opens

    @Test("Nothing opens from an empty list, and only the listed apps from any other")
    func decisions() throws {
        let things = try link("things://show")
        let bear = try link("bear://x")
        #expect(AppLinkSettings.none.decision(for: things) == .refused)
        let settings = AppLinkSettings(entries: [try entry("things")])
        #expect(settings.decision(for: things) == .ask(try entry("things")))
        #expect(settings.decision(for: bear) == .refused)
        #expect(settings.applying(.stopAsking(try entry("things"))).decision(for: things) == .open)
    }

    @Test("An action limits the entry to that action")
    func actions() throws {
        let settings = AppLinkSettings(entries: [try entry("obsidian:open")])
        for address in ["obsidian://open?file=a", "obsidian://OPEN/x", "obsidian:open#a", "obsidian://open"] {
            #expect(settings.allows(try link(address)), "\(address)")
        }
        for address in [
            "obsidian://new?file=a", "obsidian://opened", "obsidian:///open", "obsidian://a@open", "obsidian://%6fpen",
            "obsidian://open%2f..",
        ] {
            #expect(AppLink(address).map(settings.allows) != true, "\(address)")
        }
    }

    @Test("\"Don't ask again\" for one action does not cover the whole app")
    func narrowTrust() throws {
        let whole = try entry("obsidian")
        let open = try entry("obsidian:open")
        let settings = AppLinkSettings(entries: [whole, open])
        #expect(settings.decision(for: try link("obsidian://open")) == .ask(open), "The narrower entry")
        #expect(settings.decision(for: try link("obsidian://new")) == .ask(whole))
        let trusted = settings.applying(.stopAsking(open))
        #expect(trusted.decision(for: try link("obsidian://open")) == .open)
        #expect(trusted.decision(for: try link("obsidian://new")) == .ask(whole))
    }

    // MARK: Changes

    @Test("An app taken off the list is asked about again when it comes back")
    func revocation() throws {
        let things = try entry("things")
        let trusted = AppLinkSettings(entries: [things]).applying(.stopAsking(things))
        #expect(trusted.opensWithoutAsking(things))
        #expect(!trusted.applying(.askAgain(things)).opensWithoutAsking(things))
        let removed = trusted.applying(.remove(things))
        #expect(removed.entries.isEmpty && removed.trusted.isEmpty)
        #expect(!removed.applying(.allow(things)).opensWithoutAsking(things))

        // Removed on another device: the choice is left over here, and is forgotten.
        let leftOver = AppLinkSettings(entries: [], trusted: [things])
        #expect(leftOver.hasOutdatedChoices)
        #expect(!leftOver.opensWithoutAsking(things))
        #expect(leftOver.applying(.forgetRemoved) == AppLinkSettings.none)
        #expect(!leftOver.applying(.allow(things)).opensWithoutAsking(things))
    }

    @Test("Only an app on the list can stop asking")
    func trustNeedsAnEntry() throws {
        #expect(AppLinkSettings.none.applying(.stopAsking(try entry("things"))) == AppLinkSettings.none)
    }

    // MARK: Stored values

    @Test("The list is stored as a JSON array in a string, and as an empty string without entries")
    func storedValue() throws {
        let settings = AppLinkSettings(entries: [try entry("things"), try entry("obsidian:open")])
        #expect(settings.storedValue == #"["things","obsidian:open"]"#)
        #expect(AppLinkSettings(stored: settings.storedValue) == settings)
        #expect(AppLinkSettings.none.storedValue == "")
        #expect(AppLinkSettings(stored: "") == AppLinkSettings.none)
        #expect(AppLinkSettings(stored: nil) == AppLinkSettings.none)
    }

    @Test("Entries of a stored list that may not be there are left out")
    func storedRubbish() throws {
        let stored = #"["things", 4, null, ["bear"], "javascript", "Bear", "things", "obsidian:open"]"#
        #expect(AppLinkSettings(stored: stored).entries.map(\.text) == ["things", "obsidian:open"])
        for value in ["things", "{}", "[", "null", #""things""#, #"{"0":"things"}"#] {
            #expect(AppLinkSettings(stored: value) == AppLinkSettings.none, "\(value)")
        }
        let many = "[" + (1...25).map { "\"app\($0)\"" }.joined(separator: ",") + "]"
        #expect(AppLinkSettings(stored: many).entries.count == 20)
    }

    @Test("An encrypted list allows nothing and is never overwritten")
    func encryptedList() throws {
        let things = try entry("things")
        let settings = AppLinkSettings(stored: "enc:v1:secret", trusted: [things])
        #expect(settings.isProtected && !settings.isEditable)
        #expect(settings.entries.isEmpty)
        #expect(settings.decision(for: try link("things://x")) == .refused)
        for change in [AppLinkChange.allow(things), .remove(things), .forgetRemoved] {
            #expect(settings.applying(change) == settings)
        }
        // It says nothing about what is on the list, so no choice is outdated.
        #expect(!settings.hasOutdatedChoices)
    }

    @Test("This device's choices are stored apart from the list")
    func storedChoices() throws {
        let things = try entry("things")
        let bear = try entry("bear")
        let settings = AppLinkSettings(entries: [things, bear], trusted: [things, bear])
        #expect(settings.trustedValue == #"["bear","things"]"#)
        #expect(AppLinkSettings.trusted(stored: settings.trustedValue) == [things, bear])
        #expect(AppLinkSettings.none.trustedValue == nil)
        #expect(AppLinkSettings.trusted(stored: nil).isEmpty)
        #expect(AppLinkSettings.trusted(stored: "rubbish").isEmpty)
    }

    // MARK: The other clients

    /// The server's own cases, which its clients share. They are not copied into this
    /// repository; point the variable at a local copy of upstream's app_links.vectors.json.
    @Test("Every case of upstream's vectors", .enabled(if: Vectors.path != nil))
    func upstreamVectors() throws {
        let path = try #require(Vectors.path)
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        #expect(!vectors.links.isEmpty && !vectors.entries.isEmpty && !vectors.allows.isEmpty)
        for item in vectors.links {
            #expect(AppLink.scheme(of: item.url) == item.scheme, "\(item.url)")
            #expect(AppLink(item.url)?.scheme == item.scheme, "\(item.url)")
        }
        for item in vectors.entries {
            #expect((AppLinkEntry(item.entry) != nil) == item.ok, "\(item.entry)")
        }
        for item in vectors.allows {
            let settings = AppLinkSettings(entries: item.list.compactMap(AppLinkEntry.init))
            #expect((AppLink(item.url).map(settings.allows) ?? false) == item.ok, "\(item.list) \(item.url)")
        }
    }

    private struct Vectors: Decodable {
        struct Link: Decodable {
            let url: String
            let scheme: String?
        }
        struct Entry: Decodable {
            let entry: String
            let ok: Bool
        }
        struct Allows: Decodable {
            let list: [String]
            let url: String
            let ok: Bool
        }

        let links: [Link]
        let entries: [Entry]
        let allows: [Allows]

        static var path: String? { ProcessInfo.processInfo.environment["DAYLINE_APP_LINK_VECTORS"] }
    }
}
