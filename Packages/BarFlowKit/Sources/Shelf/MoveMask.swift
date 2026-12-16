import AppKit
import ItemEngine
import SwiftUI

/// What the mask says while it covers a batch: the Bartop being arranged.
public struct MoveMaskLabel: Equatable, Sendable {
    public let name: String
    /// SF Symbol name.
    public let icon: String

    public init(name: String, icon: String) {
        self.name = name
        self.icon = icon
    }
}

@MainActor
public protocol MoveMasking {
    /// Returns once the strip is covered, or false if the display cannot show the mask.
    func show(over geometry: MenuBarGeometry) async -> Bool
    func show(over geometry: MenuBarGeometry, label: MoveMaskLabel?) async -> Bool
    func hide()
    func hideImmediately()
}

extension MoveMasking {
    public func show(over geometry: MenuBarGeometry, label: MoveMaskLabel?) async -> Bool { await show(over: geometry) }
    public func hideImmediately() { hide() }
}

@MainActor
public final class MoveMaskController: MoveMasking {
    private var panel: MoveMaskPanel?
    static let fadeIn: TimeInterval = 0.12
    static let fadeOut: TimeInterval = 0.15

    private let onBatchStart: @MainActor () -> Void

    public init(onBatchStart: @escaping @MainActor () -> Void = {}) {
        self.onBatchStart = onBatchStart
    }

    public func show(over geometry: MenuBarGeometry) async -> Bool { await show(over: geometry, label: nil) }

    public func show(over geometry: MenuBarGeometry, label: MoveMaskLabel?) async -> Bool {
        // The applier still moves items if this display cannot show a mask.
        onBatchStart()
        hideImmediately()
        guard !NSApp.currentSystemPresentationOptions.contains(.fullScreen),
              let primary = NSScreen.screens.first else { return false }
        let display = geometry.screenFrame
        let frame = CGRect(x: display.minX, y: primary.frame.maxY - display.minY - geometry.menuBarHeight,
                           width: display.width, height: geometry.menuBarHeight)
        guard !frame.isEmpty, NSScreen.screens.contains(where: { $0.frame.contains(frame) }) else { return false }

        let panel = MoveMaskPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: true)
        panel.level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        panel.setAccessibilityElement(false)
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        panel.isOpaque = solid
        panel.backgroundColor = solid ? .windowBackgroundColor : .clear
        if solid {
            panel.contentView = NSView()
        } else {
            let frost = NSVisualEffectView()
            frost.material = .menu
            frost.state = .active
            frost.blendingMode = .behindWindow
            // The material diffuses the wallpaper. A dense tint keeps moving glyphs illegible.
            let tint = NSBox()
            tint.boxType = .custom
            tint.titlePosition = .noTitle
            tint.borderWidth = 0
            tint.fillColor = NSColor.windowBackgroundColor.withAlphaComponent(0.95)
            tint.frame = frost.bounds
            tint.autoresizingMask = [.width, .height]
            frost.addSubview(tint)
            panel.contentView = frost
        }
        if let label, let content = panel.contentView {
            // Say why the Menu bar went quiet. The left edge holds app menus, never moving items or the notch.
            let status = NSHostingView(rootView: MoveMaskStatus(label: label))
            status.frame = content.bounds
            status.autoresizingMask = [.width, .height]
            content.addSubview(status)
        }

        self.panel = panel
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        panel.orderFrontRegardless()
        if animate {
            // Never await the group's completion: on device (signed Release build, 2026-12-12)
            // it never fired, the panel stayed at alpha 0 and every apply waited forever.
            // The mask is cosmetic, so wait the fade's length at most, then make it opaque.
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Self.fadeIn
                panel.animator().alphaValue = 1
            }, completionHandler: nil)
            try? await Task.sleep(for: .seconds(Self.fadeIn))
            panel.alphaValue = 1
        }
        guard self.panel === panel else { return false }
        guard !Task.isCancelled, !NSApp.currentSystemPresentationOptions.contains(.fullScreen) else {
            hideImmediately()
            return false
        }
        return true
    }

    public func hide() {
        guard let panel else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || NSApp.currentSystemPresentationOptions.contains(.fullScreen) {
            hideImmediately()
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Self.fadeOut
                panel.animator().alphaValue = 0
            }, completionHandler: nil)
            // A timer, not the completion handler, removes the panel: the handler can fail to
            // fire, and a leftover panel would sit above the Menu bar.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.fadeOut))
                guard self?.panel === panel else { return }
                self?.hideImmediately()
            }
        }
    }

    public func hideImmediately() {
        panel?.orderOut(nil)
        panel = nil
    }

    isolated deinit { hideImmediately() }
}

private struct MoveMaskStatus: View {
    let label: MoveMaskLabel

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: label.icon)
                .imageScale(.medium)
            Text(label.name)
                .lineLimit(1)
            ProgressView()
                .controlSize(.mini)
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.leading, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

private final class MoveMaskPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Keep the mask on the Menu bar strip, including on displays offset from the primary.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
