import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity

public protocol ItemCapturing: Sendable {
    /// Fresh pixels only. Nil means capture is unavailable for this Menu bar item.
    func capture(for key: ItemKey) async -> CGImage?
}

public actor CaptureImageProvider: ItemImageProvider, ItemCapturing {
    private final class Thumbnail {
        let frame: CGRect
        let image: CGImage

        init(_ image: CGImage, frame: CGRect) {
            self.frame = frame
            self.image = image
        }
    }

    private struct Picture: Sendable {
        let capture: CGImage
        let thumbnail: CGImage
    }

    private struct Request {
        let id = UUID()
        let frame: CGRect
        let task: Task<Picture?, Never>
    }
    private let catalog: @Sendable () async -> ItemCatalog
    private let windows: any WindowCapturing
    private let fallback: any ItemImageProvider
    private let cache = NSCache<NSString, Thumbnail>()
    private var requests: [ItemKey: Request] = [:]

    public init(catalog: @escaping @Sendable () async -> ItemCatalog) {
        self.init(catalog: catalog, windows: ScreenCaptureKitWindows(), fallback: AppIconProvider())
    }

    init(catalog: @escaping @Sendable () async -> ItemCatalog, windows: any WindowCapturing,
         fallback: any ItemImageProvider) {
        self.catalog = catalog
        self.windows = windows
        self.fallback = fallback
        cache.totalCostLimit = 4 * 1024 * 1024
        cache.countLimit = 128
    }

    public func image(for item: MenuBarItem) async -> ItemImage? {
        if let frame = await eligibleFrame(for: item.key) {
            if let thumbnail = cache.object(forKey: item.key.description as NSString), thumbnail.frame == frame {
                return ItemImage(image: thumbnail.image, source: .capture)
            }
            if let picture = await freshPicture(for: item.key, frame: frame) {
                return ItemImage(image: picture.thumbnail, source: .capture)
            }
        }
        return await fallback.image(for: item)
    }

    /// Refreshes the same thumbnail that the Shelf reads. A watcher never compares fallback icons.
    public func capture(for key: ItemKey) async -> CGImage? {
        guard let frame = await eligibleFrame(for: key) else { return nil }
        return await freshPicture(for: key, frame: frame)?.capture
    }

    private func eligibleFrame(for key: ItemKey) async -> CGRect? {
        let snapshot = await catalog()
        guard windows.hasScreenRecording else {
            cache.removeAllObjects()
            return nil
        }
        guard !snapshot.menuBarHidden, let item = snapshot[key], item.isRunning,
              item.zone != .offScreen, !item.frame.isEmpty else {
            cache.removeObject(forKey: key.description as NSString)
            return nil
        }
        return item.frame
    }

    private func freshPicture(for key: ItemKey, frame: CGRect) async -> Picture? {
        let request: Request
        if let pending = requests[key], pending.frame == frame {
            request = pending
        } else {
            requests[key]?.task.cancel()
            request = Request(frame: frame, task: Task { [windows] in
                guard !Task.isCancelled, let image = try? await windows.capture(frame: frame) else { return nil }
                guard let thumbnail = ItemPixels.thumbnail(image) else { return nil }
                return Picture(capture: image, thumbnail: thumbnail)
            })
            requests[key] = request
        }

        let picture = await request.task.value
        let currentFrame = await eligibleFrame(for: key)
        let ownsCacheUpdate = requests[key]?.id == request.id
        if ownsCacheUpdate { requests[key] = nil }
        guard currentFrame == frame, !request.task.isCancelled else { return nil }
        if ownsCacheUpdate {
            let cacheKey = key.description as NSString
            if let image = picture?.thumbnail {
                cache.setObject(Thumbnail(image, frame: frame), forKey: cacheKey, cost: image.bytesPerRow * image.height)
            } else {
                cache.removeObject(forKey: cacheKey)
            }
        }
        return picture
    }
}
