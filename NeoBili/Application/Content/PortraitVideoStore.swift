import NeoBiliDomain
import Foundation
import Observation
import Synchronization

/// 全列表共用的画幅判断。详情沿用播放预取的请求合并，过滤本身不请求播放地址。
@MainActor @Observable
final class PortraitVideoStore {
    // 限制后台详情补查并发，为用户主动打开的视频留出请求资源。
    nonisolated static let defaultMaximumConcurrentRequests = 6

    struct Request: Sendable {
        let bvid: String
        let requiringDuration: Bool
    }

    struct Metadata {
        var cid: Int? = nil
        let dimension: VideoDimension?
        let durationSeconds: Int?
    }

    private struct Entry: Codable, Sendable {
        let portrait: Bool?
        var dimension: VideoDimension? = nil
        var cid: Int? = nil
        var durationSeconds: Int? = nil
        var durationChecked: Bool? = nil
        let expiresAt: Date
    }

    private static let storageKey = "neobili.portraitVideoCache.v1"
    /// Views observe `metadataRevision` instead of the raw dictionary, preventing
    /// per-entry mutations from invalidating every list on every background lookup.
    @ObservationIgnored private var entries: [String: Entry]
    /// 批量合并后的元数据版本；列表过滤缓存据此判断是否需要重算。
    private(set) var metadataRevision = 0
    @ObservationIgnored private var hasUnpublishedMetadata = false
    @ObservationIgnored private var revisionFlushTask: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let loader: @MainActor (String) async throws -> Metadata
    @ObservationIgnored private let maximumConcurrentRequests: Int
    @ObservationIgnored private let persistence: Persistence
    @ObservationIgnored private var activeResolutions = 0
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var scheduledRevision = 0
    @ObservationIgnored private var persistenceTask: Task<Void, Never>?

    /// UserDefaults is thread-safe. Only this serial queue encodes/writes a
    /// store's snapshots; a late older snapshot cannot replace newer results.
    private final class Persistence: @unchecked Sendable {
        private let defaults: UserDefaults
        private let queue = DispatchQueue(label: "com.elsterlee.NeoBili.metadata-cache", qos: .utility)
        private var savedRevision = 0

        init(defaults: UserDefaults) { self.defaults = defaults }

