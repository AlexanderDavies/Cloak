import SwiftUI

/// A screen's list with short lines under it about what the user should know. The lines take the room they need, up to
/// a part of the height that leaves the list usable; beyond that they scroll, the first one showing. Without lines
/// there is no scroll view, because even an empty one lies over the bottom of the list and takes its touches.
/// Shared UI (Foundation level), so any feature can show it without depending on another.
struct ListWithLinesView<Content: View, Lines: View>: View {
    /// Whether `lines` has any. The list stays the same view, where it was scrolled to, when this changes.
    let hasLines: Bool
    @ViewBuilder let list: Content
    @ViewBuilder let lines: Lines

    var body: some View {
        ListAboveLines {
            VisiblePart { VStack(spacing: 0) { list } }
            if hasLines {
                VisiblePart {
                    ScrollView {
                        VStack(spacing: 0) { lines }.frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
    }
}

private struct ListAboveLines: Layout {
    private static let largestPart: CGFloat = 0.6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        // Without a height a scroll view takes that of its content.
        let needed = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        let lines = min(needed, bounds.height * Self.largestPart)
        subviews[0].place(
            at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height - lines))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY - lines),
            proposal: ProposedViewSize(width: bounds.width, height: lines))
    }
}

#Preview("Fits") {
    ListWithLinesView(hasLines: true) {
        List { Text(verbatim: "Row") }
    } lines: {
        ProblemTextView(text: Text(verbatim: "Something went wrong."))
    }
}

#Preview("Scrolls, dark") {
    ListWithLinesView(hasLines: true) {
        List { Text(verbatim: "Row") }
    } lines: {
        ForEach(0..<8, id: \.self) { _ in ProblemTextView(text: Text(verbatim: "Something went wrong.")) }
    }
    .environment(\.dynamicTypeSize, .accessibility5)
    .preferredColorScheme(.dark)
}
