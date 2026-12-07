import CoreGraphics
import Foundation
import ImageIO

/// Physical pixels, rounded up so small layout changes reuse the same bitmap.
struct ImagePixelSize: Hashable, Sendable {
    let width: Int
    let height: Int

    init?(points: CGSize, scale: CGFloat) {
        guard points.width.isFinite, points.height.isFinite, scale.isFinite,
              points.width > 0, points.height > 0, scale > 0 else { return nil }
        width = Int(ceil(min(points.width * scale, 16_384) / 64)) * 64
        height = Int(ceil(min(points.height * scale, 16_384) / 64)) * 64
    }

    private init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// 布局测量只允许单调扩大，不允许随图片自身宽高比回缩，
    /// 避免外层 `.aspectRatio(contentMode: .fit)` 在缓存命中与未命中之间反复震荡卡死主线程。
    func expanded(to other: ImagePixelSize) -> ImagePixelSize {
        ImagePixelSize(width: max(width, other.width), height: max(height, other.height))
    }
}

/// ImageIO decodes only the pixels needed by a card, rather than first expanding
/// the full photograph. This Foundation/ImageIO helper also runs in host tests.
enum ImageDownsampling {
    static func decode(_ data: Data, fitting target: ImagePixelSize?) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { return nil }
        return decode(source: source, fitting: target)
    }

    static func decode(fileURL: URL, fitting target: ImagePixelSize?) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { return nil }
        return decode(source: source, fitting: target)
    }

    private static func decode(source: CGImageSource, fitting target: ImagePixelSize?) -> CGImage? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        guard width > 0, height > 0 else { return nil }
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        let displayWidth = rotated ? height : width
        let displayHeight = rotated ? width : height
        // Fill is the most demanding caller: preserve enough pixels even when
        // a tall image is cropped into a wide cover or a circular avatar.
        let ratio = target.map {
            min(1, max(Double($0.width) / displayWidth, Double($0.height) / displayHeight))
        } ?? 1
        var maximumPixelSize = max(1, Int(ceil(max(width, height) * ratio)))
        // Prevent extreme aspect-ratio strips (e.g. 1080x10800) from decoding multi-megabyte bitmaps for tiny thumbnails.
        if let target {
            maximumPixelSize = min(maximumPixelSize, max(target.width, target.height) * 4)
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
