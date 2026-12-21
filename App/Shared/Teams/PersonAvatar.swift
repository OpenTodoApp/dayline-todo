import CoreGraphics
import ImageIO
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

// Profile pictures (issue #397): the signed-in account's own and those of the people it
// shares projects with. The bytes come from the account's server through the repository
// (``TeamModel/avatar(of:version:)``), which has checked and cached them; this file only
// decodes and draws. A person is always named in words beside their picture, and
// VoiceOver reads the name, never the picture.

/// A decoded profile picture. The image is immutable once decoded, so the value may cross
/// from the decoding task to the main actor and live in the environment.
struct AvatarPicture: Sendable {
    let image: CGImage
}

/// Decodes a profile picture's bytes off the main actor, scaled down to the size it is
/// drawn at.
enum AvatarDecoder {
    /// The picture in `data`, at most `maxPixelSize` pixels on its longer side; `nil` when
    /// the bytes do not decode.
    static func picture(from data: Data, maxPixelSize: Int) async -> AvatarPicture? {
        guard !Task.isCancelled else { return nil }
        let decoding = Task.detached(priority: .utility) { () -> AvatarPicture? in
            guard !Task.isCancelled else { return nil }
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                return nil
            }
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            ]
            guard !Task.isCancelled,
                let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
            else {
                return nil
            }
            return AvatarPicture(image: image)
        }
        return await withTaskCancellationHandler {
            let picture = await decoding.value
            return Task.isCancelled ? nil : picture
        } onCancel: {
            decoding.cancel()
        }
    }

    /// The pixels a circle of `diameter` points needs on a display of `scale`.
    static func pixels(diameter: CGFloat, scale: CGFloat) -> Int {
        Int((diameter * max(1, scale)).rounded(.up))
    }
}

/// How the circle is filled while it shows an initial.
enum AvatarFill {
    /// The accent: the signed-in account, on the account button and in Settings.
    case accent
    /// A quiet fill: people in lists, where many circles stand together.
    case neutral
}

#if DEBUG
/// Counts the profile pictures on screen, so a screen snapshot can wait for their
/// asynchronous decoding (#41). Only the decoded image branch counts: initials and
/// placeholders never signal readiness.
///
/// An object compared by identity rather than a closure: SwiftUI can't compare a closure in
/// an `@Entry`, so every avatar below it would be invalidated with each update of the
/// screen (``SyncRefreshAction`` and ``CloseTaskDetailAction`` do the same).
@MainActor
final class SnapshotAvatarVisibility {
    /// The pictures on screen now.
    private(set) var visible = 0

    /// A picture appeared (`true`) or disappeared (`false`).
    func pictureChanged(appeared: Bool) {
        visible += appeared ? 1 : -1
    }
}

extension EnvironmentValues {
    /// Screen snapshots observe the image branch after asynchronous decoding (#41).
    @Entry var snapshotAvatarVisibility: SnapshotAvatarVisibility? = nil
}
#endif

/// A person in a circle: their picture, else the initial of their name, else a person
/// symbol. Draws only; ``PersonAvatar`` and ``OwnAvatar`` load the picture.
struct AvatarCircle: View {
    let picture: AvatarPicture?
    let name: String?
    let size: CGFloat
    var fill: AvatarFill = .neutral

