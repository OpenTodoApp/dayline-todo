import SwiftUI

/// Status banners above content that they can't scroll with: a list with a fixed top, an
/// empty state, the timeline's hours. (Above a task list's rows they are the list's first
/// section and need none of this.)
///
/// As tall as the banners, up to a share of the height the views beside it in the stack leave
/// free; beyond that they scroll, like ``EncryptedSyncPausedBanner``. So a long text (large
/// text, a short window) never pushes its own button or the content off the screen. There is
/// one copy of the banners, so a sheet opened from one stays open when the height changes.
///
/// Only for banners that show: without any it would still be a scroll view.
struct PinnedStatusBanners<Banners: View>: View {
    @ViewBuilder let banners: () -> Banners

    @Environment(\.dynamicTypeSize) private var typeSize

    /// The most the banners take. At the standard text sizes the short ones show whole, also on
    /// an iPhone on its side; at the accessibility sizes the content's rows need as much.
    static func maximumShare(at typeSize: DynamicTypeSize) -> CGFloat {
        typeSize.isAccessibilitySize ? 0.5 : 0.75
    }

    var body: some View {
        PinnedBannersLayout(maximumShare: Self.maximumShare(at: typeSize)) {
            ScrollView {
                VStack(spacing: 0) { banners() }
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            // More of the banners is below: the indicator says so when it appears.
            .scrollIndicatorsFlash(onAppear: true)
        }
        // Asked before the content, so the stack offers all the height the content can spare.
        .layoutPriority(1)
    }
}

/// Keeps the scroll view at its content's height until that is more than its share of the
/// height it is offered. Without an offer (in a page that scrolls) it is as tall as its content.
private struct PinnedBannersLayout: Layout {
    let maximumShare: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let wanted = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        guard let offered = proposal.height else { return wanted }
        return CGSize(width: wanted.width, height: min(wanted.height, offered * maximumShare))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// Offers its content the same height each time. A bar and a flexible frame ask their content a second
/// time with the height it has just taken, and ``PinnedStatusBanners`` would take its share of that again:
/// cut off beside free room.
private struct PinnedHeaderLayout: Layout {
    /// `nil` passes on what is offered.
    let height: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: offer(proposal))
    }

    private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: height ?? proposal.height)
    }
}

private struct PinnedHeader<Header: View>: ViewModifier {
    let isPinned: Bool
    let header: () -> Header

    /// The page's height, with the header.
    @State private var height: CGFloat?

    func body(content: Content) -> some View {
        content
            .safeAreaBar(edge: .top, spacing: 0) {
                if isPinned {
                    PinnedHeaderLayout(height: height) { header() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                height = $0
            }
    }
}

extension View {
    /// Keeps `header` above a page that scrolls, if `isPinned`. It is a stack that can have
    /// ``PinnedStatusBanners`` in it: they get their share of what its other views leave of the page.
    func pinnedHeader<Header: View>(
        isPinned: Bool = true, @ViewBuilder _ header: @escaping () -> Header
    ) -> some View {
        modifier(PinnedHeader(isPinned: isPinned, header: header))
    }

    /// Scrolls an empty state that is taller than the room below the banners, as ``EmptyState``
    /// does by itself. It then gives way to ``PinnedStatusBanners`` instead of being cut off.
    func scrollsWhenTooTall() -> some View {
        ViewThatFits(in: .vertical) {
            self
            ScrollView { self.frame(maxWidth: .infinity) }
        }
    }
}
