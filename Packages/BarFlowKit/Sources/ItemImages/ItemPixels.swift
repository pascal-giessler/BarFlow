import CoreGraphics
import CryptoKit
import Foundation

enum ItemPixels {
    static func rgba(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Copy even a small capture so a cached thumbnail never retains a ScreenCaptureKit surface.
    static func thumbnail(_ image: CGImage) -> CGImage? {
        let scale = min(1, 192 / CGFloat(image.width), 64 / CGFloat(image.height))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = rgba(width: width, height: height) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

struct ImageHashes: Sendable {
    typealias Exact = SHA256.Digest
    let average: UInt64
    let exact: SHA256.Digest

    init?(_ image: CGImage) {
        guard let gray = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let samples = gray.data?.bindMemory(to: UInt8.self, capacity: 64),
              let rgba = ItemPixels.rgba(width: image.width, height: image.height),
              let pixels = rgba.data else { return nil }
        let square = CGRect(x: 0, y: 0, width: 8, height: 8)
        // Both light and dark glyphs must be visible against transparent Menu bar pixels.
        gray.setFillColor(gray: 0.5, alpha: 1)
        gray.fill(square)
        gray.interpolationQuality = .high
        gray.draw(image, in: square)
        let values = UnsafeBufferPointer(start: samples, count: 64)
        let sum = values.reduce(0) { $0 + Int($1) }
        average = values.enumerated().reduce(0) { bits, sample in
            Int(sample.element) * 64 > sum ? bits | (1 << sample.offset) : bits
        }

        rgba.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var digest = SHA256()
        withUnsafeBytes(of: UInt64(image.width).bigEndian) { digest.update(bufferPointer: $0) }
        digest.update(bufferPointer: UnsafeRawBufferPointer(start: pixels, count: rgba.bytesPerRow * image.height))
        exact = digest.finalize()
    }

    func distance(to other: Self) -> Int {
        (average ^ other.average).nonzeroBitCount
    }
}
