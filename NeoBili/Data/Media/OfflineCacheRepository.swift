import Foundation
import ImageIO
import NeoBiliDomain

public actor OfflineCacheRepository {
    private struct Manifest: Codable {
        var completed: [String: OfflineCacheEntry] = [:]
        var pending: [String: OfflineCacheEntry] = [:]
        var retired: [UUID] = []
    }
    private let directory: URL
    private let transport: any OfflineCacheTransport
    private let prepare: @Sendable (OfflineCacheEntry) async throws -> OfflinePreparedResources
    private let accountID: @Sendable () async -> String?
    private let capacity: @Sendable () -> Int64
    private let backgroundFinished: @Sendable (String) async -> Void
    private var manifest = Manifest()
    private var loaded = false
    private var started = false
    private var starting = false
    private var startupEvents: [OfflineTransferEvent] = []
    private var available = false
    private var cellular = false
    private var active: Set<String> = []
    private var onlinePlaybackActive = false
    private var transferLimit: Int { onlinePlaybackActive ? 2 : 8 }
    private var preparations: [String: Task<Void, Never>] = [:]
    private var preparationIDs: [String: UUID] = [:]
    private var operationIDs: [String: UUID] = [:]
    private var accountChangeID = UUID()
    private var observation: Task<Void, Never>?
    private var observers: [UUID: AsyncStream<OfflineCacheSnapshot>.Continuation] = [:]
    private var leases: [UUID: UUID] = [:]
    private var samples: [String: (bytes: Int64, date: Date, speed: Double)] = [:]
    private var lastPublish = Date.distantPast
    private var storageError: String?

    init(directory: URL, transport: any OfflineCacheTransport,
         prepare: @escaping @Sendable (OfflineCacheEntry) async throws -> OfflinePreparedResources,
         accountID: @escaping @Sendable () async -> String?,
         capacity: @escaping @Sendable () -> Int64 = { Int64.max },
         backgroundFinished: @escaping @Sendable (String) async -> Void = { _ in }) {
        self.directory = directory; self.transport = transport; self.prepare = prepare
        self.accountID = accountID; self.capacity = capacity; self.backgroundFinished = backgroundFinished
    }

    public static func live(client: APIClient, identity: DeviceIdentity,
                            backgroundFinished: @escaping @Sendable (String) async -> Void) -> OfflineCacheRepository {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfflineVideos", isDirectory: true)
        return OfflineCacheRepository(directory: directory,
            transport: BackgroundCacheTransport(directory: directory, enabled: !AppNetwork.isRegression),
            prepare: { try await OfflineCachePreparation.prepare($0, client: client, identity: identity) },
            accountID: { await identity.appAccount().mid.map(String.init) },
            capacity: {
                (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage ?? Int64.max
            }, backgroundFinished: backgroundFinished)
    }

    public nonisolated var service: OfflineCacheService {
        OfflineCacheService(updates: { await self.updates() },
            enqueue: { try await self.enqueue($0, quality: $1, audioQuality: $2, replace: $3) },
            pause: { _ = try await self.pause($0) }, resume: { try await self.resume($0, allowsCellular: $1) },
            cancel: { try await self.cancel($0) }, delete: { try await self.delete($0) },
            playback: { try await self.playback($0) }, releasePlayback: { await self.release($0) },
            setOnlinePlaybackActive: { await self.setOnlinePlaybackActive($0) },
            acquireFileLease: { await self.acquireLease(for: $0) })
    }

    nonisolated static func cleanTransfersDirectory(in directory: URL) {
        let spool = directory.appendingPathComponent("Transfers", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: spool,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for item in items {
            try? FileManager.default.removeItem(at: item)
        }
    }

    public func start() async {
        guard !started else { return }
        started = true; starting = true
        defer { starting = false; publish(); schedule() }
        do {
            try load()
            observation = Task { [weak self, transport] in
                for await event in transport.events {
                    guard !Task.isCancelled else { break }
                    await self?.receive(event)
                }
            }
            let existing = await transport.existingTokens()
            let account = await accountID()
            var allowed = Set<String>()
            for id in Array(manifest.pending.keys) {
                guard var entry = manifest.pending[id] else { continue }
                if entry.accountID != account { entry.state = .accountPaused }
                if entry.state == .preparing { entry.state = .queued }
                manifest.pending[id] = entry
                if entry.state.canSchedule {
                    for resource in entry.resources where !resource.isComplete {
                        allowed.insert(token(entry, resource))
                    }
                }
            }
            // A finished background task can deliver its file before allTasks returns.
            active = allowed
            for token in existing.subtracting(allowed) { await transport.cancel(token: token) }
            try persist()
            while !startupEvents.isEmpty {
                let events = startupEvents; startupEvents = []
                for event in events { await process(event) }
            }
            if !(transport is BackgroundCacheTransport) {
                Self.cleanTransfersDirectory(in: directory)
            }
            active.formIntersection(existing)
        } catch { storageError = error.localizedDescription }
    }

    private func load() throws {
        guard !loaded else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var root = directory; try root.setResourceValues(values)
        let file = directory.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: file.path) {
            manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: file))
        }
        loaded = true
    }

    private func persist() throws {
        try commit(manifest)
    }

    private func commit(_ next: Manifest) throws {
        try JSONEncoder().encode(next).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        manifest = next
        let removable = manifest.retired.filter { !leases.values.contains($0) }
        if !removable.isEmpty {
            // The new manifest is durable before an older version can be removed.
            for generation in removable {
                if (try? removeFiles(generation)) != nil { manifest.retired.removeAll { $0 == generation } }
            }
            try? JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        }
        storageError = nil
    }

    private struct TokenLocation {
        let entryID: String
        let index: Int
        let generation: UUID
        let transferID: UUID
        let resourceID: String
    }
    private var tokenIndex: [String: TokenLocation] = [:]
    private var cachedAvailableBytes: Int64?
    private var lastCapacityCheck: Date?

    private func folder(_ generation: UUID) -> URL { directory.appendingPathComponent(generation.uuidString, isDirectory: true) }
    private func token(_ entry: OfflineCacheEntry, _ resource: OfflineResource) -> String {
        entry.generation.uuidString + "/" + resource.transferID.uuidString + "/" + resource.id
    }
    private func resourceLocation(_ token: String) -> (String, Int)? {
        if let loc = tokenIndex[token],
           let entry = manifest.pending[loc.entryID],
           entry.generation == loc.generation,
           entry.resources.indices.contains(loc.index) {
            let resource = entry.resources[loc.index]
            if resource.transferID == loc.transferID && resource.id == loc.resourceID {
                return (loc.entryID, loc.index)
            }
        }
        // Rebuild O(1) index on miss so subsequent 300-1200/s progress callbacks allocate zero strings.
        tokenIndex.removeAll(keepingCapacity: true)
        var found: (String, Int)?
        for (id, entry) in manifest.pending {
            for (idx, resource) in entry.resources.enumerated() {
                let key = self.token(entry, resource)
                tokenIndex[key] = TokenLocation(
                    entryID: id, index: idx, generation: entry.generation,
                    transferID: resource.transferID, resourceID: resource.id
                )
                if key == token { found = (id, idx) }
            }
        }
        return found
    }

    private func cachedCapacity(forceRefresh: Bool = false) -> Int64 {
        let now = Date()
        if !forceRefresh, let cached = cachedAvailableBytes, let last = lastCapacityCheck, now.timeIntervalSince(last) < 5 {
            return cached
        }
        let value = capacity()
        cachedAvailableBytes = value
        lastCapacityCheck = now
        return value
    }

    func snapshot(refreshCapacity: Bool = false) -> OfflineCacheSnapshot {
        var value = OfflineCacheSnapshot()
        value.completed = manifest.completed.values.sorted { $0.createdAt > $1.createdAt }
        value.tasks = manifest.pending.values.sorted { $0.createdAt < $1.createdAt }
        value.availableBytes = cachedCapacity(forceRefresh: refreshCapacity); value.error = storageError
        for entry in value.completed + value.tasks {
            if let cover = entry.resources.first(where: { $0.kind == .cover && $0.isComplete }) {
                value.coverURLs[entry.generation] = folder(entry.generation).appendingPathComponent(cover.filename)
            }
        }
        for entry in value.tasks where entry.state == .downloading {
            value.speeds[entry.id] = entry.resources.reduce(0) { $0 + (samples[token(entry, $1)]?.speed ?? 0) }
        }
        return value
    }

    private func publish(refreshCapacity: Bool = false) {
        guard !observers.isEmpty else {
            lastPublish = Date()
            return
        }
        let value = snapshot(refreshCapacity: refreshCapacity)
        for observer in observers.values { observer.yield(value) }
        lastPublish = Date()
    }

    private func updates() async -> AsyncStream<OfflineCacheSnapshot> {
        await start()
        let id = UUID()
        let stream = AsyncStream<OfflineCacheSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = stream.continuation
        stream.continuation.yield(snapshot(refreshCapacity: true))
        stream.continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        return stream.stream
    }
    private func removeObserver(_ id: UUID) { observers[id] = nil }

    func enqueue(_ videos: [OfflineVideo], quality: Int, audioQuality: Int, replace: Bool) async throws {
        await start(); try load()
        guard videos.allSatisfy({ $0.cid > 0 && !$0.bvid.isEmpty }) else { throw OfflineCacheError.invalidResource }
        let account = await accountID()
        var next = manifest
        var replaced: [OfflineCacheEntry] = []
        for video in videos {
            let existing = [next.completed[video.id], next.pending[video.id]].compactMap { $0 }
            if existing.contains(where: { $0.matches(videoID: video.id, quality: quality) }) { continue }
            if !existing.isEmpty && !replace { continue }
            if let old = next.pending[video.id] {
                replaced.append(old)
                next.retired.append(old.generation)
            }
            var entry = OfflineCacheEntry(video: video, quality: quality, accountID: account)
            entry.audioQuality = audioQuality
            next.pending[video.id] = entry
        }
        try commit(next)
        await cancelTransfers(replaced)
        publish(); schedule()
    }

    @discardableResult func pause(_ id: String, state: OfflineCacheState = .paused) async throws -> UUID? {
        guard var entry = manifest.pending[id] else { return nil }
        let operation = UUID()
        let oldResources = entry.resources
        for index in entry.resources.indices where !entry.resources[index].isComplete {
            entry.resources[index].transferID = UUID()
        }
        entry.state = state
        var next = manifest
        next.pending[id] = entry
        try commit(next)
        operationIDs[id] = operation
        preparations.removeValue(forKey: id)?.cancel()
        preparationIDs[id] = nil
        publish()
        for resource in oldResources where !resource.isComplete {
            let key = token(entry, resource)
            active.remove(key); samples[key] = nil
            let data = await transport.pause(token: key)
            guard operationIDs[id] == operation, manifest.pending[id]?.generation == entry.generation,
                  let index = manifest.pending[id]?.resources.firstIndex(where: { $0.id == resource.id }) else { continue }
            if let data { manifest.pending[id]?.resources[index].resumeData = data }
        }
        try persist(); publish(); schedule()
        return operation
    }

    func resume(_ id: String, allowsCellular: Bool) async throws {
        guard let entry = manifest.pending[id] else { return }
        let operation = try await pause(id)
        let account = await accountID()
        guard operationIDs[id] == operation, manifest.pending[id]?.generation == entry.generation else { return }
        var next = manifest
        next.pending[id]?.accountID = account
        next.pending[id]?.allowsCellular = allowsCellular || entry.allowsCellular
        next.pending[id]?.state = .queued
        next.pending[id]?.message = nil
        try commit(next)
        // Re-resolve expired URLs; completed resources are retained by identity.
        if entry.state == .failed || entry.state == .accountPaused { refreshRequired.insert(id) }
        publish(); schedule()
    }

    private var refreshRequired = Set<String>()

    func cancel(_ id: String) async throws {
        guard let entry = manifest.pending[id] else { return }
        var next = manifest
        next.pending[id] = nil
        next.retired.append(entry.generation)
        try commit(next)
        await cancelTransfers([entry])
        publish(); schedule()
    }

    private func cancelTransfers(_ entries: [OfflineCacheEntry]) async {
        var tokens: [String] = []
        for entry in entries {
            preparations.removeValue(forKey: entry.id)?.cancel()
            refreshRequired.remove(entry.id)
            preparationIDs[entry.id] = nil
            operationIDs[entry.id] = nil
            for resource in entry.resources {
                let key = token(entry, resource)
                active.remove(key)
                samples[key] = nil
                tokens.append(key)
            }
        }
        for key in tokens { await transport.cancel(token: key) }
    }

    func delete(_ ids: [String]) async throws {
        var next = manifest
        var cancelled: [OfflineCacheEntry] = []
        for id in ids {
            if let pending = next.pending.removeValue(forKey: id) {
                cancelled.append(pending)
                next.retired.append(pending.generation)
            }
            if let completed = next.completed.removeValue(forKey: id) { next.retired.append(completed.generation) }
        }
        try commit(next)
        await cancelTransfers(cancelled)
        publish(); schedule()
    }

    public func accountDidChange() async {
        let change = UUID()
        accountChangeID = change
        await start()
        let account = await accountID()
        for id in Array(manifest.pending.keys) {
            guard accountChangeID == change else { return }
            // A transport pause can suspend while another download resumes or is replaced.
            guard let entry = manifest.pending[id], entry.accountID != account,
                  entry.state != .accountPaused else { continue }
            do { try await pause(id, state: .accountPaused) }
            catch { storageError = error.localizedDescription; publish() }
        }
    }

    private func setOnlinePlaybackActive(_ active: Bool) {
        guard !Task.isCancelled, onlinePlaybackActive != active else { return }
        onlinePlaybackActive = active
        schedule()
    }

    private func schedule() {
        guard loaded, !starting, storageError == nil else { return }
        for entry in manifest.pending.values.sorted(by: { $0.createdAt < $1.createdAt }) where entry.state.canSchedule {
            guard available, !cellular || entry.allowsCellular else {
                manifest.pending[entry.id]?.state = .waitingForNetwork
                continue
            }
            guard preparations[entry.id] == nil else { continue }
            if entry.resources.isEmpty || refreshRequired.contains(entry.id) {
                guard preparations.count < (onlinePlaybackActive ? 1 : 3) else { continue }
                manifest.pending[entry.id]?.state = .preparing
                let preparationID = UUID(); preparationIDs[entry.id] = preparationID
                preparations[entry.id] = Task(priority: .utility) { [weak self, prepare] in
                    do { let result = try await prepare(entry); try Task.checkCancellation(); await self?.prepared(entry, result, requestID: preparationID) }
                    catch { await self?.preparationFailed(entry, error, requestID: preparationID) }
                }
            } else {
                if entry.resources.allSatisfy(\.isComplete) {
                    do { try completeIfReady(entry.id) }
                    catch { storageError = error.localizedDescription }
                    continue
                }
                var hasActiveTransfer = false
                for resource in entry.resources where !resource.isComplete {
                    let key = token(entry, resource)
                    if active.contains(key) {
                        hasActiveTransfer = true
                        continue
                    }
                    guard active.count < transferLimit else { continue }
                    hasActiveTransfer = true
                    active.insert(key)
                    Task(priority: .utility) { [weak self, transport] in
                        await self?.beginTransfer(entry, resource, transport: transport)
                    }
                }
                manifest.pending[entry.id]?.state = hasActiveTransfer ? .downloading : .queued
            }
        }
        publish()
    }

    private func requiredAvailableBytes(for resource: OfflineResource, excludingToken key: String) -> Int64 {
        let ownRemaining = max(Int64(1_048_576), resource.expectedBytes - resource.receivedBytes)
        var inFlightReserved: Int64 = 0
        for activeKey in active where activeKey != key {
            guard let (entryID, index) = resourceLocation(activeKey),
                  let other = manifest.pending[entryID]?.resources[index],
                  !other.isComplete else { continue }
            let remaining = max(Int64(0), other.expectedBytes - other.receivedBytes)
            let (sum, overflow) = inFlightReserved.addingReportingOverflow(remaining)
            inFlightReserved = overflow ? Int64.max : sum
        }
        let (total, overflow) = ownRemaining.addingReportingOverflow(inFlightReserved)
        return overflow ? Int64.max : total
    }

    private func beginTransfer(_ entry: OfflineCacheEntry, _ resource: OfflineResource, transport: any OfflineCacheTransport) async {
        let key = token(entry, resource)
        guard active.contains(key), manifest.pending[entry.id]?.state.canSchedule == true else { active.remove(key); return }
        do {
            guard capacity() > requiredAvailableBytes(for: resource, excludingToken: key) else { throw OfflineCacheError.storageFull }
            try await transport.start(token: key, url: resource.url, cellular: entry.allowsCellular, resumeData: resource.resumeData)
            if !active.contains(key) { await transport.cancel(token: key) }
        } catch {
            await receive(.failed(key, error.localizedDescription, nil, error is OfflineCacheError))
        }
    }

    private func prepared(_ original: OfflineCacheEntry, _ result: OfflinePreparedResources, requestID: UUID) async {
        let account = await accountID()
        guard var entry = manifest.pending[original.id], entry.generation == original.generation,
              preparationIDs[entry.id] == requestID, !Task.isCancelled, entry.state.canSchedule else { return }
        preparations[entry.id] = nil; refreshRequired.remove(entry.id)
        do {
            guard entry.accountID == account else { try await pause(entry.id, state: .accountPaused); return }
            let previous = Dictionary(entry.resources.map { ($0.id, $0) },
                                      uniquingKeysWith: { existing, incoming in existing.isComplete ? existing : incoming })
            entry.resources = result.resources.map { resource in
                guard let old = previous[resource.id], old.isComplete else {
                    var next = resource
                    if let old = previous[resource.id], old.url == resource.url {
                        next.resumeData = old.resumeData; next.receivedBytes = old.receivedBytes
                    }
                    return next
                }
                return old
            }
            entry.audioQuality = result.audioQuality; entry.width = result.width; entry.height = result.height
            entry.chapters = result.chapters
            entry.state = .queued
            try FileManager.default.createDirectory(at: folder(entry.generation), withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            manifest.pending[entry.id] = entry
            try completeIfReady(entry.id)
        } catch { await preparationFailed(original, error, requestID: requestID) }
        if preparationIDs[entry.id] == requestID { preparationIDs[entry.id] = nil }
        publish(); schedule()
    }

    private func preparationFailed(_ entry: OfflineCacheEntry, _ error: Error, requestID: UUID) async {
        guard manifest.pending[entry.id]?.generation == entry.generation, preparationIDs[entry.id] == requestID else { return }
        preparationIDs[entry.id] = nil
        preparations[entry.id] = nil
        guard manifest.pending[entry.id]?.state.canSchedule == true else { return }
        manifest.pending[entry.id]?.state = available ? .failed : .waitingForNetwork
        manifest.pending[entry.id]?.message = error.localizedDescription
        do { try persist() } catch { storageError = error.localizedDescription }
        publish(); schedule()
    }

    private func receive(_ event: OfflineTransferEvent) async {
        if starting { startupEvents.append(event); return }
        await process(event)
    }

    private func process(_ event: OfflineTransferEvent) async {
        switch event {
        case .network(let available, let cellular):
            self.available = available; self.cellular = cellular
            schedule()
        case .progress(let key, let received, let expected):
            guard active.contains(key), let (id, index) = resourceLocation(key) else { return }
            manifest.pending[id]?.resources[index].receivedBytes = received
            if expected > 0 { manifest.pending[id]?.resources[index].expectedBytes = expected }
            let now = Date(), previous = samples[key]
            let elapsed = now.timeIntervalSince(previous?.date ?? now)
            if previous == nil || elapsed >= 0.5 {
                samples[key] = (received, now, elapsed > 0 ? max(0, Double(received - (previous?.bytes ?? received)) / elapsed) : 0)
            }
            if now.timeIntervalSince(lastPublish) >= 0.25 { publish() }
        case .downloaded(let key, let file, let status, let expected):
            defer { try? FileManager.default.removeItem(at: file) }
            active.remove(key)
            guard let (id, index) = resourceLocation(key), let entry = manifest.pending[id],
                  entry.state != .paused, entry.state != .accountPaused,
                  !entry.resources[index].isComplete else { return }
            samples[key] = nil
            do {
                guard (200...299).contains(status) else { throw URLError(.badServerResponse) }
                let size = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                guard size > 0, expected < 0 || size == expected else { throw OfflineCacheError.invalidResource }
                let resourceKind = entry.resources[index].kind
                let resourceFilename = entry.resources[index].filename
                let entryGeneration = entry.generation
                try await Self.validateOffActor(file, kind: resourceKind)
                guard let currentEntry = manifest.pending[id], currentEntry.generation == entryGeneration,
                      currentEntry.state != .paused, currentEntry.state != .accountPaused,
                      currentEntry.resources.indices.contains(index),
                      !currentEntry.resources[index].isComplete else { return }
                let targetFolder = folder(entryGeneration)
                try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                let destination = targetFolder.appendingPathComponent(resourceFilename)
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: file)
                } else {
                    try FileManager.default.moveItem(at: file, to: destination)
                }
                manifest.pending[id]?.resources[index].isComplete = true
                manifest.pending[id]?.resources[index].receivedBytes = size
                manifest.pending[id]?.resources[index].expectedBytes = size
                manifest.pending[id]?.resources[index].resumeData = nil
                try completeIfReady(id)
            } catch {
                // 校验资源期间可能已取消并重新入队，旧下载不能改变新任务的 CDN。
                guard resourceLocation(key) != nil else { return }
                if !rotateToBackupURLIfPossible(entryID: id, resourceIndex: index) {
                    await fail(key, id: id, message: error.localizedDescription, resumeData: nil)
                }
            }
            publish(refreshCapacity: true); schedule()
        case .failed(let key, let message, let resume, let diskFull):
            guard active.remove(key) != nil, let (id, index) = resourceLocation(key) else { return }
            if !diskFull, available, manifest.pending[id]?.resources[index].resumeData != nil {
                manifest.pending[id]?.resources[index].resumeData = nil
                manifest.pending[id]?.resources[index].receivedBytes = 0
                manifest.pending[id]?.resources[index].transferID = UUID()
                do { try persist() } catch { storageError = error.localizedDescription }
                schedule()
                return
            }
            if !diskFull, rotateToBackupURLIfPossible(entryID: id, resourceIndex: index) {
                return
            }
            await fail(key, id: id, message: diskFull ? OfflineCacheError.storageFull.localizedDescription : message, resumeData: resume)
        case .finishedEvents(let identifier):
            do { try persist() } catch { storageError = error.localizedDescription; publish() }
            await backgroundFinished(identifier)
        }
    }

    private func rotateToBackupURLIfPossible(entryID id: String, resourceIndex index: Int) -> Bool {
        guard var entry = manifest.pending[id],
              entry.state.canSchedule,
              entry.resources.indices.contains(index),
              !entry.resources[index].isComplete,
              !entry.resources[index].backupURLs.isEmpty,
              available,
              (!cellular || entry.allowsCellular) else {
            return false
        }
        let nextURL = entry.resources[index].backupURLs.removeFirst()
        entry.resources[index].url = nextURL
        entry.resources[index].resumeData = nil
        entry.resources[index].receivedBytes = 0
        entry.resources[index].transferID = UUID()
        manifest.pending[id] = entry
        do { try persist() } catch { storageError = error.localizedDescription }
        publish()
        schedule()
        return true
    }

    private func fail(_ key: String, id: String, message: String, resumeData: Data?) async {
        guard let (_, index) = resourceLocation(key) else { return }
        manifest.pending[id]?.resources[index].resumeData = resumeData
        let waitsForNetwork = !available || (cellular && manifest.pending[id]?.allowsCellular == false)
        manifest.pending[id]?.state = waitsForNetwork ? .waitingForNetwork : .failed
        manifest.pending[id]?.message = message
        // Other resources may finish, but this item remains outside the completed library.
        samples[key] = nil
        do { try persist() } catch { storageError = error.localizedDescription }
        publish(); schedule()
    }

    private func completeIfReady(_ id: String) throws {
        guard var entry = manifest.pending[id], !entry.resources.isEmpty,
              entry.resources.allSatisfy(\.isComplete) else { try persist(); return }
        var next = manifest
        entry.state = .completed; entry.message = nil
        if let old = next.completed[id] { next.retired.append(old.generation) }
        next.completed[id] = entry
        next.pending[id] = nil
        try commit(next)
    }

    private func removeFiles(_ generation: UUID) throws {
        let path = folder(generation)
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
    }

    func playback(_ id: String) async throws -> OfflinePlaybackDescriptor {
        await start(); try load()
        guard let entry = manifest.completed[id] else { throw OfflineCacheError.missingFile }
        let root = folder(entry.generation)
        for resource in entry.resources {
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent(resource.filename).path) else {
                throw OfflineCacheError.missingFile
            }
        }
        let videos = entry.resources.filter { $0.kind == .video }.map { root.appendingPathComponent($0.filename) }
        guard !videos.isEmpty else { throw OfflineCacheError.missingFile }
        let audio = entry.resources.first { $0.kind == .audio }.map { root.appendingPathComponent($0.filename) }
        let cover = entry.resources.first { $0.kind == .cover }.map { root.appendingPathComponent($0.filename) }
        let danmakuURL = entry.resources.first { $0.kind == .danmaku }.map { root.appendingPathComponent($0.filename) }
        let subtitleInputs = entry.resources.filter { $0.kind == .subtitle }.map {
            (id: $0.id, language: $0.language ?? "", title: $0.title ?? "", url: root.appendingPathComponent($0.filename))
        }
        let lease = UUID(); leases[lease] = entry.generation
        do {
            let (danmaku, subtitles) = try await Self.loadPlaybackTextOffActor(danmakuURL: danmakuURL, subtitles: subtitleInputs)
            return .init(leaseID: lease, entry: entry, videoURLs: videos, audioURL: audio, coverURL: cover,
                         danmaku: danmaku, subtitles: subtitles)
        } catch {
            leases.removeValue(forKey: lease)
            throw error
        }
    }

    @concurrent
    private static func loadPlaybackTextOffActor(
        danmakuURL: URL?,
        subtitles: [(id: String, language: String, title: String, url: URL)]
    ) async throws -> ([DanmakuItem], [OfflineSubtitleTrack]) {
        let danmaku = try danmakuURL.map { try DanmakuLoader.parseValidated(Data(contentsOf: $0)) } ?? []
        let tracks = try subtitles.map { item in
            OfflineSubtitleTrack(id: item.id, language: item.language, title: item.title,
                                 cues: try OfflineSubtitleTrack.decode(Data(contentsOf: item.url)))
        }
        return (danmaku, tracks)
    }

    @concurrent
    private static func validateOffActor(_ file: URL, kind: OfflineResource.Kind) async throws {
        try validate(file, kind: kind)
    }

    public func acquireLease(for fileURL: URL) async -> UUID? {
        await start()
        try? load()
        guard fileURL.isFileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let rootPath = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let targetPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard targetPath.hasPrefix(prefix) else { return nil }
        let relative = String(targetPath.dropFirst(prefix.count))
        guard let generationPart = relative.split(separator: "/").first,
              let generation = UUID(uuidString: String(generationPart)) else {
            return nil
        }
        let knownGeneration = manifest.completed.values.contains(where: { $0.generation == generation })
            || manifest.pending.values.contains(where: { $0.generation == generation })
            || manifest.retired.contains(generation)
        guard knownGeneration else { return nil }
        let lease = UUID()
        leases[lease] = generation
        return lease
    }

    public func releaseLease(_ id: UUID) {
        release(id)
    }

    private func release(_ id: UUID) {
        guard let generation = leases.removeValue(forKey: id), !leases.values.contains(generation),
              manifest.retired.contains(generation) else { return }
        do { try removeFiles(generation); manifest.retired.removeAll { $0 == generation }; try persist() }
        catch { storageError = error.localizedDescription }
        publish()
    }

    private static func validate(_ file: URL, kind: OfflineResource.Kind) throws {
        switch kind {
        case .danmaku: _ = try DanmakuLoader.parseValidated(Data(contentsOf: file))
        case .subtitle: _ = try OfflineSubtitleTrack.decode(Data(contentsOf: file))
        case .cover:
            guard let image = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(image) > 0 else {
                throw OfflineCacheError.invalidResource
            }
        case .video, .audio:
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let header = try handle.read(upToCount: 32) ?? Data()
            guard ["ftyp", "moov", "moof", "styp", "FLV"].contains(where: { header.range(of: Data($0.utf8)) != nil }) else {
                throw OfflineCacheError.invalidResource
            }
        }
    }
}
