import Foundation
import OpenTodoModel

extension EntityRef {
    package static let userPreferences = EntityRef(kind: "user_prefs", id: "me")
}

/// A removal must outlive the sync transaction even without a window following the list.
/// Check each winning value, including intermediate values on a single page.
package enum AppLinkTrust {
    package static let field = "app_link_schemes"
    package static let key = "app_links_trusted"

    static func reconcile(_ value: Data?, in tx: any LocalStoreTransaction) throws {
        guard let data = try tx.syncMetadata(key) else { return }
        let trusted = AppLinkSettings.trusted(stored: String(decoding: data, as: UTF8.self))
        let stored = value.flatMap { try? JSONDecoder().decode(String.self, from: $0) }
        let remaining = trusted.intersection(AppLinkSettings(stored: stored).entries)
        guard trusted != remaining else { return }
        let settings = AppLinkSettings(stored: stored, trusted: remaining)
        try tx.setSyncMetadata(settings.trustedValue.map { Data($0.utf8) }, for: key)
    }
}