    #if DEBUG
    @Environment(\.snapshotAvatarVisibility) private var snapshotVisibility
    #endif

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let picture {
                Image(decorative: picture.image, scale: displayScale)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    #if DEBUG
                    .onAppear { snapshotVisibility?.pictureChanged(appeared: true) }
                    .onDisappear { snapshotVisibility?.pictureChanged(appeared: false) }
                    #endif
            } else if let initial = AvatarPresentation.initial(of: name) {
                switch fill {
                case .accent:
                    Text(verbatim: initial)
                        .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
                        .foregroundStyle(.onAccent)
                        .frame(width: size, height: size)
                        .background(Circle().fill(.accentFill))
                case .neutral:
                    Text(verbatim: initial)
                        .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .frame(width: size, height: size)
                        .background(Circle().fill(.fill.secondary))
                }
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(fill == .accent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The picture or initial of one person (issue #397): a member of a shared project, an
/// assignee, a comment's author. Loads the picture through the window's team
/// (`EnvironmentValues.teamModel`) when the memberships list one for the account, sized
/// for this display; until then, and whenever there is none, the initial shows.
///
/// Always beside the person's name in words: the view is hidden from VoiceOver.
struct PersonAvatar: View {
    /// The account, `nil` for nobody in particular (the person symbol).
    let userID: UserID?
    /// The name the initial is taken from.
    let name: String?
    var diameter: CGFloat = 28
    /// The largest it grows with the text size.
    var maximumDiameter: CGFloat = 44

    @Environment(\.teamModel) private var team
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @State private var loaded: Loaded?

    private struct Request: Hashable {
        var user: UserID
        var version: Int?
        var pixels: Int
    }

    private struct Loaded {
        var request: Request
        var picture: AvatarPicture
    }

    private var size: CGFloat { min(diameter * scale, maximumDiameter) }

    /// What to load, `nil` when the account can have no picture to show.
    private var request: Request? {
        guard let team, let userID, team.mayHaveAvatar(userID) else { return nil }
        return Request(
            user: userID, version: team.avatarVersion(of: userID),
            pixels: AvatarDecoder.pixels(diameter: size, scale: displayScale))
    }

    var body: some View {
        let request = self.request
        let picture = request != nil && loaded?.request == request ? loaded?.picture : nil
        AvatarCircle(picture: picture, name: name, size: size)
            .task(id: request) {
                guard let request, let team else {
                    loaded = nil
                    return
                }
                guard let data = await team.avatar(of: request.user, version: request.version),
                    let picture = await AvatarDecoder.picture(from: data, maxPixelSize: request.pixels),
                    !Task.isCancelled
                else { return }
                loaded = Loaded(request: request, picture: picture)
            }
    }
}

extension EnvironmentValues {
    /// The signed-in account's own profile picture, decoded (issue #397); `nil` while
    /// there is none to show, and then the account's initial shows. The shells set it at
    /// their root (``SwiftUI/View/ownAvatar(from:)``), so the account button, Settings and
    /// Assigned to me draw the same picture without loading it again.
    @Entry var ownAvatarPicture: AvatarPicture? = nil
}

extension View {
    /// Decodes the picture of the account of `team` (``TeamModel/ownAvatar``) once for
    /// this view and everything in it, and again when the picture changes.
    func ownAvatar(from team: TeamModel) -> some View {
        modifier(OwnAvatarSource(team: team))
    }
}

/// Implements ``SwiftUI/View/ownAvatar(from:)``.
private struct OwnAvatarSource: ViewModifier {
    let team: TeamModel

    @Environment(\.displayScale) private var displayScale
    @State private var decoded: Decoded?

    private struct Decoded {
        var data: Data
        var picture: AvatarPicture
    }

    /// The largest the account's own picture is drawn: the Settings card at its largest.
    private static let largestDiameter: CGFloat = 80

    func body(content: Content) -> some View {
        let data = team.ownAvatar
        content
            .environment(\.ownAvatarPicture, data != nil && decoded?.data == data ? decoded?.picture : nil)
            .task(id: data) {
                guard let data else {
                    decoded = nil
                    return
                }
                let pixels = AvatarDecoder.pixels(diameter: Self.largestDiameter, scale: displayScale)
                guard let picture = await AvatarDecoder.picture(from: data, maxPixelSize: pixels), !Task.isCancelled
                else { return }
                decoded = Decoded(data: data, picture: picture)
            }
    }
}

/// The signed-in account in a circle (issue #397): its picture
/// (`EnvironmentValues.ownAvatarPicture`), else the initial of `name` on the accent.
struct OwnAvatar: View {
    let name: String?
    var diameter: CGFloat = 28
    /// The largest it grows with the text size.
    var maximumDiameter: CGFloat = 44

    @Environment(\.ownAvatarPicture) private var picture
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        AvatarCircle(picture: picture, name: name, size: min(diameter * scale, maximumDiameter), fill: .accent)
    }
}

/// The icon of Assigned to me (issue #397): the user's own picture when they have one,
/// else the person symbol the list had before.
struct AssignedToMeIcon: View {
    var diameter: CGFloat = 22

    @Environment(\.ownAvatarPicture) private var picture
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        if let picture {
            AvatarCircle(picture: picture, name: nil, size: min(diameter * scale, 34))
        } else {
            Image(systemName: "person.crop.circle")
                .foregroundStyle(.accentText)
        }
    }
}

/// The assignee at the trailing edge of a task row (issue #397, owner decision of
/// 2026-12-12): their picture or initial, small. Hidden from VoiceOver: the row's label
/// names the assignee ("Assigned to Alex", "Assigned to you").
///
/// 22 pt at the default text size, growing with the text up to 44 pt (issue #428): at 32
/// pt it stayed small beside a title three times its usual size and the metadata's
/// symbols. Not further, because its column takes its width from the title.
struct TaskRowAvatar: View {
    let avatar: TeamModel.RowAvatar

    /// The diameter at the default text size and the largest it grows to.
    static let diameter: CGFloat = 22
    static let maximumDiameter: CGFloat = 44

    var body: some View {
        PersonAvatar(
            userID: avatar.userID, name: avatar.name, diameter: Self.diameter, maximumDiameter: Self.maximumDiameter)
            .accessibilityHidden(true)
    }
}
