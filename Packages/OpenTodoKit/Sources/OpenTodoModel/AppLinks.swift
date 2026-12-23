import Foundation

// Links to other apps (issue #120, docs/app-links.md): "zotero://select/items/ABC" or
// "mid:1234@example.com" in a note, a comment or a task's origin. The server stores such an
// address as it was written. A device opens it only when the account's synced list allows
// the scheme, and asks first until the person turns that off on the device. This file holds
// the rules every part shares: what an app link is, what may be on the list, and what the
// list allows. The grammar and the refused schemes are the server's (upstream
// internal/origin/applink.go v1.15.0), so every client reads an account's list the same way.

/// An address that belongs to another app and that Dayline may hand to the system.
///
/// Being an app link says nothing about permission: ``AppLinkSettings/decision(for:)``
/// decides that.
public struct AppLink: Hashable, Sendable {
    /// The scheme in lower case ("zotero").
    public let scheme: String
    /// What comes after the scheme and an optional "//", up to the first "?", "/" or "#",
    /// in lower case: "open" for "obsidian://open?vault=Work". Empty for "zotero:///x".
    public let action: String
    /// The address the system gets.
    public let url: URL

    /// - Parameter address: the address as it is stored; `nil` when it is no app link.
    public init?(_ address: String) {
        guard let scheme = Self.scheme(of: address), let url = URL(string: address) else { return nil }
        // Judged by what really opens. Foundation may encode characters of the address, and
        // the list must not allow one address while the system gets another.
        let opened = url.absoluteString
        guard Self.scheme(of: opened) == scheme, url.scheme?.lowercased() == scheme else { return nil }
        self.scheme = scheme
        self.url = url
        var rest = opened.dropFirst(scheme.count + 1)
        if rest.hasPrefix("//") { rest = rest.dropFirst(2) }
        action = rest.prefix { $0 != "?" && $0 != "/" && $0 != "#" }.lowercased()
    }

    /// The full address as text. It is the address the system gets, with every character
    /// outside ASCII percent-encoded, so nothing in it can look like something else or
    /// change the direction it reads in.
    public var address: String { url.absoluteString }

    /// A name for the app: the scheme with a capital first letter ("Zotero"), as the web app
    /// labels such an origin. The scheme is all that is known; the system names no app.
    public var appName: String { scheme.prefix(1).uppercased() + scheme.dropFirst() }
}

// MARK: - The grammar

extension AppLink {
    /// The longest address, in UTF-8 bytes.
    static let maximumLength = 2_048
    /// The longest scheme and the longest action of a list entry.
    static let maximumNameLength = 32

    /// The scheme of `address` in lower case, or `nil` when it is no app link: too long, not
    /// "scheme:something", a refused scheme, or with a character that does not show as itself.
    public static func scheme(of address: String) -> String? {
        guard address.utf8.count <= maximumLength, !address.unicodeScalars.contains(where: isHidden),
            let colon = address.unicodeScalars.firstIndex(of: ":")
        else { return nil }
        let scheme = address.unicodeScalars[..<colon]
        guard isScheme(scheme), address.unicodeScalars.index(after: colon) < address.unicodeScalars.endIndex
        else { return nil }
        let name = String(scheme).lowercased()
        return isRefused(scheme: name) ? nil : name
    }

    /// `true` for a scheme that never opens as an app link and never gets on the list.
    /// `scheme` is in lower case.
    public static func isRefused(scheme: String) -> Bool {
        refusedSchemes.contains(scheme) || refusedPrefixes.contains(where: scheme.hasPrefix)
    }

    /// Schemes that run code, read local files or reach into a browser or the system, and
    /// the ones with rules of their own (web and mail links). From upstream's
    /// internal/origin/applink.go v1.15.0.
    private static let refusedSchemes: Set<String> = [
        "about", "blob", "chrome", "chrome-extension", "data", "file", "filesystem", "http", "https", "intent",
        "jar", "javascript", "jnlp", "mailto", "moz-extension", "ms-appx", "ms-appx-web", "ms-msdt",
        "ms-officecmd", "opentodo", "resource", "search", "search-ms", "vbscript", "view-source",
    ]

    /// `ms-cxh` is upstream's; `opentodo-` covers the schemes Dayline uses between its own
    /// parts (a widget's link, ``inAppURL``), which a task must never reach.
    private static let refusedPrefixes = ["ms-cxh", "opentodo-"]

    /// A letter, then letters, digits, "+", "." and "-", at most 32 characters.
    fileprivate static func isScheme(_ text: some Collection<Unicode.Scalar>) -> Bool {
        guard let first = text.first, isLetter(first), text.count <= maximumNameLength else { return false }
        return text.allSatisfy { isLetter($0) || isDigit($0) || $0 == "+" || $0 == "." || $0 == "-" }
    }

