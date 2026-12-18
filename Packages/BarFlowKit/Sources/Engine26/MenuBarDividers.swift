import AppKit
import ItemEngine

struct DividerFrames: Sendable {
    let far: CGRect
    let near: CGRect
    var windows: [MenuBarWindow] = []
    var resized = false
    /// The near divider's length as set; `near.width` matches it once AppKit has laid it out.
    var nearLength: CGFloat? = nil
    var measuredLength: CGFloat { nearLength ?? near.width }

    /// The dividers' real windows, which include the item spacing around the buttons. Drops
    /// must aim at these: at the button edge + 6 the cursor sat 14 pt inside the near
    /// divider's window and the dragged item crossed it (live run 12).
    var nearWindow: CGRect { windows.count == 2 ? windows[1].frame : near }
    var farWindow: CGRect { windows.count == 2 ? windows[0].frame : far }
}

/// What a divider read does to the near divider's length. Only operations change it: a refresh
/// that resized it fed back on itself on device (each reshuffle moved the edge it measured).
enum NearDividerLength: Sendable, Equatable {
    /// Measure only.
    case keep
    /// A fixed width a ⌘-press can hit.
    case grip
    /// A trial length or the previous length during rollback.
    case exactly(CGFloat)
}

protocol MenuBarDividers: Sendable {
    /// Measures the actual divider edges; changes the near divider's length only as asked.
    /// Discovery can supply its complete window sample. Operations always measure afresh.
    @MainActor func frames(fitting geometry: MenuBarGeometry, near: NearDividerLength,
                           sample: [MenuBarWindow]?) -> DividerFrames?
    /// The requested length can differ from the real button width (10000 became 5000).
    @MainActor var farLength: CGFloat? { get }
    @MainActor func setFar(length: CGFloat) -> Bool
    @MainActor func didVerifyFixedLength()
}

extension MenuBarDividers {
    @MainActor func frames(fitting geometry: MenuBarGeometry, near: NearDividerLength = .keep) -> DividerFrames? {
        frames(fitting: geometry, near: near, sample: nil)
    }
}

@MainActor final class MacMenuBarDividers: MenuBarDividers {
    nonisolated static let nearName = "BarFlow.divider.near"
    nonisolated static let farName = "BarFlow.divider.far"
    private static let migratedKey = "BarFlow.divider.far.fixedLengthVerified"

    // AppKit inserts new items to the left. Retain both for the lifetime of the engine.
    private var items: (near: NSStatusItem, far: NSStatusItem)?

    /// A divider's real window. On macOS 26 Control Centre hosts every Menu bar item window, and
    /// the app's own NSWindow is a proxy: its windowNumber (2^32 on 26.6) names nothing, and after
    /// a resize its frame is wrong (AppKit grows it to the right; on screen it grows to the left).
    /// The real window keeps its ID across resizes, so it is matched once, at rest, and then read by ID.
    private struct RealWindow { let id: CGWindowID; let inset: CGFloat }
    private var real: (near: RealWindow?, far: RealWindow?) = (nil, nil)
    private var hasResizedNear = false

    var windowMatch: (ids: (far: CGWindowID, near: CGWindowID), inset: CGFloat)? {
        guard let far = real.far, let near = real.near else { return nil }
        return ((far.id, near.id), near.inset)
    }

    nonisolated init() {}

