import AppKit
import ItemEngine
import ItemImages
import SwiftUI

@MainActor
public final class ShelfPanel: NSPanel {
    public convenience init<Content: View>(rootView: Content) {
        self.init(host: NSHostingController(rootView: rootView))
    }

    init(host: NSViewController) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        level = .statusBar
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        setPinned(false)
        contentViewController = host
    }

    func setPinned(_ pinned: Bool) {
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle,
                              pinned ? .canJoinAllSpaces : .moveToActiveSpace]
    }

    override public var canBecomeKey: Bool { true }
    override public var canBecomeMain: Bool { false }
}

@MainActor
protocol ShelfWindow: AnyObject {
    var hoverFrame: CGRect { get }
    func menuWindows() -> Set<CGWindowID>
    func render(_ view: IslandView, on geometry: MenuBarGeometry)
    func setPinned(_ pinned: Bool)
    func show(dismiss: @escaping @MainActor () -> Void, escape: @escaping @MainActor () -> Void,
              spaceChanged: @escaping @MainActor () -> Void)
    func hide()
    func hideImmediately()
    /// Calls `ready` once the cover stands at full width, before anything may move under it.
    func showAnchor(_ anchor: MenuAnchor, imageProvider: any ItemImageProvider,
                    ready: @escaping @MainActor () -> Void)
    func hideAnchor()
}

extension ShelfWindow {
    var hoverFrame: CGRect { .null }
    func menuWindows() -> Set<CGWindowID> { [] }
    func hideImmediately() { hide() }
    func showAnchor(_ anchor: MenuAnchor, imageProvider: any ItemImageProvider,
                    ready: @escaping @MainActor () -> Void) { ready() }
    func hideAnchor() {}
}

/// The ink can cross the Menu bar and cast a shadow outside the Shelf without
/// extending its mouse target. Both panels share the same screen and Spaces.
@MainActor private final class InkPanel: NSPanel {
    struct Presentation: View {
        let id: UUID
        var backdrop: IslandBackdrop
        var body: some View { backdrop.id(id) }
    }

    let host = NSHostingController<Presentation?>(rootView: nil)

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentViewController = host
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        setAccessibilityElement(false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func fit(_ body: CGRect, on geometry: MenuBarGeometry, animation: IslandMotion) {
        let bar = geometry.menuBarHeight
        let notch = geometry.notch
        let width = notch.map { $0.upperBound - $0.lowerBound }
        let center = notch.map { ($0.lowerBound + $0.upperBound) / 2 } ?? geometry.screenFrame.midX
        // Reserve room for the previous silhouette as the editor folds away.
        let previous = host.rootView == nil ? CGSize.zero : frame.size
        let canvas = CGSize(width: max(max(body.width, width ?? 0) + 32, previous.width),
                            height: max(body.height + bar + 20, previous.height))
        let bounds = CGRect(x: body.midX - canvas.width / 2, y: body.maxY + bar - canvas.height,
                            width: canvas.width, height: canvas.height)
        if frame != bounds { setFrame(bounds, display: false) }
        // Search results and newly wrapped rows need backing immediately.
        // On contraction the excess ink can spring back around the content.
        let oldSize = host.rootView?.backdrop.size ?? .zero
        let backdrop = IslandBackdrop(size: body.size, barHeight: bar, notchWidth: width,
                                      anchorX: center - bounds.minX,
                                      shrinking: body.width <= oldSize.width && body.height <= oldSize.height,
                                      selected: animation)
        host.rootView = Presentation(id: host.rootView?.id ?? UUID(), backdrop: backdrop)
    }
}

@MainActor
final class AppKitShelfWindow: ShelfWindow {
    var hoverFrame: CGRect { panel.frame }

    // Only consult window metadata when opening an item with the Shelf left up,
    // and again at a hover dismissal deadline. No titles or image capture.
    func menuWindows() -> Set<CGWindowID> {
        let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let level = CGWindowLevelForKey(.popUpMenuWindow)
        return Set(rows.compactMap { row in
            guard let layer = row[kCGWindowLayer as String] as? Int32, layer >= level else { return nil }
            return row[kCGWindowNumber as String] as? CGWindowID
        })
    }