    fileprivate static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    fileprivate static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }

    /// A control character, a format character such as a text direction override, a line or
    /// paragraph separator, or any space.
    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .surrogate: true
        default: false
        }
    }
}

// MARK: - Inside the app

extension AppLink {
    /// The scheme of ``inAppURL``. It is not registered with the system, and it is refused as
    /// an app link itself.
    private static let inAppScheme = "opentodo-app-link"

    /// The link as it stands in displayed text. The system can follow a text's link in ways
    /// Dayline does not see (a context menu, a drag), so the text never carries the real
    /// address: only Dayline can read this one back, and it asks first.
    public var inAppURL: URL {
        let encoded = address.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        // Letters, digits and percent escapes only, so this never fails.
        return URL(string: "\(Self.inAppScheme):\(encoded)") ?? URL(fileURLWithPath: "/")
    }

    /// The app link an ``inAppURL`` stands for; `nil` for any other URL.
    public init?(inAppURL url: URL) {
        let text = url.absoluteString
        let prefix = Self.inAppScheme + ":"
        guard text.hasPrefix(prefix), let address = String(text.dropFirst(prefix.count)).removingPercentEncoding
        else { return nil }
        self.init(address)
    }
}

// MARK: - The list

/// One entry of the account's list: a scheme ("zotero"), or a scheme and the only action of
/// it that may open ("obsidian:open").
public struct AppLinkEntry: Hashable, Sendable {
    public let scheme: String
    /// `nil` allows every link of the scheme.
    public let action: String?

    /// - Parameter text: the entry exactly as it is stored; `nil` when it may not be on a list.
    public init?(_ text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), AppLink.isScheme(parts[0].unicodeScalars),
            parts[0].unicodeScalars.allSatisfy({ !("A"..."Z").contains($0) }),
            !AppLink.isRefused(scheme: String(parts[0]))
        else { return nil }
        if parts.count == 2 {
            guard Self.isAction(parts[1].unicodeScalars) else { return nil }
        }
        scheme = String(parts[0])
        action = parts.count == 2 ? String(parts[1]) : nil
    }

    /// The entry as it is stored and shown.
    public var text: String { action.map { "\(scheme):\($0)" } ?? scheme }

    /// What the person meant by `typed`: without spaces around it, in lower case and without
    /// the end of an address ("Zotero://" is "zotero").
    public static func normalised(_ typed: String) -> String {
        var text = Substring(typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        let slashes = text.reversed().prefix { $0 == "/" }.count
        if text.dropLast(slashes).hasSuffix(":") { text = text.dropLast(slashes + 1) }
        return String(text)
    }

    /// Whether the entry allows `link`.
    public func covers(_ link: AppLink) -> Bool {
        scheme == link.scheme && (action == nil || action == link.action)
    }

    /// Lower-case letters, digits and "-", not starting with "-", at most 32 characters.
    private static func isAction(_ text: some Collection<Unicode.Scalar>) -> Bool {
        guard let first = text.first, first != "-", text.count <= AppLink.maximumNameLength else { return false }
        return text.allSatisfy { ("a"..."z").contains($0) || AppLink.isDigit($0) || $0 == "-" }
    }
}

/// Why something typed cannot be added to the list.
public enum AppLinkEntryProblem: Error, Hashable, Sendable, CaseIterable {
    /// A scheme that never opens.
    case refused
    /// Not a scheme, nor a scheme and an action.
    case invalid
    case duplicate
    /// The list has ``AppLinkSettings/maximumEntries`` already.
    case full
}

/// A change to the list or to this device's choices about it.
public enum AppLinkChange: Hashable, Sendable {
    /// Adds an entry. It is asked about on every device until the person says otherwise there.
    case allow(AppLinkEntry)
    /// Takes an entry off the list and forgets this device's choice about it.
    case remove(AppLinkEntry)
    /// "Don't ask again" on this device.
    case stopAsking(AppLinkEntry)
    /// Asks again on this device.
    case askAgain(AppLinkEntry)
    /// Forgets this device's choices about entries that are no longer on the list, so an
    /// entry removed on another device and added again later is asked about again.
    case forgetRemoved
}

/// Which apps' links the account allows, and which of them open without asking on this
/// device.
public struct AppLinkSettings: Hashable, Sendable {
    /// What happens to a link.
    public enum Decision: Hashable, Sendable {
        /// It stays text.
        case refused
        /// It opens after a confirmation. The entry is the one "Don't ask again" is for: the
        /// narrowest that allows the link.
        case ask(AppLinkEntry)
        case open
    }

    /// The most entries a list holds.
    public static let maximumEntries = 20

    /// Nothing is allowed: a new account, and whenever the list cannot be read.
    public static let none = AppLinkSettings()

