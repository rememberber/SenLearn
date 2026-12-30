import Foundation
import ImageIO
import CoreGraphics

/// Immutable decoded image used across concurrency domains. Decode never touches the original file.
struct PageThumbnailImage: @unchecked Sendable {
    let image: CGImage
}

/// A serial, bounded cache of actual small images. Book pages are immutable UUID paths.
actor ThumbnailLoader {
    static let shared = ThumbnailLoader()
    private final class Cached: NSObject {
        let value: PageThumbnailImage
        init(_ value: PageThumbnailImage) { self.value = value }
    }
    private let cache = NSCache<NSString, Cached>()
    private let maximumPixels = 640

    init() {
        cache.countLimit = 64
        cache.totalCostLimit = 16 * 1_024 * 1_024
    }

    func load(url: URL, maximumPixel: Int = 320) throws -> PageThumbnailImage? {
        try Task.checkCancellation()
        let pixels = min(max(maximumPixel, 32), maximumPixels)
        let key = "\(url.standardizedFileURL.path)|\(pixels)" as NSString
        if let cached = cache.object(forKey: key) { return cached.value }
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              image.width > 0, image.height > 0, max(image.width, image.height) <= pixels else { return nil }
        try Task.checkCancellation()
        let value = PageThumbnailImage(image: image)
        let cost = image.bytesPerRow * image.height
        if cost <= cache.totalCostLimit { cache.setObject(Cached(value), forKey: key, cost: cost) }
        return value
    }

    func clear() { cache.removeAllObjects() }
}
