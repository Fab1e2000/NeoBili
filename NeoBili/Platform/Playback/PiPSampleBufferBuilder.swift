import CoreMedia
import CoreVideo
import Foundation
import UIKit

/// 画中画帧尺寸与 `CMSampleBuffer` 组装工具：
/// 1. 为 `libmpv` 软件渲染分配带 IOSurface 的可复用 `CVPixelBufferPool`，供 `AVSampleBufferDisplayLayer` 跨进程显示；
/// 2. 生成预热帧与 DLNA 投屏占位帧，统一走同一个系统画中画外壳。
enum PiPSampleBufferBuilder {
    static let maxLongEdge = 640
    static let minEdge = 64

    /// 按显示宽高比计算适合系统画中画的偶数像素尺寸（默认 16:9 -> 640×360）。
    static func targetSize(forAspectRatio aspect: Double?, maxLongEdge: Int = maxLongEdge) -> (width: Int, height: Int) {
        let safeAspect: Double
        if let aspect, aspect.isFinite, aspect > 0.1, aspect < 10 {
            safeAspect = aspect
        } else {
            safeAspect = 16.0 / 9.0
        }
        let rawWidth: Double
        let rawHeight: Double
        if safeAspect >= 1 {
            rawWidth = Double(maxLongEdge)
            rawHeight = rawWidth / safeAspect
        } else {
            rawHeight = Double(maxLongEdge)
            rawWidth = rawHeight * safeAspect
        }
        let width = max(minEdge, (Int(rawWidth.rounded()) / 2) * 2)
        let height = max(minEdge, (Int(rawHeight.rounded()) / 2) * 2)
        return (width, height)
    }

    static func makeSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var formatDescription: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let formatDescription else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard status == noErr, let sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sampleBuffer
    }

    /// 供 `AVSampleBufferDisplayLayer` 预热画幅与初始可启动状态使用的纯黑帧。
    static func makeBlackSampleBuffer(aspectRatio: Double?) -> CMSampleBuffer? {
        let size = targetSize(forAspectRatio: aspectRatio)
        guard let pixelBuffer = makePixelBuffer(width: size.width, height: size.height) else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let totalBytes = bytesPerRow * size.height
            memset(base, 0, totalBytes)
            // 将 32BGRA 的 alpha 通道填为 255，确保合成器按不透明黑底渲染。
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<size.height {
                let row = ptr.advanced(by: y * bytesPerRow)
                var x = 3
                while x < size.width * 4 {
                    row[x] = 0xFF
                    x += 4
                }
            }
        }
        return makeSampleBuffer(from: pixelBuffer)
    }

    /// 生成 DLNA 投屏期间的占位小窗画面（深色卡片 + 投屏图标 + 标题与设备名）。
    static func makeCastingPlaceholderSampleBuffer(
        title: String,
        deviceName: String?,
        isPlaying: Bool,
        isConnecting: Bool
    ) -> CMSampleBuffer? {
        let width = 640
        let height = 360
        guard let pixelBuffer = makePixelBuffer(width: width, height: height) else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let cgContext = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        // 转为左上角原点，方便用 UIKit 绘制文字与 SF Symbol。
        cgContext.translateBy(x: 0, y: CGFloat(height))
        cgContext.scaleBy(x: 1, y: -1)

        UIGraphicsPushContext(cgContext)
        defer { UIGraphicsPopContext() }

        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        if let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                UIColor(red: 0.11, green: 0.12, blue: 0.16, alpha: 1).cgColor,
                UIColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1).cgColor
            ] as CFArray,
            locations: [0, 1]
        ) {
            cgContext.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: CGFloat(width), y: CGFloat(height)),
                options: []
            )
        } else {
            UIColor(white: 0.09, alpha: 1).setFill()
            UIRectFill(canvas)
        }

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 52, weight: .semibold)
        if let tvIcon = UIImage(systemName: "tv.badge.wifi", withConfiguration: symbolConfig)?
            .withTintColor(UIColor(red: 0.99, green: 0.45, blue: 0.60, alpha: 1), renderingMode: .alwaysOriginal) {
            let iconSize = tvIcon.size
            let iconOrigin = CGPoint(x: (CGFloat(width) - iconSize.width) / 2, y: 74)
            tvIcon.draw(in: CGRect(origin: iconOrigin, size: iconSize))
        }

        let statusText: String
        if isConnecting {
            statusText = String(localized: "正在连接投屏设备…")
        } else if let deviceName, !deviceName.isEmpty {
            statusText = isPlaying ? "正在投屏 · \(deviceName)" : "已暂停投屏 · \(deviceName)"
        } else {
            statusText = isPlaying ? String(localized: "正在投屏") : String(localized: "已暂停投屏")
        }

        let centerStyle = NSMutableParagraphStyle()
        centerStyle.alignment = .center
        centerStyle.lineBreakMode = .byTruncatingTail

        let statusAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: UIColor(white: 0.78, alpha: 1),
            .paragraphStyle: centerStyle
        ]
        (statusText as NSString).draw(
            in: CGRect(x: 40, y: 158, width: width - 80, height: 32),
            withAttributes: statusAttrs
        )

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.alignment = .center
        titleParagraph.lineBreakMode = .byTruncatingTail
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: titleParagraph
        ]
        let displayTitle = title.isEmpty ? String(localized: "投屏播放中") : title
        (displayTitle as NSString).draw(
            with: CGRect(x: 44, y: 206, width: width - 88, height: 84),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: titleAttrs,
            context: nil
        )

        return makeSampleBuffer(from: pixelBuffer)
    }

    static func makePixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferBytesPerRowAlignmentKey: 64,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        )
        return status == kCVReturnSuccess ? pixelBuffer : nil
    }
}

/// 仅供 `MPVEngine` 的专用串行画中画渲染队列访问，按需复用同尺寸 IOSurface 像素缓冲池。
final class PiPPixelBufferPool {
    private var pool: CVPixelBufferPool?
    private var cachedWidth = 0
    private var cachedHeight = 0

    func dequeue(width: Int, height: Int) -> CVPixelBuffer? {
        if pool == nil || cachedWidth != width || cachedHeight != height {
            pool = nil
            cachedWidth = width
            cachedHeight = height
            let bufferAttributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferBytesPerRowAlignmentKey: 64,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            var newPool: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(
                kCFAllocatorDefault,
                nil,
                bufferAttributes as CFDictionary,
                &newPool
            )
            if status == kCVReturnSuccess {
                pool = newPool
            }
        }
        guard let pool else {
            return PiPSampleBufferBuilder.makePixelBuffer(width: width, height: height)
        }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
        return status == kCVReturnSuccess ? pixelBuffer : nil
    }

    func reset() {
        pool = nil
        cachedWidth = 0
        cachedHeight = 0
    }
}
