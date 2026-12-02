import Foundation
import NeoBiliCore

/// App recommendations omit avatars. Resolve by UP ID, coalesce duplicates and
/// keep at most two metadata requests active instead of fetching every video detail.
actor OwnerAvatarCache {
    private struct Entry {
        let url: URL?
        let expiresAt: Date
    }
    private var entries: [Int: Entry] = [:]
    private let requests = ImageRequestPool<Int, URL?>()
    private let requestSlots = ImageDecodeGate(limit: 2)
    private let loader: @Sendable (Int) async throws -> URL?

    init(loader: @escaping @Sendable (Int) async throws -> URL?) { self.loader = loader }

    func url(for mid: Int) async -> URL? {
        guard mid > 0, !Task.isCancelled else { return nil }
        if let entry = entries[mid], entry.expiresAt > Date() { return entry.url }
        return try? await requests.value(for: mid) {
            try await self.load(mid)
        }
    }

    private func load(_ mid: Int) async throws -> URL? {
        if let entry = entries[mid], entry.expiresAt > Date() { return entry.url }
        try await requestSlots.enter()
        let result = Task.isCancelled ? nil : (try? await loader(mid))
        await requestSlots.leave()
        try Task.checkCancellation()

        if entries.count >= 256, let oldest = entries.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
            entries[oldest] = nil
        }
        entries[mid] = Entry(url: result, expiresAt: Date().addingTimeInterval(result == nil ? 15 : 3_600))
        return result
    }
}
