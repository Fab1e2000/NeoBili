import NeoBiliCore
import NeoBiliDomain
import SwiftUI

/// Shared decoded bitmap cache. Both immediate UI reads and async image loads
/// use this single byte budget; evicting a bitmap releases its only cache owner.
actor BiliImageCache {

    private struct Key: Hashable, Sendable {
        let url: URL
        let pixelSize: ImagePixelSize?
    }

    private nonisolated let storage: ImageMemoryCache<Key, UIImage>
    private let requests = ImageRequestPool<Key, UIImage>()
    nonisolated(unsafe) private var memoryPressureObserver: (any NSObjectProtocol)?

    private let notifications: NotificationCenter

    init(maximumBytes: Int = 64 * 1_024 * 1_024, maximumEntries: Int = 300, notifications: NotificationCenter = .default) {
        self.notifications = notifications
        let storage = ImageMemoryCache<Key, UIImage>(maximumBytes: maximumBytes, maximumEntries: maximumEntries)
        self.storage = storage
        memoryPressureObserver = notifications.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in storage.removeAll() }
    }

    deinit {
        if let memoryPressureObserver { notifications.removeObserver(memoryPressureObserver) }
    }

    var cachedByteCount: Int { storage.cachedByteCount }

    nonisolated func cachedImage(for url: URL, pixelSize: ImagePixelSize? = nil) -> UIImage? {
        storage.value(for: Key(url: url, pixelSize: pixelSize))
    }

    /// The temporary poster can use the entry card's decoded size immediately.
    nonisolated func cachedPoster(for url: URL) -> UIImage? {
        storage.mostRecentValue { $0.url == url }
    }

    nonisolated func insert(_ image: UIImage, for url: URL, pixelSize: ImagePixelSize? = nil) {
        let byteCount = image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        // Oversized originals are returned to callers without evicting the feed.
        storage.insert(image, for: Key(url: url, pixelSize: pixelSize), cost: byteCount)
    }

    /// A disappearing cell leaves the shared request immediately. Other visible
    /// cells keep it alive; the last cancellation stops download/queued decode.
    func image(
        for url: URL,
        pixelSize: ImagePixelSize? = nil,
        downloader: @escaping @Sendable () async throws -> UIImage
    ) async throws -> UIImage {
        try await image(for: url, pixelSize: pixelSize, prefetch: false) { _ in try await downloader() }
    }

    func image(
        for url: URL, pixelSize: ImagePixelSize?, prefetch: Bool,
        downloader: @escaping @Sendable (ImageWorkPriority) async throws -> UIImage
    ) async throws -> UIImage {
        try Task.checkCancellation()
        if let cached = cachedImage(for: url, pixelSize: pixelSize) { return cached }
        // Explicitly supplied originals (for example preloaded avatars) remain
        // suitable for every smaller presentation of that URL.
        if pixelSize != nil, let original = cachedImage(for: url) { return original }
        return try await requests.value(for: Key(url: url, pixelSize: pixelSize), prefetch: prefetch) { [self] priority in
            // Another operation may have filled the cache before this pool hop.
            if let cached = cachedImage(for: url, pixelSize: pixelSize) { return cached }
            let image = try await downloader(priority)
            try Task.checkCancellation()
            insert(image, for: url, pixelSize: pixelSize)
            return image
        }
    }
}

/// 限制同时进行的图片预取数量；超出上限时排队等待，并在取消时立刻离队，不再直接丢弃预取请求。
actor BiliImagePrefetchGate {
    private static let limit = 8
    private static let maxQueued = 24
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    func tryEnter() async -> Bool {
        guard !Task.isCancelled else { return false }
        if active < Self.limit {
            active += 1
            return true
        }
        guard waiters.count < Self.maxQueued else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if active < Self.limit {
                    active += 1
                    continuation.resume(returning: true)
                    return
                }
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    func leave() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        active = max(0, active - 1)
    }
}

/// One image dependency graph owns decoding, prefetch admission and bitmap storage.
struct BiliImagePipeline: Sendable {
    let cache: BiliImageCache
    let decodeGate: ImageDecodeGate
    let prefetchGate: BiliImagePrefetchGate
    let download: @Sendable (URL) async throws -> Data

    init(cache: BiliImageCache = BiliImageCache(),
         decodeGate: ImageDecodeGate = ImageDecodeGate(limit: 4),
         prefetchGate: BiliImagePrefetchGate = BiliImagePrefetchGate(),
         download: @escaping @Sendable (URL) async throws -> Data) {
        self.cache = cache
        self.decodeGate = decodeGate
        self.prefetchGate = prefetchGate
        self.download = download
    }
}