    /// The account's synced list, in its order.
    public private(set) var entries: [AppLinkEntry]
    /// The entries that open without asking. On this device and for this account only.
    public private(set) var trusted: Set<AppLinkEntry>
    /// The account has a list, but it is encrypted and cannot be read here. It counts as
    /// empty and must not be overwritten.
    public let isProtected: Bool
    /// Whether the list can be changed on this device. The choices about asking always can.
    public var isEditable: Bool

    public init(
        entries: [AppLinkEntry] = [], trusted: Set<AppLinkEntry> = [], isProtected: Bool = false,
        isEditable: Bool = true
    ) {
        var seen: Set<AppLinkEntry> = []
        self.entries = isProtected ? [] : Array(entries.filter { seen.insert($0).inserted }.prefix(Self.maximumEntries))
        self.trusted = trusted
        self.isProtected = isProtected
        self.isEditable = isEditable && !isProtected
    }

    public func decision(for link: AppLink) -> Decision {
        let matching = entries.filter { $0.covers(link) }
        guard let entry = matching.first(where: { $0.action != nil }) ?? matching.first else { return .refused }
        return matching.contains(where: trusted.contains) ? .open : .ask(entry)
    }

    /// Whether `link` may open at all, with or without asking.
    public func allows(_ link: AppLink) -> Bool { decision(for: link) != .refused }

    /// Whether links of `entry` open without asking on this device.
    public func opensWithoutAsking(_ entry: AppLinkEntry) -> Bool {
        entries.contains(entry) && trusted.contains(entry)
    }

    /// `true` when this device remembers a choice about an entry that is not on the list.
    /// Never for a list that cannot be read: that says nothing about its entries.
    public var hasOutdatedChoices: Bool { !isProtected && !trusted.isSubset(of: entries) }

    /// The entry to add for `typed`, or why it cannot be added.
    public func entry(adding typed: String) -> Result<AppLinkEntry, AppLinkEntryProblem> {
        let text = AppLinkEntry.normalised(typed)
        if AppLink.isRefused(scheme: String(text.prefix { $0 != ":" })) { return .failure(.refused) }
        guard let entry = AppLinkEntry(text) else { return .failure(.invalid) }
        if entries.contains(entry) { return .failure(.duplicate) }
        if entries.count >= Self.maximumEntries { return .failure(.full) }
        return .success(entry)
    }

    /// The settings after `change`. A list that cannot be read stays as it is.
    public func applying(_ change: AppLinkChange) -> AppLinkSettings {
        var next = self
        switch change {
        case let .allow(entry):
            guard !isProtected, !entries.contains(entry), entries.count < Self.maximumEntries else { return self }
            next.entries.append(entry)
            // A choice left over from an earlier time on the list does not count.
            next.trusted.remove(entry)
        case let .remove(entry):
            guard !isProtected else { return self }
            next.entries.removeAll { $0 == entry }
            next.trusted.remove(entry)
        case let .stopAsking(entry):
            guard entries.contains(entry) else { return self }
            next.trusted.insert(entry)
        case let .askAgain(entry):
            next.trusted.remove(entry)
        case .forgetRemoved:
            guard !isProtected else { return self }
            next.trusted.formIntersection(entries)
        }
        return next
    }
}

// MARK: - Stored values

extension AppLinkSettings {
    /// Reads the synced value, a string that holds a JSON array of entries (upstream
    /// `appLinkSchemesValue`, web/src/lib/appLinkGrammar.ts v1.15.0). Entries that may not be
    /// on a list are left out, and any value that cannot be read allows nothing.
    /// - Parameters:
    ///   - stored: the value of `user_prefs.app_link_schemes`; `nil` without one.
    ///   - trusted: this device's choices.
    public init(stored: String?, trusted: Set<AppLinkEntry> = [], isEditable: Bool = true) {
        self.init(
            entries: Self.texts(in: stored ?? "").compactMap(AppLinkEntry.init), trusted: trusted,
            isProtected: EncryptedValue.isEncrypted(stored), isEditable: isEditable)
    }

    /// The value to store for the list: `""` for an empty one.
    public var storedValue: String { entries.isEmpty ? "" : Self.text(of: entries.map(\.text)) }

    /// This device's choices, read back from ``trustedValue``.
    public static func trusted(stored: String?) -> Set<AppLinkEntry> {
        Set(texts(in: stored ?? "").compactMap(AppLinkEntry.init))
    }

    /// The value that keeps this device's choices; `nil` without any.
    public var trustedValue: String? { trusted.isEmpty ? nil : Self.text(of: trusted.map(\.text).sorted()) }

    private static func texts(in stored: String) -> [String] {
        guard let list = try? JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [Any] else { return [] }
        return list.compactMap { $0 as? String }
    }

    /// A JSON array of `texts`. An entry's characters need no escaping (``AppLinkEntry``).
    private static func text(of texts: [String]) -> String {
        "[" + texts.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    }
}
