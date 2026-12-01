import NeoBiliCore
import SwiftUI
import Synchronization
import UIKit
import XCTest
@testable import NeoBili

private final class ReleaseProbe: Sendable {
    private let onRelease: @Sendable () -> Void

    init(_ onRelease: @escaping @Sendable () -> Void) {
        self.onRelease = onRelease
    }

    deinit { onRelease() }
}

@MainActor
final class ImagePipelineIntegrationTests: XCTestCase {
    private let notifications = NotificationCenter()
    private lazy var pipeline = BiliImagePipeline(cache: BiliImageCache(notifications: notifications), download: { _ in throw URLError(.notConnectedToInternet) })

    func testReplacementEvictionAndClearReleaseValuesAfterUnlocking() {
        let cache = ImageMemoryCache<Int, ReleaseProbe>(maximumBytes: 1, maximumEntries: 1)
        let results = Mutex<[Bool]>([])
        func probe() -> ReleaseProbe {
            ReleaseProbe { [weak cache] in
                guard let cache else { return }
                let read = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    _ = cache.cachedByteCount
                    read.signal()
                }
                let unlocked = read.wait(timeout: .now() + 1) == .success
                results.withLock { $0.append(unlocked) }
            }
        }
        cache.insert(probe(), for: 1, cost: 1)
        cache.insert(probe(), for: 1, cost: 1)
        cache.insert(probe(), for: 2, cost: 1)
        cache.removeAll()
        XCTAssertEqual(results.withLock { $0 }, [true, true, true])
    }

    func testSynchronousAndAsyncCachesHaveOneOwnerAndMemoryWarningClearsBoth() async throws {
        let url = URL(string: "https://example.invalid/image-cache-\(UUID()).png")!
        let pixels = try XCTUnwrap(ImagePixelSize(points: CGSize(width: 32, height: 32), scale: 1))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        BiliImageMemoryCache.insert(image, for: url, pixelSize: pixels, pipeline: pipeline)
        let loaded = try await pipeline.cache.image(for: url, pixelSize: pixels) {
            XCTFail("A synchronous cache hit must also satisfy the async loader without another decode")
            throw URLError(.badServerResponse)
        }
        XCTAssertTrue(loaded === image)
        XCTAssertTrue(BiliImageMemoryCache.image(for: url, pixelSize: pixels, pipeline: pipeline) === image)

        notifications.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertNil(BiliImageMemoryCache.image(for: url, pixelSize: pixels, pipeline: pipeline), "Memory pressure must clear the UI lookup too")
        XCTAssertNil(pipeline.cache.cachedImage(for: url, pixelSize: pixels))
    }

    func testVideoPosterDisplaysTheEntryBitmapInItsFirstRender() throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/poster"))
        let cardSize = CGSize(width: 120, height: 80)
        let pixels = try XCTUnwrap(ImagePixelSize(points: cardSize, scale: 1))
        let bitmap = UIGraphicsImageRenderer(size: cardSize).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: cardSize))
        }
        pipeline.cache.insert(bitmap, for: url, pixelSize: pixels)
        let pageSize = CGSize(width: 393, height: 262)
        let pagePixels = try XCTUnwrap(ImagePixelSize(points: pageSize, scale: 3))
        XCTAssertNil(BiliImageMemoryCache.image(for: url, pixelSize: pagePixels, pipeline: pipeline))
        // A pending upgrade must preserve the exact same seed in the first frame.
        for upgradeURL: URL? in [nil, url.appendingPathComponent("detail")] {
            let poster = VideoPlaybackPoster(url: url, upgradeURL: upgradeURL)
                .aspectRatio(contentMode: .fit)
                .frame(width: pageSize.width, height: pageSize.height)
                .environment(\.imagePipeline, pipeline)
            let firstFrame = try XCTUnwrap(ImageRenderer(content: poster).cgImage)
            var rgba: [UInt8] = [0, 0, 0, 0]
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(firstFrame, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(rgba[0], 240)
            XCTAssertLessThan(rgba[1], 16)
            XCTAssertLessThan(rgba[2], 16)
            XCTAssertGreaterThan(rgba[3], 240)
        }
        XCTAssertTrue(pipeline.cache.cachedPoster(for: url) === bitmap)
        notifications.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertNil(pipeline.cache.cachedPoster(for: url))
    }

    func testManualPosterUpgradesToTheDetailImageAtDisplayedSize() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let entry = try XCTUnwrap(URL(string: "https://example.invalid/entry"))
        let detail = try XCTUnwrap(URL(string: "https://example.invalid/detail"))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let original = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 512), format: format).image { _ in }
        let data = try XCTUnwrap(original.pngData())
        let (stream, release) = AsyncStream<Void>.makeStream()
        let responseReady = Task { for await _ in stream {} }
        defer { release.finish() }
        let started = expectation(description: "Requested the full-size detail poster")
        started.assertForOverFulfill = true
        let pipeline = BiliImagePipeline(download: { url in
            XCTAssertEqual(url, detail)
            started.fulfill()
            await responseReady.value
            return data
        })
        let card = CGSize(width: 64, height: 32)
        let seed = UIGraphicsImageRenderer(size: card, format: format).image { _ in }
        pipeline.cache.insert(seed, for: entry, pixelSize: ImagePixelSize(points: card, scale: 1))
        let page = CGSize(width: 256, height: 128)
        let pixels = try XCTUnwrap(ImagePixelSize(points: page, scale: 1))
        let poster = VideoPlaybackPoster(url: entry, upgradeURL: detail)
            .aspectRatio(contentMode: .fit)
            .frame(width: page.width, height: page.height)
            .environment(\.displayScale, 1)
            .environment(\.imagePipeline, pipeline)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: poster)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        window.layoutIfNeeded()
        await fulfillment(of: [started], timeout: 3)
        XCTAssertNil(pipeline.cache.cachedImage(for: detail, pixelSize: pixels))
        release.finish()
        // Join the exact cache operation requested by the view. This also
        // works when the decode has finished before the test resumes.
        let displayed = try await pipeline.cache.image(for: detail, pixelSize: pixels) {
            XCTFail("The mounted poster must request this pixel size")
            throw URLError(.resourceUnavailable)
        }
        XCTAssertEqual(displayed.cgImage?.width, 256)
        XCTAssertEqual(displayed.cgImage?.height, 128)
    }

    func testIndependentPipelinesDoNotShareBitmapsOrMemoryWarnings() throws {
        let otherNotifications = NotificationCenter()
        let other = BiliImagePipeline(cache: BiliImageCache(notifications: otherNotifications),
                                      download: { _ in throw URLError(.notConnectedToInternet) })
        let url = URL(string: "https://example.invalid/same-image.png")!
        let pixels = try XCTUnwrap(ImagePixelSize(points: CGSize(width: 16, height: 16), scale: 1))
        let first = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in }
        let second = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in }
        BiliImageMemoryCache.insert(first, for: url, pixelSize: pixels, pipeline: pipeline)
        XCTAssertNil(BiliImageMemoryCache.image(for: url, pixelSize: pixels, pipeline: other))
        BiliImageMemoryCache.insert(second, for: url, pixelSize: pixels, pipeline: other)
        notifications.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertNil(BiliImageMemoryCache.image(for: url, pixelSize: pixels, pipeline: pipeline))
        XCTAssertTrue(BiliImageMemoryCache.image(for: url, pixelSize: pixels, pipeline: other) === second)
    }

    func testLocalArtworkUsesSizedCacheWithoutNetwork() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let original = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 512), format: format).image { _ in }
        try XCTUnwrap(original.pngData()).write(to: url)
        let pixels = try XCTUnwrap(ImagePixelSize(points: CGSize(width: 128, height: 64), scale: 1))

        let loaded = try await BiliImageLoader.load(url, pixelSize: pixels, pipeline: pipeline)

        XCTAssertEqual(loaded.cgImage?.width, 128)
        XCTAssertEqual(loaded.cgImage?.height, 64)
        XCTAssertTrue(BiliImageMemoryCache.image(for: url, pixelSize: pixels, pipeline: pipeline) === loaded)
    }

    func testPreloadedOriginalCanBeReadSynchronouslyWithoutDuplicatingBitmap() throws {
        let url = URL(string: "https://example.invalid/image-original-\(UUID()).png")!
        let pixels = try XCTUnwrap(ImagePixelSize(points: CGSize(width: 16, height: 16), scale: 1))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { _ in }
        pipeline.cache.insert(image, for: url)
        XCTAssertTrue(BiliImageMemoryCache.image(for: url, pixelSize: pixels, pipeline: pipeline) === image)
        XCTAssertNil(pipeline.cache.cachedImage(for: url, pixelSize: pixels),
                     "An original should not be charged again under every smaller display size")
    }
}
