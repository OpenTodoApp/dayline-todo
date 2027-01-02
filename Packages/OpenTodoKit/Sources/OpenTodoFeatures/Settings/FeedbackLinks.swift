import Foundation

/// The links of Settings › About › Feedback: "Report a Problem" and "Suggest a Feature"
/// open an issue form of the public feedback tracker in the browser, with the app
/// version, the kind of device and the system version already filled in.
///
/// The app sends nothing itself: no network call, no token. The link carries only what
/// ``SettingsDiagnostics/AppInfo`` holds (versions) and one of five fixed device names.
/// It never contains the server's address, anything about the account, or any task text;
/// `FeedbackLinksTests` checks the exact URLs.
public enum FeedbackLinks {
    /// Community opens the public forum without any device or account information.
    public static let community = URL(string: "https://github.com/OpenTodoApp/dayline-todo/discussions")

    /// The kind of device, exactly as the tracker's forms list it.
    public enum Device: String, CaseIterable, Hashable, Sendable {
        case iPhone = "iPhone"
        case iPhoneDuo = "iPhone Duo"
        case iPad = "iPad"
        case mac = "Mac"
        case appleWatch = "Apple Watch"

        /// The device the iPhone app runs on: an iPad, or an iPhone (finding D-6). The app
        /// does not tell iPhone Duo from other iPhones; the form's list lets the reporter
        /// correct it.
        public static func touchDevice(isPad: Bool) -> Device {
            isPad ? .iPad : .iPhone
        }
    }

    /// The tracker's "new issue" page, without a query.
    static let newIssue = "https://github.com/OpenTodoApp/dayline-todo/issues/new"

    /// The bug form, with the build ("1.0 (42)"), the device and the system ("iOS 27.2.0").
    public static func reportProblem(app: SettingsDiagnostics.AppInfo, device: Device) -> URL? {
        url([
            ("template", "bug_report.yml"),
            ("build", "\(app.version) (\(app.build))"),
            ("device", device.rawValue),
            ("os", app.system),
        ])
    }

    /// The feature form, with the device.
    public static func suggestFeature(device: Device) -> URL? {
        url([("template", "feature_request.yml"), ("device", device.rawValue)])
    }

    /// RFC 3986 unreserved characters: everything else in a value is percent-encoded, so a
    /// value can never add a parameter or leave the query.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func url(_ parameters: [(name: String, value: String)]) -> URL? {
        let query = parameters.map { name, value in
            let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
            return "\(name)=\(encoded)"
        }
        return URL(string: newIssue + "?" + query.joined(separator: "&"))
    }
}
