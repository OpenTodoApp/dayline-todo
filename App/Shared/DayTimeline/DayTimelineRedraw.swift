import SwiftUI

extension View where Self: Equatable {
    /// Draws the view again only when it is no longer equal to the one shown.
    ///
    /// Not `equatable()`: SwiftUI asks `==` only once it has worked out the view's type, which it does in
    /// the background after the first drawing, and on a busy device that takes seconds. Until then it
    /// compares bytes, and a view with a closure or a list is new every time. This doesn't wait for that.
    func redrawnWhenChanged() -> some View { DayTimelineRedraw(latest: self) }
}

private struct DayTimelineRedraw<Content: View & Equatable>: View {
    let latest: Content
    /// Not observed: only `body` reads and changes it.
    @State private var last = DayTimelineLastDrawing<Content>()

    var body: some View { DayTimelineDrawing(content: content) }

    /// The one from before while it is equal to the latest.
    private var content: DayTimelineReference<Content> {
        if let content = last.content, content.view == latest { return content }
        let content = DayTimelineReference(latest)
        last.content = content
        return content
    }
}

private final class DayTimelineLastDrawing<Content> {
    var content: DayTimelineReference<Content>?
}

private final class DayTimelineReference<Content> {
    let view: Content

    init(_ view: Content) { self.view = view }
}

/// Nothing but a reference: the same one has the same bytes.
private struct DayTimelineDrawing<Content: View>: View {
    let content: DayTimelineReference<Content>

    var body: some View { content.view }
}
