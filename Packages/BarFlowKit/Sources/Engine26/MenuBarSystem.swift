import AppKit
import ApplicationServices

protocol MenuBarSystem: Sendable {
    func input() async -> CatalogInput
    func windows(withIDs ids: [CGWindowID]) -> [MenuBarWindow]
    /// nil means the app failed to reply. An empty array is a successful read.
    func children(of app: MenuBarApp) async -> [ReadChild]?
    func hasAccessibility() -> Bool
    func menuWindows() -> [MenuBarWindow]
}

extension MenuBarSystem {
    func menuWindowIDs() -> Set<CGWindowID> {
        Set(menuWindows().lazy.filter(\.isOpenedByItem).map(\.id))
    }
}

struct MacMenuBarSystem: MenuBarSystem {
    let dividers: MacMenuBarDividers

    func hasAccessibility() -> Bool { AXIsProcessTrusted() }

    func input() async -> CatalogInput {
        let trusted = hasAccessibility()
        let match = await dividers.windowMatch
        let windows = Self.windows(onScreenOnly: false)
        let apps = trusted ? NSWorkspace.shared.runningApplications.compactMap { app -> MenuBarApp? in
            // BarFlow's own icon is never arranged: it stays next to Control Centre.
            guard let bundle = app.bundleIdentifier, !app.isTerminated,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
            return MenuBarApp(pid: app.processIdentifier, bundleID: bundle, name: app.localizedName ?? bundle)
        } : []
        return await CatalogInput(apps: apps, screens: Self.screens(), windows: windows, trusted: trusted,
                                  dividerIDs: match?.ids, dividerInset: match?.inset ?? 0)
    }

    @MainActor private static func screens() -> [MenuBarScreen] {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return [] }
        return screens.map { screen in
            let frame = screen.frame
            var notch: ClosedRange<CGFloat>?
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
               left.maxX < right.minX {
                notch = left.maxX...right.minX
            }
            // visibleFrame can include the Menu bar when auto-hide is enabled.
            let barHeight = max(frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top, NSStatusBar.system.thickness)
            return MenuBarScreen(frame: CGRect(x: frame.minX, y: top - frame.maxY,
                                               width: frame.width, height: frame.height),
                                 notch: notch, barHeight: barHeight)
        }
    }

    func menuWindows() -> [MenuBarWindow] {
        Self.windows(onScreenOnly: true)
    }

    /// Diagnostics only: every on-screen window of these apps, any layer, so a click whose result
    /// the open check missed shows in the log what it did open.
    static func onScreenWindows(of pids: Set<pid_t>) -> String {
        let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.compactMap { row -> String? in
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return "\(row[kCGWindowNumber as String] ?? "?") layer \(row[kCGWindowLayer as String] ?? "?") \(frame)"
        }.joined(separator: ", ")
    }

    static func windows(onScreenOnly: Bool) -> [MenuBarWindow] {
        let options: CGWindowListOption = onScreenOnly ? .optionOnScreenOnly : .optionAll
        return decode(rows: CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? [],
                      onScreenOnly: onScreenOnly)
    }

    func windows(withIDs ids: [CGWindowID]) -> [MenuBarWindow] {
        guard !ids.isEmpty else { return [] }
        // Quartz takes integer IDs in pointer-sized slots, without CF object callbacks.
        var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let array = CFArrayCreate(nil, &values, ids.count, nil)
        return Self.decode(rows: CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] ?? [],
                           onScreenOnly: false)
    }

    /// On-screen rows are what a click may have opened: menus (101) and the window-style panels
    /// SwiftUI extras show at the status level (25, Vorssaint on 2026-12-18), which
    /// `MenuBarWindow.isOpenedByItem` tells apart from the items by their place.
    static func decode(rows: [[String: Any]], onScreenOnly: Bool) -> [MenuBarWindow] {
        rows.compactMap { row in
            guard let layer = row[kCGWindowLayer as String] as? Int,
                  onScreenOnly ? layer >= 25 : (layer == 24 || layer == 25),
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return MenuBarWindow(id: id, pid: pid, layer: layer, frame: frame,
                                 onScreen: onScreenOnly || row[kCGWindowIsOnscreen as String] as? Bool == true)
        }
    }

    func children(of app: MenuBarApp) async -> [ReadChild]? {
        await withCheckedContinuation { reply in
            DispatchQueue.global(qos: .utility).async {
                reply.resume(returning: Self.readChildren(pid: app.pid))
            }
        }
    }

    private static func readChildren(pid: pid_t) -> [ReadChild]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &value)
        switch result {
        case .attributeUnsupported, .noValue, .notImplemented: return []
        case .success: break
        default: return nil
        }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let bar = value as! AXUIElement
        AXUIElementSetMessagingTimeout(bar, 0.25)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &children) == .success,
              let elements = children as? [AXUIElement] else { return nil }

        let attributes = [kAXPositionAttribute, kAXSizeAttribute, kAXIdentifierAttribute,
                          kAXTitleAttribute, kAXDescriptionAttribute] as CFArray
        var records: [ReadChild] = []
        for (index, element) in elements.enumerated() {
            AXUIElementSetMessagingTimeout(element, 0.25)
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
                  let fields = values as? [AnyObject], fields.count == 5 else { return nil }
            var origin = CGPoint.zero
            var size = CGSize.zero
            guard CFGetTypeID(fields[0]) == AXValueGetTypeID(), CFGetTypeID(fields[1]) == AXValueGetTypeID(),
                  AXValueGetValue(fields[0] as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(fields[1] as! AXValue, .cgSize, &size),
                  size.width > 0, size.height > 0 else { continue }
            let title = [fields[3], fields[4]].compactMap { $0 as? String }.first { !$0.isEmpty }
            let record = MenuBarChild(index: index, identifier: fields[2] as? String, title: title,
                                      frame: CGRect(origin: origin, size: size))
            if record.isDivider(owner: pid, enginePID: ProcessInfo.processInfo.processIdentifier) { continue }
            let target = PressTarget(element: element)
            records.append(ReadChild(record: record) {
                target.press()
            })
        }
        return records
    }
}

/// The AX proxy has no Swift Sendable annotation. Its timeout and attributes are set up
/// on the reader queue before publication. Its only subsequent use is the background press.
private struct PressTarget: @unchecked Sendable {
    let element: AXUIElement

    func press() -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }
}
