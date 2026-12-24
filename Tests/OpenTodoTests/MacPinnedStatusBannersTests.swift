#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// Two notices that stay after a server restore (issue #81) above the Mac's Projects, in the
/// smallest main window: 480 by 360 points, less its title bar, without a sidebar, with the
/// narrowest one and with the usual one. Laid out without a window.
@Suite("Pinned status banners on the Mac")
@MainActor
struct MacPinnedStatusBannersTests {
    private nonisolated static let sizes = [480, 300, 232].map { CGSize(width: $0, height: 308) }

    @Test(
        "Every notice's Dismiss can be scrolled to in the smallest window", arguments: sizes, ["en", "de", "ru"])
    func dismiss(size: CGSize, language: String) async throws {
        for projects in [[], [Project(id: "garden", name: "Garden")]] {
            let repository = FixtureRepository(projects: projects, tasks: [])
            await repository.simulateRestoreAccessLoss(
                RestoreAccessNotice(id: UUID(), hasUnconfirmedOwnership: true, hasRemovedProjects: true))
            await repository.simulateStoppedMove(StoppedMoveNotice(id: UUID()))
            let lists = TaskLists(repository: repository)
            let run = Task { await lists.run() }
            defer { run.cancel() }
            try #require(
                await eventually {
                    lists.status.restoreAccessNotice != nil && lists.status.stoppedMoveNotice != nil
                        && lists.projects.phase == (projects.isEmpty ? .empty : .content)
                })

            let host = NSHostingView(
                rootView: ProjectOverviewScreen(
                    lists: lists, editor: .constant(nil), deletion: .constant(nil), sectionsProject: .constant(nil),
                    failure: .constant(nil), onOpen: { _ in }
                )
                .buttonStyle(MarkedButtonStyle())
                .environment(\.locale, Locale(identifier: language))
                .frame(width: size.width, height: size.height))
            host.frame = CGRect(origin: .zero, size: size)
            #expect(await eventually { buttons(in: host).count >= 2 })
            #expect(await eventually { buttons(in: host).allSatisfy(\.isReachable) }, "\(buttons(in: host))")
        }
    }

    /// The buttons, and whether each shows whole, once it is scrolled to where it is in a scroll view.
    private func buttons(in host: NSView) -> [(frame: CGRect, isReachable: Bool)] {
        host.layoutSubtreeIfNeeded()
        return markers(in: host).map { marker in
            let frame = marker.convert(marker.bounds, to: host)
            guard let scrollView = marker.enclosingScrollView else {
                return (frame, host.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame))
            }
            let visible = scrollView.convert(scrollView.bounds, to: host).intersection(host.bounds)
            return (frame, visible.height >= frame.height)
        }
    }

    private func markers(in view: NSView) -> [MarkerView] {
        (view as? MarkerView).map { [$0] } ?? view.subviews.flatMap { markers(in: $0) }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

/// The usual button, with a view behind it that says where it is.
private struct MarkedButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.automatic)
            .background(Marker())
    }
}

private struct Marker: NSViewRepresentable {
    func makeNSView(context: Context) -> MarkerView { MarkerView() }
    func updateNSView(_ nsView: MarkerView, context: Context) {}
}

private final class MarkerView: NSView {}
#endif
