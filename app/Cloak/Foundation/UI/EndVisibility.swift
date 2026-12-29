import SwiftUI

extension View {
    /// Says whether the end of this view is inside the visible part of what scrolls it, a ``VisiblePart``: at first,
    /// at each change, and when the view goes. A list builds rows before they can be seen, so their appearing says
    /// nothing.
    func onEndVisibilityChange(perform report: @escaping @MainActor (Bool) -> Void) -> some View {
        modifier(EndVisibility(report: report))
    }
}

/// Marks its content as something that scrolls, so that what is in it can tell whether the user sees it. Measured on
/// the window, because a `List` keeps named coordinate spaces from its rows.
struct VisiblePart<Content: View>: View {
    @ViewBuilder let content: Content
    /// From its top to its bottom.
    @State private var heights: ClosedRange<CGFloat>?

    var body: some View {
        content
            .environment(\.visibleHeights, heights)
            .background(GeometryReader { part in
                let frame = part.frame(in: .global)
                Color.clear.onChange(of: frame.minY...frame.maxY, initial: true) { heights = $1 }
            })
    }
}

private struct EndVisibility: ViewModifier {
    /// So much of the end must show, about a line of large text.
    private static let end: CGFloat = 40

    let report: @MainActor (Bool) -> Void
    @Environment(\.visibleHeights) private var visible

    func body(content: Content) -> some View {
        content.background(GeometryReader { view in
            let isVisible = isEndVisible(at: view.frame(in: .global))
            Color.clear
                .onAppear { report(isVisible) }
                .onChange(of: isVisible) { report($1) }
                .onDisappear { report(false) }
        })
    }

    private func isEndVisible(at frame: CGRect) -> Bool {
        guard let visible else { return false }
        // Half a point for rounding.
        return frame.maxY <= visible.upperBound + 0.5
            && max(frame.minY, frame.maxY - Self.end) >= visible.lowerBound - 0.5
    }
}

private struct VisibleHeightsKey: EnvironmentKey {
    static let defaultValue: ClosedRange<CGFloat>? = nil
}

private extension EnvironmentValues {
    var visibleHeights: ClosedRange<CGFloat>? {
        get { self[VisibleHeightsKey.self] }
        set { self[VisibleHeightsKey.self] = newValue }
    }
}
