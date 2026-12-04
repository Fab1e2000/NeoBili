import NeoBiliDomain
import UIKit

struct CommentResources: Sendable {
    struct Image: Equatable, Sendable {
        enum Slot: Equatable, Sendable { case avatar, picture(Int) }
        let slot: Slot
        let url: URL
        let pixels: ImagePixelSize
    }

    let images: [Image]
    let emotes: [URL: Set<CommentEmoteStore.RenderSize>]

    var isEmpty: Bool { images.isEmpty && emotes.isEmpty }

    private init(images: [Image], emotes: [URL: Set<CommentEmoteStore.RenderSize>]) {
        self.images = images
        self.emotes = emotes
    }

    init(comment: Comment, avatarSize: CGSize, pictures: [CommentRowGeometry.Picture],
         message: CommentTextLayout, previews: [CommentRowGeometry.TextFrame], scale: CGFloat) {
        var images: [Image] = []
        if let url = comment.member.secureAvatarURL,
           let pixels = ImagePixelSize(points: avatarSize, scale: scale) {
            let side = max(160, pixels.width)
            images.append(Image(slot: .avatar, url: Self.thumbnail(url, suffix: "@\(side)w_\(side)h_1e_1c.webp"), pixels: pixels))
        }
        for (index, picture) in pictures.enumerated() {
            guard let url = comment.pictures[index].secureURL, let pixels = picture.pixelSize else { continue }
            let side = pixels.width
            let thumbnail = comment.pictures.count == 1
                ? ViewerImage(url: url).previewURL ?? url
                : Self.thumbnail(url, suffix: "@\(side)w_\(side)h_1e_1c_75q.webp")
            images.append(Image(slot: .picture(index), url: thumbnail, pixels: pixels))
        }
        self.images = images
        var sizes: [URL: Set<CommentEmoteStore.RenderSize>] = [:]
        for placement in message.emotes {
            sizes[placement.emote.url, default: []].insert(placement.emote.size)
        }
        for preview in previews {
            for placement in preview.text.emotes {
                sizes[placement.emote.url, default: []].insert(placement.emote.size)
            }
        }
        emotes = sizes
    }

    @MainActor
    func uncached(store: CommentEmoteStore, pipeline: BiliImagePipeline) -> Self {
        Self(images: images.filter { BiliImageMemoryCache.image(for: $0.url, pixelSize: $0.pixels, pipeline: pipeline) == nil },
             emotes: emotes.filter { store.needsRender(for: $0.key, sizes: $0.value) })
    }

    private static func thumbnail(_ url: URL, suffix: String) -> URL {
        guard ViewerImage.canResize(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let base = parts.percentEncodedPath.split(separator: "@", maxSplits: 1).first else { return url }
        parts.percentEncodedPath = String(base) + suffix
        return parts.url ?? url
    }
}

@MainActor
final class CommentPrefetchController {
    private struct Entry {
        let id: Int
        let task: Task<Void, Never>
    }
    private var pending: [IndexPath: Entry] = [:]
    private var displayed: [ObjectIdentifier: Entry] = [:]

    @discardableResult
    func prefetch(at path: IndexPath, row: CommentRowModel, environment: CommentGeometryEnvironment,
                  store: CommentEmoteStore, pipeline: BiliImagePipeline,
                  geometry: CommentRowGeometry? = nil) -> Task<Void, Never>? {
        guard pending[path] == nil else { return nil }
        let missing = geometry?.resources.uncached(store: store, pipeline: pipeline)
        guard missing?.isEmpty != true else { return nil }
        let task = Task(priority: .utility) {
            let resources: CommentResources
            if let missing {
                resources = missing
            } else {
                guard let prepared = try? await CommentRowGeometry.prepare([row], environment: environment).first,
                      !Task.isCancelled else { return }
                resources = prepared.resources.uncached(store: store, pipeline: pipeline)
            }
            guard !resources.isEmpty, !Task.isCancelled else { return }
            await withTaskGroup(of: Void.self) { group in
                if !resources.emotes.isEmpty {
                    group.addTask { await store.preload(renderSizes: resources.emotes) }
                }
                for image in resources.images {
                    group.addTask {
                        guard await pipeline.prefetchGate.tryEnter() else { return }
                        _ = try? await BiliImageLoader.load(image.url, pixelSize: image.pixels, pipeline: pipeline, prefetch: true)
                        await pipeline.prefetchGate.leave()
                    }
                }
            }
        }
        pending[path] = Entry(id: row.comment.id, task: task)
        return task
    }

    func reconcile(_ idAt: (IndexPath) -> Int?) {
        for (path, entry) in pending where idAt(path) != entry.id {
            pending.removeValue(forKey: path)?.task.cancel()
        }
    }

    func invalidate(ids: Set<Int>) {
        for (path, entry) in pending where ids.contains(entry.id) {
            pending.removeValue(forKey: path)?.task.cancel()
        }
        for (cell, entry) in displayed where ids.contains(entry.id) {
            displayed.removeValue(forKey: cell)?.task.cancel()
        }
    }

    func cancel(at paths: [IndexPath]) {
        for path in paths { pending.removeValue(forKey: path)?.task.cancel() }
    }

    func willDisplay(cellID: ObjectIdentifier, at path: IndexPath, id: Int) {
        if let current = displayed[cellID], current.id != id { didEndDisplaying(cellID: cellID) }
        guard let entry = pending.removeValue(forKey: path) else { return }
        if entry.id == id, displayed[cellID] == nil { displayed[cellID] = entry }
        else { entry.task.cancel() }
    }

    func didEndDisplaying(cellID: ObjectIdentifier) {
        displayed.removeValue(forKey: cellID)?.task.cancel()
    }

    func cancelAll() {
        pending.values.forEach { $0.task.cancel() }
        displayed.values.forEach { $0.task.cancel() }
        pending.removeAll()
        displayed.removeAll()
    }
}
