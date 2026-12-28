import SwiftUI

/// Places children left-to-right and wraps to a new row when the next child would overflow the proposed width, so
/// chips and buttons of any length stay whole on iPhone widths.
struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(subviews: subviews, maxWidth: maxWidth)
        let height = rows.reduce(0) { acc, row in
            let rowHeight = row.map(\.size.height).max() ?? 0
            return acc + rowHeight
        } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let width = rows.map { row in
            row.reduce(0) { $0 + $1.size.width } + CGFloat(max(0, row.count - 1)) * spacing
        }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        let rows = computeRows(subviews: subviews, maxWidth: maxWidth)
        var y = bounds.minY
        for row in rows {
            let rowHeight = row.map(\.size.height).max() ?? 0
            var x = bounds.minX
            for entry in row {
                subviews[entry.index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(entry.size)
                )
                x += entry.size.width + spacing
            }
            y += rowHeight + lineSpacing
        }
    }

    private struct Entry {
        let index: Int
        let size: CGSize
    }

    private func computeRows(subviews: Subviews, maxWidth: CGFloat) -> [[Entry]] {
        var rows: [[Entry]] = [[]]
        var currentRowWidth: CGFloat = 0
        for (i, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(.unspecified)
            let neededWidth = size.width + (rows[rows.count - 1].isEmpty ? 0 : spacing)
            if currentRowWidth + neededWidth > maxWidth, !rows[rows.count - 1].isEmpty {
                rows.append([])
                currentRowWidth = 0
            }
            rows[rows.count - 1].append(Entry(index: i, size: size))
            currentRowWidth += size.width + (rows[rows.count - 1].count > 1 ? spacing : 0)
        }
        return rows
    }
}
