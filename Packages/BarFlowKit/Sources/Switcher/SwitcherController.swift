import AppKit
import BartopStore
import ItemIdentity
import SwiftUI

/// The app shell forwards the chord state (including loss of either modifier)
/// and semantic inputs. Only the commit callback requests an arrangement change.
@MainActor
public final class SwitcherController {
    private var session: SwitcherSession
    private var bartops: [Bartop]
    private var itemImages: [ItemKey: CGImage]
    private let onCommit: (UUID) -> Void
    private let clock = ContinuousClock()
    private var fallback: Task<Void, Never>?
    private var pillTimeout: Task<Void, Never>?
    private var panel: SwitcherPanel?

    public init(bartops: [Bartop], activeID: UUID?, itemImages: [ItemKey: CGImage] = [:],
                onCommit: @escaping (UUID) -> Void) {
        self.bartops = bartops
        self.itemImages = itemImages
        self.onCommit = onCommit
        session = SwitcherSession(bartopIDs: bartops.map(\.id), activeID: activeID)
    }

    isolated deinit {
        fallback?.cancel()
        pillTimeout?.cancel()
        panel?.orderOut(nil)
    }

    public func update(bartops: [Bartop], activeID: UUID?, itemImages: [ItemKey: CGImage]) {
        self.bartops = bartops
        self.itemImages = itemImages
        let effects = session.update(bartopIDs: bartops.map(\.id), activeID: activeID)
        apply(effects)
        if let index = session.highlightedIndex { displayCards(highlighting: index) }
    }

    public func handle(_ input: SwitcherSession.Input) {
        let previousDeadline = session.commitDeadline
        let effects = session.handle(input, at: clock.now)
        if session.commitDeadline != previousDeadline { scheduleFallback() }
        apply(effects)
    }

    private func scheduleFallback() {
        fallback?.cancel()
        fallback = nil
        guard let deadline = session.commitDeadline else { return }
        fallback = Task { [weak self, clock] in
            do { try await clock.sleep(until: deadline) } catch { return }
            guard !Task.isCancelled else { return }
            self?.handle(.tick)
        }
    }

    private func apply(_ effects: [SwitcherSession.Effect]) {
        var chosen: UUID?
        for effect in effects {
            switch effect {
            case .show(let index):
                dismissPanel()
                displayCards(highlighting: index)
            case .highlight(let index):
                displayCards(highlighting: index)
            case .hide:
                fallback?.cancel()
                dismissPanel()
            case .flashNamePill(let id):
                if let bartop = bartops.first(where: { $0.id == id }) { flash(bartop) }
            case .commit(let id): chosen = id
            case .cancel: break
            }
        }
        // The callback may synchronously refresh the catalog or start another switch.
        if let chosen { onCommit(chosen) }
    }

    private var currentScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    }

    private func displayCards(highlighting index: Int) {
        guard let screen = panel?.screen ?? currentScreen else { return }
        let cards = SwitcherCards(bartops: bartops, highlightedIndex: index, itemImages: itemImages,
                                  maximumWidth: screen.visibleFrame.width - 32) { [weak self] id in
            self?.handle(.cardClicked(id))
        }
        if let host = panel?.contentView as? NSHostingView<SwitcherCards> {
            host.rootView = cards
        } else {
            let cardsPanel = SwitcherPanel(content: cards, on: screen, isPill: false)
            panel = cardsPanel
            cardsPanel.present()
        }
    }

    private func flash(_ bartop: Bartop) {
        dismissPanel()
        guard let screen = currentScreen else { return }
        let barHeight = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        let pill = BartopNamePill(bartop: bartop, maximumWidth: screen.visibleFrame.width - 56,
                                  barHeight: barHeight, hasNotch: screen.auxiliaryTopLeftArea != nil)
        let pillPanel = SwitcherPanel(content: pill, on: screen, isPill: true)
        panel = pillPanel
        pillPanel.present()
        pillTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1300)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismissPanel()
        }
    }

    private func dismissPanel() {
        pillTimeout?.cancel()
        pillTimeout = nil
        panel?.dismiss()
        panel = nil
    }
}

@MainActor
private final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init<Content: View>(content: Content, on screen: NSScreen, isPill: Bool) {
        let host = NSHostingView(rootView: content)
        let size = host.fittingSize
        let bounds = screen.visibleFrame
        let y = isPill ? screen.frame.maxY - size.height : bounds.midY - size.height / 2
        let center: CGFloat
        if isPill, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            center = (left.maxX + right.minX) / 2
        } else {
            center = isPill ? screen.frame.midX : bounds.midX
        }
        let frame = NSRect(x: center - size.width / 2, y: y, width: size.width, height: size.height)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        hidesOnDeactivate = false
        ignoresMouseEvents = isPill
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        animationBehavior = .none
        host.sizingOptions = []
        if isPill { host.safeAreaRegions = [] }
        contentView = host
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func present() {
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 1
        }
    }

    func dismiss() {
        ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in self.orderOut(nil) }
        }
    }
}