    private func makeItem(_ name: String, width: CGFloat) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: width)
        item.autosaveName = name
        item.button?.setAccessibilityIdentifier(name)
        item.button?.setAccessibilityLabel(name)
        return item
    }

    private func proxyFrame(of item: NSStatusItem) -> CGRect? {
        guard let button = item.button, let window = button.window, let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Picks a divider's real window by width, which the proxy reports correctly, and breaks ties
    /// by distance to the proxy, whose position can be stale (after a resize, or when neighbours
    /// come and go). The far divider is the only window this wide; the near one is as wide as its
    /// length plus the item spacing, which the far divider shows.
    nonisolated static func window(width: ClosedRange<CGFloat>, near proxy: CGRect, in windows: [MenuBarWindow],
                                   excluding excluded: CGWindowID? = nil) -> MenuBarWindow? {
        // Only real Menu bar item windows: some apps park other layer-25 windows (Magnet keeps a
        // 0×0 one at the bottom of the screen and a full-screen one at the top), and no item is
        // taller than the bar.
        windows.filter { $0.layer == 25 && $0.id != excluded && width.contains($0.frame.width)
            && $0.frame.minY < 8 && (20...60).contains($0.frame.height) }
            .min { abs($0.frame.midX - proxy.midX) < abs($1.frame.midX - proxy.midX) }
    }

    // At launch the zero-length window can still be growing (12 pt at the
    // first match, 16 pt at rest). Freeze the inset before the first write:
    // later differences may be a pending resize, including during rollback.
    nonisolated static func nearInset(windowWidth: CGFloat, matched: CGFloat, hasResized: Bool) -> CGFloat {
        guard !hasResized, (4...24).contains(windowWidth) else { return matched }
        return windowWidth / 2
    }

    func frames(fitting geometry: MenuBarGeometry, near request: NearDividerLength,
                sample: [MenuBarWindow]?) -> DividerFrames? {
        // A sample taken before creation cannot contain the new windows.
        let existing = items == nil ? nil : sample
        if items == nil {
            // A saved position predating fixed-length parking must first be
            // observed at its old length so we can compare the window order.
            let defaults = UserDefaults.standard
            let migrating = defaults.object(forKey: "NSStatusItem Preferred Position \(Self.farName)") != nil
                && !defaults.bool(forKey: Self.migratedKey)
            let length = migrating ? FarDivider.legacyLength : FarDivider.restingLength(
                on: geometry, nearX: geometry.notch?.upperBound ?? geometry.screenFrame.maxX,
                spacing: 16, leftmostX: geometry.screenFrame.minX)
            let near = makeItem(Self.nearName, width: 0)
            items = (near, makeItem(Self.farName, width: length))
        }
        guard let (near, far) = items else { return nil }
        let list = existing ?? MacMenuBarSystem.windows(onScreenOnly: false)
        var farReal = real.far.flatMap { cached in list.contains { $0.id == cached.id } ? cached : nil }
        // Until AppKit lays a new item out, its proxy sits at the bottom of the screen.
        func laidOut(_ proxy: CGRect?) -> CGRect? { proxy.flatMap { $0.minY < 40 ? $0 : nil } }
        if farReal == nil, let proxy = laidOut(proxyFrame(of: far)),
           let window = Self.window(width: 1000...CGFloat.greatestFiniteMagnitude, near: proxy, in: list) {
            // Its inset is replaced by the near divider's, measured where the length is exact.
            farReal = RealWindow(id: window.id, inset: 0)
            engineLog.notice("dividers: far is window \(window.id) \(String(describing: window.frame), privacy: .public) (proxy \(String(describing: proxy), privacy: .public))")
        }
        var nearReal = real.near.flatMap { cached in list.contains { $0.id == cached.id } ? cached : nil }
        if nearReal == nil, let farReal, let proxy = laidOut(proxyFrame(of: near)) {
            // As wide as its length plus the item spacing (4–24 pt across spacing presets).
            if let window = Self.window(width: (near.length + 4)...(near.length + 24), near: proxy, in: list, excluding: farReal.id) {
                nearReal = RealWindow(id: window.id, inset: (window.frame.width - near.length) / 2)
                engineLog.notice("dividers: near is window \(window.id) \(String(describing: window.frame), privacy: .public) (proxy \(String(describing: proxy), privacy: .public), length \(near.length))")
            }
        }
        guard let farReal, let nearReal, let farWindow = list.first(where: { $0.id == farReal.id }),
              let nearWindow = list.first(where: { $0.id == nearReal.id }) else {
            engineLog.notice("dividers: no real window yet (near \(String(describing: self.proxyFrame(of: near)), privacy: .public) far \(String(describing: self.proxyFrame(of: far)), privacy: .public))")
            return nil
        }
        let inset = Self.nearInset(windowWidth: nearWindow.frame.width, matched: nearReal.inset,
                                   hasResized: hasResizedNear)
        // Every item has the same spacing; the near divider's (exact, small) length measures it.
        let farButton = farWindow.frame.insetBy(dx: inset, dy: 0)
        let nearButton = nearWindow.frame.insetBy(dx: inset, dy: 0)
        real = (RealWindow(id: nearReal.id, inset: inset), farReal)
        let length: CGFloat
        switch request {
        case .keep: length = near.length
        // A ⌘-press needs something to hit: a 0 or 4 pt divider was never grabbed on device.
        case .grip: length = Self.gripLength
        case .exactly(let requested): length = max(0, requested)
        }
        let resized = abs(length - near.length) > 0.5
        if resized {
            engineLog.notice("dividers: near length \(near.length) -> \(length) (\(String(describing: request), privacy: .public), right edge \(nearButton.maxX), window \(String(describing: nearWindow.frame), privacy: .public))")
            hasResizedNear = true
            near.length = length
        }
        return DividerFrames(far: farButton, near: nearButton, windows: [farWindow, nearWindow], resized: resized,
                             nearLength: near.length)
    }

    nonisolated static let gripLength: CGFloat = 24
    var farLength: CGFloat? { items?.far.length }

    func didVerifyFixedLength() {
        if !UserDefaults.standard.bool(forKey: Self.migratedKey) {
            UserDefaults.standard.set(true, forKey: Self.migratedKey)
        }
    }

    func setFar(length: CGFloat) -> Bool {
        guard let far = items?.far else { return false }
        guard abs(far.length - length) > 0.5 else { return false }
        engineLog.notice("dividers: far length \(far.length) -> \(length)")
        far.length = length
        return true
    }
}
