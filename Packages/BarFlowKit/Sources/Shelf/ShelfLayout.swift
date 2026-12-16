import CoreGraphics
import ItemEngine

/// Row indices refer to the original catalog projection. The same packing determines the
/// window width and the placement of the buttons, including an incomplete, centred last row.
struct ShelfRows: Equatable {
    let ranges: [Range<Int>]
    let width: CGFloat

    init(widths: [CGFloat], availableWidth: CGFloat, spacing: CGFloat) {
        var ranges: [Range<Int>] = []
        var rowStart = 0
        var rowWidth: CGFloat = 0
        var widest: CGFloat = 0
        let limit = max(0, availableWidth)
        for (index, width) in widths.enumerated() {
            let itemWidth = min(limit, max(0, width))
            if index > rowStart && rowWidth + spacing + itemWidth > limit {
                ranges.append(rowStart..<index)
                widest = max(widest, rowWidth)
                rowStart = index
                rowWidth = 0
            }
            rowWidth += (index == rowStart ? 0 : spacing) + itemWidth
        }
        if rowStart < widths.count { ranges.append(rowStart..<widths.count) }
        self.ranges = ranges
        width = max(widest, rowWidth)
    }
}

struct ShelfLayout {
    static let inset: CGFloat = 8
    static let spacing: CGFloat = 8
    static let resultCaptionHeight: CGFloat = 16
    static let capsuleSize = CGSize(width: 44, height: 32)
    static let preferredWidth: CGFloat = 9 * capsuleSize.width + 8 * spacing

    let rows: ShelfRows
    let limit: CGSize
    let rowsHeight: CGFloat

    init(count: Int, limit: CGSize) {
        rows = ShelfRows(widths: Array(repeating: Self.capsuleSize.width, count: count),
                         availableWidth: limit.width, spacing: Self.spacing)
        rowsHeight = CGFloat(rows.ranges.count) * Self.capsuleSize.height
            + CGFloat(max(0, rows.ranges.count - 1)) * Self.spacing
        self.limit = limit
    }

    var searchWidth: CGFloat { min(limit.width, max(256, rows.width)) }

    func availableRowsHeight(searching: Bool) -> CGFloat {
        let caption = searching ? Self.resultCaptionHeight + Self.spacing : 0
        return max(1, limit.height - Self.capsuleSize.height - Self.spacing - caption)
    }

    /// The search controls and at least one result line (or the empty message) appear on opening.
    var browsePanelSize: CGSize {
        let height = Self.capsuleSize.height + Self.spacing + max(Self.capsuleSize.height, rowsHeight)
        return CGSize(width: searchWidth + 2 * Self.inset, height: min(limit.height, height) + 2 * Self.inset)
    }

    static func contentLimit(on geometry: MenuBarGeometry) -> CGSize {
        CGSize(width: max(1, min(preferredWidth, geometry.screenFrame.width - 2 * inset)),
               height: max(1, geometry.screenFrame.height - geometry.menuBarHeight - 2 * inset))
    }

    /// The two global coordinate systems share the top edge of the primary display.
    /// The selected display can be left of, above, or below that origin.
    static func panelFrame(on geometry: MenuBarGeometry, primaryTop: CGFloat, size: CGSize) -> CGRect {
        let screen = geometry.screenFrame
        let center = geometry.notch.map { ($0.lowerBound + $0.upperBound) / 2 } ?? screen.midX
        let width = min(size.width, screen.width)
        let height = min(size.height, max(0, screen.height - geometry.menuBarHeight))
        let left = min(max(screen.minX, center - width / 2), screen.maxX - width)
        return CGRect(x: left, y: primaryTop - screen.minY - geometry.menuBarHeight - height,
                      width: width, height: height)
    }
}