/// Synchronous access to the same decoded cache used by the loader, so cached
/// images appear in the first frame without a second independent retention cap.
enum BiliImageMemoryCache {
    static func image(for url: URL, pixelSize: ImagePixelSize, pipeline: BiliImagePipeline = .live) -> UIImage? {
        pipeline.cache.cachedImage(for: url, pixelSize: pixelSize)
            ?? pipeline.cache.cachedImage(for: url)
    }

    static func insert(_ image: UIImage, for url: URL, pixelSize: ImagePixelSize, pipeline: BiliImagePipeline = .live) {
        pipeline.cache.insert(image, for: url, pixelSize: pixelSize)
    }
}

enum BiliImageLoader {
    /// Request appropriately sized WebP assets from Bilibili's public image CDN
    /// when a caller provides target pixel bounds, avoiding multi-MB raw downloads.
    static func cdnResizedURL(for url: URL, pixelSize: ImagePixelSize) -> URL? {
        guard !url.isFileURL, ViewerImage.canResize(url),
              !url.path.contains("@"),
              url.pathExtension.lowercased() != "gif",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let maxSide = max(pixelSize.width, pixelSize.height)
        // Use 1.35x headroom for aspect-fill cards while clamping tiny avatars to 160px and large covers to 1440px.
        let side: Int
        if maxSide <= 160 {
            side = 160
        } else {
            side = min(1440, Int(ceil(Double(maxSide) * 1.35 / 64.0)) * 64)
        }
        components.percentEncodedPath += "@\(side)w_\(side)h_1e_85q.webp"
        return components.url
    }

    /// The collection owns this handle and cancels it when UIKit drops prefetch.
    @discardableResult
    static func prefetch(_ url: URL?, pointSize: CGSize, scale: CGFloat, pipeline: BiliImagePipeline = .live) -> Task<Void, Never>? {
        guard let url, let pixelSize = ImagePixelSize(points: pointSize, scale: scale),
              BiliImageMemoryCache.image(for: url, pixelSize: pixelSize, pipeline: pipeline) == nil else { return nil }
        return Task(priority: .utility) {
            guard await pipeline.prefetchGate.tryEnter() else { return }
            defer { Task { await pipeline.prefetchGate.leave() } }
            _ = try? await load(url, pixelSize: pixelSize, pipeline: pipeline, prefetch: true)
        }
    }

    /// nil requests an original; on-screen cards always supply physical pixels.
    static func load(_ url: URL, pixelSize: ImagePixelSize? = nil,
                     pipeline: BiliImagePipeline = .live, prefetch: Bool = false,
                     download: (@Sendable (URL) async throws -> Data)? = nil) async throws -> UIImage {
        try await pipeline.cache.image(for: url, pixelSize: pixelSize, prefetch: prefetch) { priority in
            if url.isFileURL {
                try await pipeline.decodeGate.enter(priority: priority)
                do {
                    try Task.checkCancellation()
                    let decoding = Task.detached(priority: priority.isVisible ? .userInitiated : .utility) {
                        try Task.checkCancellation()
                        guard let decoded = ImageDownsampling.decode(fileURL: url, fitting: pixelSize) else {
                            throw BiliAPIError.invalidURL
                        }
                        return UIImage(cgImage: decoded)
                    }
                    let image = try await withTaskCancellationHandler {
                        try await decoding.value
                    } onCancel: { decoding.cancel() }
                    try Task.checkCancellation()
                    await pipeline.decodeGate.leave()
                    return image
                } catch {
                    await pipeline.decodeGate.leave()
                    throw error
                }
            }

            let fetch = download ?? pipeline.download
            let data: Data
            if download == nil, let pixelSize, let resized = cdnResizedURL(for: url, pixelSize: pixelSize) {
                do {
                    data = try await fetch(resized)
                } catch {
                    guard !Task.isCancelled else { throw error }
                    data = try await fetch(url)
                }
            } else {
                data = try await fetch(url)
            }
            try await pipeline.decodeGate.enter(priority: priority)
            do {
                try Task.checkCancellation()
                let decoding = Task.detached(priority: priority.isVisible ? .userInitiated : .utility) {
                    try Task.checkCancellation()
                    guard let decoded = ImageDownsampling.decode(data, fitting: pixelSize) else {
                        throw BiliAPIError.invalidURL
                    }
                    return UIImage(cgImage: decoded)
                }
                let image = try await withTaskCancellationHandler {
                    try await decoding.value
                } onCancel: { decoding.cancel() }
                try Task.checkCancellation()
                await pipeline.decodeGate.leave()
                return image
            } catch {
                await pipeline.decodeGate.leave()
                throw error
            }
        }
    }
}
