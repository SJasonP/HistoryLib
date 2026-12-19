import Foundation
import ImageIO

#if os(macOS)
import AppKit
typealias FaviconPlatformImage = NSImage
#else
import UIKit
typealias FaviconPlatformImage = UIImage
#endif

@MainActor
final class FaviconImageCache {
    static let shared = FaviconImageCache()

    private let cache: NSCache<NSString, FaviconPlatformImage> = {
        let cache = NSCache<NSString, FaviconPlatformImage>()
        cache.countLimit = 800
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    func image(forHost host: String) -> FaviconPlatformImage? {
        cache.object(forKey: host as NSString)
    }

    func setImage(_ image: FaviconPlatformImage, forHost host: String, cost: Int = 64 * 64 * 4) {
        cache.setObject(image, forKey: host as NSString, cost: cost)
    }

    func clear() {
        cache.removeAllObjects()
    }

    nonisolated static func hostKey(for urlString: String) -> String? {
        FastURLHost.extractLowercasedHost(from: urlString)
    }

    nonisolated static func decodeThumbnailCGImage(from data: Data, maxPixelSize: Int = 64) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func makePlatformImage(cgImage: CGImage?, fallbackData: Data?) -> FaviconPlatformImage? {
        if let cgImage {
#if os(macOS)
            return NSImage(
                cgImage: cgImage,
                size: NSSize(width: HistoryRowView.siteIconSize, height: HistoryRowView.siteIconSize)
            )
#else
            return UIImage(cgImage: cgImage)
#endif
        }
        if let fallbackData {
            return FaviconPlatformImage(data: fallbackData)
        }
        return nil
    }
}
