import CoreGraphics
import ItemEngine

enum FarDivider {
    static let length: CGFloat = 1500
    static let legacyLength: CGFloat = 10_000

    /// The midpoint is farthest left with a full notch. The left edge is
    /// farthest right with an empty notch, including any gap before the near
    /// window. Work in global coordinates, including displays to the left.
    static func restingLength(on geometry: MenuBarGeometry, nearX: CGFloat, spacing: CGFloat,
                              leftmostX: CGFloat) -> CGFloat {
        let screen = geometry.screenFrame
        guard (0...24).contains(spacing), let notch = geometry.notch, screen.minX <= notch.lowerBound,
              notch.upperBound <= screen.maxX, nearX <= screen.maxX else { return legacyLength }
        let width = length + spacing
        let first = notch.lowerBound - NotchEdge.tolerance
        let last = max(notch.upperBound, nearX)
        guard first - width / 2 > screen.minX + 8,
              last - width < leftmostX - NotchEdge.tolerance else { return legacyLength }
        return length
    }

    /// Include the space the near button can give back when a fit rolls
    /// back to zero. A near resize alone must not change the far length.
    static func restingLength(on geometry: MenuBarGeometry, near: CGRect, spacing: CGFloat,
                              leftmostX: CGFloat) -> CGFloat {
        restingLength(on: geometry, nearX: max(near.minX, near.maxX - spacing), spacing: spacing, leftmostX: leftmostX)
    }

    /// At x771 the measured 1516 pt window has only 13 pt of usable
    /// left half. Keep the 8 pt screen inset and relax the midpoint inset.
    static func drop(in window: CGRect, on screen: CGRect) -> CGPoint? {
        let lower = max(window.minX, screen.minX) + 8
        guard window.minX < screen.minX, lower < window.midX, window.midX < screen.maxX else { return nil }
        let x = min(screen.minX + 60, max(lower, window.midX - 16))
        let point = CGPoint(x: x, y: window.midY)
        guard screen.contains(point), window.contains(point), x < window.midX else { return nil }
        return point
    }
}

extension DividerFrames {
    func canParkDirectly(on geometry: MenuBarGeometry, input: CatalogInput?) -> Bool {
        let spacing = farWindow.width - FarDivider.length
        let left = input?.leftmostX(on: geometry) ?? geometry.screenFrame.minX
        return windows.count == 2 && farWindow.minX < left
            && FarDivider.restingLength(on: geometry, near: nearWindow, spacing: spacing, leftmostX: left) == FarDivider.length
            && FarDivider.drop(in: farWindow, on: geometry.screenFrame) != nil
    }
}

extension CatalogInput {
    func leftmostX(on geometry: MenuBarGeometry) -> CGFloat {
        let bar = geometry.screenFrame.minY..<(geometry.screenFrame.minY + geometry.menuBarHeight)
        return screens.filter { bar.overlaps($0.frame.minY..<$0.frame.maxY) }
            .map(\.frame.minX).min() ?? geometry.screenFrame.minX
    }

    /// Compare IDs, including unnamed items and both dividers. WindowServer
    /// lists the windows in stacking order, which can change during a resize.
    var menuBarOrder: [CGWindowID] {
        guard let row = dividerWindows?.near else { return [] }
        return sampledWindows.filter {
            $0.layer == 25 && $0.frame.minY == row.minY && $0.frame.height == row.height && $0.frame.width > 0
        }.sorted { $0.frame.minX < $1.frame.minX }.map(\.id)
    }

    /// Parking order is immaterial, but growth must not swallow a right
    /// neighbour or exchange two windows on the way back.
    var orderFromFar: ArraySlice<CGWindowID> {
        menuBarOrder.drop(while: { $0 != dividerIDs?.far })
    }
}
