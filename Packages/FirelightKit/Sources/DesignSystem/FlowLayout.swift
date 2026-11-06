import SwiftUI

/// Lays views out left to right and wraps to a new line when one will not fit.
///
/// What a row of tags, genres or narrator names needs, and what a plain
/// `HStack` cannot do: the cast of a full-cast recording would run off the
/// screen on one line.
public struct FlowLayout: Layout {
    public var spacing: CGFloat
    public var lineSpacing: CGFloat

    public init(spacing: CGFloat = Spacing.s, lineSpacing: CGFloat = Spacing.s) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, in: width)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let widest = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, in: bounds.width) {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y),
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
            }
        }
    }

    struct Row {
        struct Item {
            let index: Int
            let x: CGFloat
            let size: CGSize
        }
        var items: [Item] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// The rows, computed from nothing but sizes, so it is the same for the
    /// measuring pass and the placing pass.
    func arrange(_ subviews: Subviews, in availableWidth: CGFloat) -> [Row] {
        Self.rows(
            sizes: subviews.map { $0.sizeThatFits(ProposedViewSize(width: availableWidth, height: nil)) },
            availableWidth: availableWidth, spacing: spacing, lineSpacing: lineSpacing
        )
    }

    /// Pure, and separate from the `Layout` plumbing so it can be tested.
    static func rows(sizes: [CGSize], availableWidth: CGFloat, spacing: CGFloat, lineSpacing: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        var x: CGFloat = 0
        var y: CGFloat = 0

        for (index, measured) in sizes.enumerated() {
            // One item wider than the line is clamped to it, not allowed to
            // push everything else off the edge.
            let size = CGSize(width: min(measured.width, availableWidth), height: measured.height)
            if !current.items.isEmpty, x + size.width > availableWidth {
                current.width = x - spacing
                rows.append(current)
                y += current.height + lineSpacing
                current = Row()
                x = 0
            }
            current.y = y
            current.items.append(Row.Item(index: index, x: x, size: size))
            current.height = max(current.height, size.height)
            x += size.width + spacing
        }
        if !current.items.isEmpty {
            current.width = x - spacing
            rows.append(current)
        }
        return rows
    }
}
