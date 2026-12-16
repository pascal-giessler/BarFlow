import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import Synchronization
import Testing
@testable import ItemImages

private final class FakeWindows: WindowCapturing {
    let permission = Mutex(true)
    let frames = Mutex<[CGRect]>([])
    let read: @Sendable () async throws -> CGImage?
    var hasScreenRecording: Bool { permission.withLock { $0 } }

    init(read: @escaping @Sendable () async throws -> CGImage?) { self.read = read }

    func capture(frame: CGRect) async throws -> CGImage? {
        frames.withLock { $0.append(frame) }
        return try await read()
    }
}

private struct Icon: ItemImageProvider {
    let pixels: CGImage
    func image(for item: MenuBarItem) async -> ItemImage? { ItemImage(image: pixels, source: .appIcon) }
}

@Suite struct CaptureImageProviderTests {
    @Test func matchesLayerAndCentreInGlobalCoordinates() {
        struct Window {
            var id: Int
            var layer: Int
            var bounds: CGRect
        }
        let ax = CGRect(x: -98, y: 34, width: 20, height: 24)
        let wider = ax.insetBy(dx: -7, dy: 0)
        let windows = [Window(id: 1, layer: 24, bounds: wider),
                       Window(id: 2, layer: 25, bounds: wider.offsetBy(dx: -22, dy: 0)),
                       Window(id: 3, layer: 25, bounds: wider)]
        func match(_ frame: CGRect) -> Int? {
            matchingWindow(for: frame, in: windows, layer: \.layer, bounds: \.bounds)?.id
        }
        #expect(match(ax) == 3)
        #expect(match(.zero) == nil)
        #expect(match(ax.offsetBy(dx: 0, dy: 30)) == nil)
    }

    @Test func sharesOneSmallThumbnailWithTheShelf() async throws {
        let item = item(zone: .notchZone)
        let large = try picture(15, width: 512, height: 128)
        let next = Mutex<CGImage?>(large)
        let windows = FakeWindows { next.withLock { $0 } }
        let provider = CaptureImageProvider(catalog: { ItemCatalog(items: [item]) }, windows: windows,
                                            fallback: Icon(pixels: large))
        let first = try #require(await provider.image(for: item))
        #expect(first.source == .capture)
        #expect(first.image.width == 192 && first.image.height == 48)
        #expect(await provider.image(for: item)?.image === first.image)
        #expect(windows.frames.withLock { $0 } == [item.frame])

        let small = try picture(~15)
        next.withLock { $0 = small }
        #expect(await provider.capture(for: item.key) === small)
        #expect(await provider.image(for: item)?.image.width == 8)
        #expect(windows.frames.withLock { $0.count } == 2)

        next.withLock { $0 = nil }
        #expect(await provider.capture(for: item.key) == nil)
        #expect(await provider.image(for: item)?.source == .appIcon)
    }

    @Test func unavailableItemsNeverReachScreenCaptureKit() async throws {
        let visible = item()
        let pixels = try picture(1)
        let snapshot = Mutex(ItemCatalog(items: [visible]))
        let windows = FakeWindows { pixels }
        let provider = CaptureImageProvider(catalog: { snapshot.withLock { $0 } }, windows: windows,
                                            fallback: Icon(pixels: pixels))
        #expect(await provider.image(for: visible)?.source == .capture)
        windows.permission.withLock { $0 = false }
        #expect(await provider.image(for: visible)?.source == .appIcon)
        #expect(await provider.capture(for: visible.key) == nil)

        windows.permission.withLock { $0 = true }
        for catalog in [ItemCatalog(items: [visible], menuBarHidden: true),
                        ItemCatalog(items: [item(zone: .offScreen)]),
                        ItemCatalog(items: [item(isRunning: false)]), .empty] {
            snapshot.withLock { $0 = catalog }
            #expect(await provider.image(for: visible)?.source == .appIcon)
            #expect(await provider.capture(for: visible.key) == nil)
        }
        #expect(windows.frames.withLock { $0.count } == 1)
    }

    @Test func captureErrorsFallBackAndFreshCapturesCanRetry() async throws {
        let item = item()
        let pixels = try picture(1)
        let fail = Mutex(true)
        let windows = FakeWindows {
            if fail.withLock({ $0 }) { throw NSError(domain: "SCStreamErrorDomain", code: -3811) }
            return pixels
        }
        let provider = CaptureImageProvider(catalog: { ItemCatalog(items: [item]) }, windows: windows,
                                            fallback: Icon(pixels: pixels))
        #expect(await provider.capture(for: item.key) == nil)
        #expect(await provider.image(for: item)?.source == .appIcon)
        fail.withLock { $0 = false }
        #expect(await provider.image(for: item)?.source == .capture)
    }

    @Test func discardsCaptureIfMenuBarBecomesHiddenInFlight() async throws {
        let item = item()
        let pixels = try picture(15)
        let snapshot = Mutex(ItemCatalog(items: [item]))
        let windows = FakeWindows {
            snapshot.withLock { $0 = ItemCatalog(items: [item], menuBarHidden: true) }
            return pixels
        }
        let provider = CaptureImageProvider(catalog: { snapshot.withLock { $0 } }, windows: windows,
                                            fallback: Icon(pixels: pixels))
        #expect(await provider.image(for: item)?.source == .appIcon)
        snapshot.withLock { $0 = ItemCatalog(items: [item]) }
        #expect(await provider.capture(for: item.key) == nil)
        #expect(windows.frames.withLock { $0.count } == 2)
    }
}
