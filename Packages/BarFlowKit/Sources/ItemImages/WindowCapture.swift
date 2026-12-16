import CoreGraphics
import ScreenCaptureKit

/// AX and ScreenCaptureKit both report global top-left coordinates.
func matchingWindow<Window>(for frame: CGRect, in windows: [Window],
                            layer: (Window) -> Int, bounds: (Window) -> CGRect) -> Window? {
    guard !frame.isEmpty, !frame.isInfinite else { return nil }
    let centre = CGPoint(x: frame.midX, y: frame.midY)
    func distance(_ window: Window) -> CGFloat {
        let rect = bounds(window)
        return hypot(rect.midX - centre.x, rect.midY - centre.y)
    }
    return windows.filter { layer($0) == 25 && bounds($0).contains(centre) }
        .min { distance($0) < distance($1) }
}

protocol WindowCapturing: Sendable {
    var hasScreenRecording: Bool { get }
    func capture(frame: CGRect) async throws -> CGImage?
}

struct ScreenCaptureKitWindows: WindowCapturing {
    var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    func capture(frame: CGRect) async throws -> CGImage? {
        guard hasScreenRecording else { return nil }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let window = matchingWindow(for: frame, in: content.windows, layer: \.windowLayer, bounds: \.frame),
              hasScreenRecording, !Task.isCancelled else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(ceil(window.frame.width * 2))
        configuration.height = Int(ceil(window.frame.height * 2))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration
        )
    }
}