    private struct Presentation: View {
        var island: IslandView
        let id: UUID
        let geometry: MenuBarGeometry
        let resize: (CGSize) -> Void
        var body: some View {
            island.id(id)
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
        }
    }

    private let host = NSHostingController<Presentation?>(rootView: nil)
    private let panel: ShelfPanel
    private let ink = InkPanel()
    private let anchor = MenuAnchorPanel()
    private var dismissal: Task<Void, Never>?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var spaceObserver: NSObjectProtocol?

    init() {
        host.sizingOptions = []
        panel = ShelfPanel(host: host)
        panel.acceptsMouseMovedEvents = true
        panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        ink.level = panel.level
    }

    func render(_ view: IslandView, on geometry: MenuBarGeometry) {
        if dismissal != nil { hideImmediately() }
        let openingSize = host.rootView == nil ? view.openingSize : nil
        let id = host.rootView?.id ?? UUID()
        host.rootView = Presentation(island: view, id: id, geometry: geometry) { [weak self] size in
            guard let self, let current = host.rootView, current.id == id, !current.island.closing else { return }
            resize(size, on: current.geometry)
        }
        let padding = 2 * ShelfLayout.inset
        let proposal = CGSize(width: view.limit.width + padding, height: view.limit.height + padding)
        let size = openingSize ?? host.sizeThatFits(in: proposal)
        resize(size, on: geometry)
    }

    private func resize(_ size: CGSize, on geometry: MenuBarGeometry) {
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? geometry.screenFrame.height
        let frame = ShelfLayout.panelFrame(on: geometry, primaryTop: primaryTop, size: size)
        ink.fit(frame, on: geometry, animation: host.rootView?.island.animation ?? .liquid)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
    }

    func setPinned(_ pinned: Bool) {
        panel.setPinned(pinned)
        ink.collectionBehavior = panel.collectionBehavior
    }

    func show(dismiss: @escaping @MainActor () -> Void, escape: @escaping @MainActor () -> Void,
              spaceChanged: @escaping @MainActor () -> Void) {
        panel.ignoresMouseEvents = false
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak panel] event in
            if event.type == .keyDown {
                if event.window === panel, event.keyCode == 53,
                   (panel?.firstResponder as? NSTextView)?.hasMarkedText() != true {
                    escape()
                    return nil
                }
            } else if event.window !== panel {
                dismiss()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in dismiss() }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { spaceChanged() } }
        // A nonactivating key panel receives Escape without a global keyboard monitor or AX grant.
        if case .peek = host.rootView?.island.content {
            panel.orderFrontRegardless()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        ink.order(.below, relativeTo: panel.windowNumber)
    }

    func hide() {
        guard panel.isVisible, dismissal == nil else { hideImmediately(); return }
        removeObservers()
        panel.ignoresMouseEvents = true
        panel.makeFirstResponder(nil)
        host.rootView?.island.closing = true
        ink.host.rootView?.backdrop.closing = true
        let motion = IslandMotion(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                  selected: host.rootView?.island.animation ?? .liquid)
        dismissal = Task { [weak self] in
            do {
                // Release keyboard focus as soon as the content has faded.
                try await Task.sleep(for: .milliseconds(85))
                try Task.checkCancellation()
                self?.panel.orderOut(nil)
                self?.host.rootView = nil
                try await Task.sleep(for: motion.closingDuration - .milliseconds(85))
                try Task.checkCancellation()
            } catch { return }
            self?.hideImmediately()
        }
    }

    func showAnchor(_ anchor: MenuAnchor, imageProvider: any ItemImageProvider,
                    ready: @escaping @MainActor () -> Void) {
        self.anchor.show(anchor, imageProvider: imageProvider, ready: ready)
    }

    func hideAnchor() { anchor.retract() }

    func hideImmediately() {
        dismissal?.cancel()
        dismissal = nil
        panel.orderOut(nil)
        ink.orderOut(nil)
        host.rootView = nil
        ink.host.rootView = nil
        removeObservers()
    }

    private func removeObservers() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        localMonitor = nil
        globalMonitor = nil
        spaceObserver = nil
    }

    isolated deinit { hideImmediately() }
}
