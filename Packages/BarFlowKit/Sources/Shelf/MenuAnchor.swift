import AppKit
import ItemEngine
import ItemImages
import SwiftUI

/// Where an off-screen item lands while its menu is open: right-aligned in the gap between the
/// notch and BarFlow's near divider. BarFlow covers that gap with notch-black ink and the item's
/// picture, so the move stays out of sight and the menu seems to drop from the Island.
struct MenuAnchor: Equatable {
    /// Reaches under the notch so its rounded corner shows no seam.
    static let notchOverlap: CGFloat = 12

    let item: MenuBarItem
    /// Global top-left coordinates, one Menu bar high.
    let frame: CGRect
    let iconCenterX: CGFloat

    /// Nil when the item opens in place, or there is no measured gap beside the notch to cover.
    init?(item: MenuBarItem, catalog: ItemCatalog, geometry: MenuBarGeometry) {
        guard item.zone == .offScreen, let notch = geometry.notch, let near = catalog.nearDividerMinX,
              near - notch.upperBound > 8, near <= geometry.screenFrame.maxX else { return nil }
        let left = notch.upperBound - Self.notchOverlap
        self.item = item
        frame = CGRect(x: left, y: geometry.screenFrame.minY, width: near - left, height: geometry.menuBarHeight)
        let width = item.windowWidth ?? item.frame.width
        iconCenterX = max(notch.upperBound + 12, near - width / 2)
    }
}

/// Mouse-transparent: BarFlow's own drags press inside the covered gap.
@MainActor final class MenuAnchorPanel: NSPanel {
    /// Long enough for the cover to grow out of the notch before the item moves under it.
    static let growth: Duration = .milliseconds(140)
    private let host = NSHostingController<MenuAnchorView?>(rootView: nil)
    private var retraction: Task<Void, Never>?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        host.sizingOptions = []
        host.safeAreaRegions = []
        contentViewController = host
        level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        setAccessibilityElement(false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func show(_ anchor: MenuAnchor, imageProvider: any ItemImageProvider, ready: @escaping @MainActor () -> Void) {
        retraction?.cancel()
        retraction = nil
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? anchor.frame.maxY
        setFrame(CGRect(x: anchor.frame.minX, y: primaryTop - anchor.frame.maxY,
                        width: anchor.frame.width, height: anchor.frame.height), display: false)
        // A fresh identity restarts the growth out of the notch.
        host.rootView = MenuAnchorView(anchor: anchor, imageProvider: imageProvider, retracting: false, id: UUID())
        orderFrontRegardless()
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // The click already happened: open even if the cover is withdrawn meanwhile.
        Task { @MainActor in
            if !reduce { try? await Task.sleep(for: Self.growth) }
            ready()
        }
    }

    func retract() {
        guard isVisible, retraction == nil, let view = host.rootView else { return }
        host.rootView = MenuAnchorView(anchor: view.anchor, imageProvider: view.imageProvider, retracting: true, id: view.id)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        retraction = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(reduce ? 0 : 260))
            guard !Task.isCancelled, let self else { return }
            orderOut(nil)
            host.rootView = nil
            retraction = nil
        }
    }
}

struct MenuAnchorView: View {
    let anchor: MenuAnchor
    let imageProvider: any ItemImageProvider
    let retracting: Bool
    let id: UUID

    var body: some View {
        MenuAnchorInk(anchor: anchor, imageProvider: imageProvider, retracting: retracting).id(id)
    }
}

private struct MenuAnchorInk: View {
    let anchor: MenuAnchor
    let imageProvider: any ItemImageProvider
    let retracting: Bool
    @State private var grown = false
    @State private var artwork: ItemImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let full = proxy.size.width
            let width = retracting || !(grown || reduceMotion) ? MenuAnchor.notchOverlap : full
            UnevenRoundedRectangle(bottomTrailingRadius: 9, style: .continuous)
                .fill(.black)
                .frame(width: width)
                .overlay(alignment: .leading) {
                    icon.position(x: anchor.iconCenterX - anchor.frame.minX, y: proxy.size.height / 2)
                        .opacity(retracting || artwork == nil ? 0 : 1)
                }
                .clipped()
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: retracting)
                .animation(reduceMotion ? nil : .smooth(duration: 0.13), value: grown)
                .animation(.easeOut(duration: 0.15), value: artwork == nil)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear { grown = true }
        .task(id: anchor.item.key, priority: .userInitiated) {
            artwork = await imageProvider.image(for: anchor.item)
        }
    }

    @ViewBuilder private var icon: some View {
        if let artwork {
            let image = Image(decorative: artwork.image, scale: 1).resizable().interpolation(.high)
            Group {
                // A captured glyph or symbol takes the Menu bar's ink: white on the notch black.
                if artwork.source == .appIcon { image } else { image.renderingMode(.template).foregroundStyle(.white) }
            }
            .scaledToFit()
            .frame(width: 18, height: 18)
        }
    }
}