        func write(_ entries: [String: Entry], revision: Int) async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                queue.async {
                    defer { continuation.resume() }
                    guard revision > self.savedRevision,
                          let data = try? JSONEncoder().encode(entries) else { return }
                    self.defaults.set(data, forKey: "neobili.portraitVideoCache.v1")
                    self.savedRevision = revision
                }
            }
        }
    }
    /// 取消标志由 cancellation handler 同步设置，排队出列时不会错过取消信号。
    private final class CancellationFlag: Sendable {
        private let cancelled = Atomic(false)
        func cancel() { cancelled.store(true, ordering: .sequentiallyConsistent) }
        var isCancelled: Bool { cancelled.load(ordering: .sequentiallyConsistent) }
    }

    private struct Subscriber {
        let flag: CancellationFlag
        let continuation: CheckedContinuation<Void, Never>
    }

    private final class SharedRequest {
        var subscribers: [UUID: Subscriber] = [:]
        var task: Task<Void, Never>?
    }

    @ObservationIgnored private var requests: [String: SharedRequest] = [:]
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var activeRequests = 0

    convenience init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
                     maximumConcurrentRequests: Int = defaultMaximumConcurrentRequests,
                     loader: @escaping @MainActor (String) async throws -> VideoDimension?) {
        self.init(defaults: defaults, now: now, maximumConcurrentRequests: maximumConcurrentRequests, metadataLoader: { bvid in
            Metadata(dimension: try await loader(bvid), durationSeconds: nil)
        })
    }

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         maximumConcurrentRequests: Int = defaultMaximumConcurrentRequests,
         metadataLoader: @escaping @MainActor (String) async throws -> Metadata) {
        self.defaults = defaults
        self.persistence = Persistence(defaults: defaults)
        self.now = now
        self.maximumConcurrentRequests = max(1, maximumConcurrentRequests)
        self.loader = metadataLoader
        let saved = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = saved.filter { $0.value.expiresAt > now() }
    }

    func hasFreshAttempt(bvid: String, requiringDuration: Bool = false) -> Bool {
        guard let entry = entries[bvid] else { return false }
        return entry.expiresAt > now() && (!requiringDuration || entry.durationChecked == true)
    }

    func durationSeconds(bvid: String) -> Int? {
        guard let entry = entries[bvid], entry.expiresAt > now(),
              let duration = entry.durationSeconds, duration > 0 else { return nil }
        return duration
    }

    func dimension(bvid: String, cid: Int?) -> VideoDimension? {
        guard let entry = entries[bvid], entry.expiresAt > now(),
              cid == nil || cid == entry.cid else { return nil }
        return entry.dimension
    }

    func isPortrait(bvid: String) -> Bool? {
        guard let entry = entries[bvid], entry.expiresAt > now() else { return nil }
        return entry.portrait
    }

    /// 页面离开、开关关闭或列表变化时，停止继续排入新请求。
    /// 已开始的共享请求完成后仍保存结果，其他页面可继续复用。
    func resolve(_ bvids: [String], requiringDuration: Bool = false) async {
        await resolveRequests(bvids.map { Request(bvid: $0, requiringDuration: requiringDuration) })
    }

    func resolveRequests(_ requests: [Request]) async {
        guard !Task.isCancelled else { return }
        activeResolutions += 1
        var requirements: [String: Bool] = [:]
        var order: [String] = []
        for request in requests where !request.bvid.isEmpty {
            if requirements[request.bvid] == nil { order.append(request.bvid) }
            requirements[request.bvid] = (requirements[request.bvid] ?? false) || request.requiringDuration
        }
        let pending = order.compactMap { bvid -> Request? in
            let duration = requirements[bvid] == true
            guard !hasFreshAttempt(bvid: bvid, requiringDuration: duration) else { return nil }
            return Request(bvid: bvid, requiringDuration: duration)
        }
        var iterator = pending.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<maximumConcurrentRequests {
                guard !Task.isCancelled, let request = iterator.next() else { break }
                group.addTask { await self.resolveOne(request.bvid, requiringDuration: request.requiringDuration) }
            }
            for await _ in group {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                if let request = iterator.next() {
                    group.addTask { await self.resolveOne(request.bvid, requiringDuration: request.requiringDuration) }
                }
            }
        }
        activeResolutions -= 1
        flushMetadataRevisionNow()
        // A page of results is persisted together, after classification has
        // already reached visible lists. Await durability without blocking UI.
        await persistChanges()
    }

    private func resolveOne(_ bvid: String, requiringDuration: Bool) async {
        guard !Task.isCancelled, !hasFreshAttempt(bvid: bvid, requiringDuration: requiringDuration) else { return }
        let subscriberID = UUID()
        let flag = CancellationFlag()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard !flag.isCancelled, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                let request: SharedRequest
                if let existing = requests[bvid] { request = existing }
                else {
                    request = SharedRequest()
                    requests[bvid] = request
                    queue.append(bvid)
                }
                request.subscribers[subscriberID] = Subscriber(flag: flag, continuation: continuation)
                startQueuedRequests()
            }
        } onCancel: {
            flag.cancel()
            Task { @MainActor in self.cancelSubscriber(subscriberID, bvid: bvid) }
        }
    }

    private func cancelSubscriber(_ id: UUID, bvid: String) {
        guard let request = requests[bvid], let subscriber = request.subscribers.removeValue(forKey: id) else { return }
        subscriber.continuation.resume()
        // 已开始的共享请求照常缓存结果；还在排队且无人等待的请求直接移除。
        if request.task == nil, request.subscribers.isEmpty {
            requests[bvid] = nil
            queue.removeAll { $0 == bvid }
        }
    }

    private func startQueuedRequests() {
        while activeRequests < maximumConcurrentRequests, !queue.isEmpty {
            let bvid = queue.removeFirst()
            guard let request = requests[bvid], request.task == nil else { continue }
            let cancelled = request.subscribers.filter { $0.value.flag.isCancelled }.map(\.key)
            for id in cancelled {
                request.subscribers.removeValue(forKey: id)?.continuation.resume()
            }
            guard !request.subscribers.isEmpty else {
                requests[bvid] = nil
                continue
            }
            activeRequests += 1
            request.task = Task {
                await self.fetch(bvid)
                let subscribers = request.subscribers.values
                request.subscribers.removeAll()
                self.requests[bvid] = nil
                request.task = nil
                self.activeRequests -= 1
                subscribers.forEach { $0.continuation.resume() }
                self.startQueuedRequests()
                // All page waiters may have cancelled while a shared lookup
                // was in flight. Its useful result still needs to reach disk.
                if self.activeResolutions == 0 { await self.persistChanges() }
            }
        }
    }

    private func scheduleMetadataRevisionPublish() {
        hasUnpublishedMetadata = true
        guard revisionFlushTask == nil else { return }
        revisionFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            self?.flushMetadataRevisionNow()
        }
    }

    private func flushMetadataRevisionNow() {
        revisionFlushTask?.cancel()
        revisionFlushTask = nil
        guard hasUnpublishedMetadata else { return }
        hasUnpublishedMetadata = false
        metadataRevision += 1
    }

    private func fetch(_ bvid: String) async {
        let metadata = try? await loader(bvid)
        let portrait = metadata?.dimension.flatMap { $0.isValid ? $0.isPortrait : nil }
        // 已知结果保留七天；失败或详情也无尺寸时冷却五分钟，不能永久当作横屏。
        entries[bvid] = Entry(portrait: portrait,
                              dimension: portrait == nil ? nil : metadata?.dimension, cid: metadata?.cid,
                              durationSeconds: metadata?.durationSeconds,
                              durationChecked: true,
                              expiresAt: now().addingTimeInterval(portrait == nil ? 300 : 7 * 86_400))
        revision += 1
        scheduleMetadataRevisionPublish()
        // Batch-evict down to 1,800 when exceeding 2,000 instead of O(N) min per insert.
        if entries.count > 2_000 {
            let overflow = entries.count - 1_800
            let expiredKeys = entries.sorted { $0.value.expiresAt < $1.value.expiresAt }.prefix(overflow).map(\.key)
            for key in expiredKeys { entries[key] = nil }
        }
    }

    private func persistChanges() async {
        flushMetadataRevisionNow()
        if revision != scheduledRevision {
            let cutoff = now()
            if entries.values.contains(where: { $0.expiresAt <= cutoff }) {
                entries = entries.filter { $0.value.expiresAt > cutoff }
            }
            let snapshot = entries
            let version = revision
            let persistence = persistence
            scheduledRevision = version
            persistenceTask = Task { await persistence.write(snapshot, revision: version) }
        }
        let version = scheduledRevision
        await persistenceTask?.value
        if scheduledRevision == version { persistenceTask = nil }
    }
}
