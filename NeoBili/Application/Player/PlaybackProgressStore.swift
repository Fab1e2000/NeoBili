import Foundation
import Observation

extension Notification.Name {
    static let playbackProgressDidChange = Notification.Name("NeoBili.playbackProgressDidChange")
}

struct PlaybackProgressUpdate: Equatable, Sendable {
    let bvid: String
    let cid: Int
    /// `nil` 表示已播完或回退到开头，进度记录已清除。
    let position: TimeInterval?
    let duration: TimeInterval?
    let storageNamespace: String?
}

/// 本机续播记录不依赖登录或历史记录接口；分 P 用 cid 分开保存。
@MainActor
@Observable
final class PlaybackProgressStore {
    static let offlineStorageNamespace = "offline"
    private static let legacyOfflineSuiteName = "neobili.offline-progress"

    /// 每次落盘或移除进度时递增，供列表或视图按需刷新本地播放进度条。
    private(set) var progressRevision = 0

    @ObservationIgnored private let storageNamespace: String?
    @ObservationIgnored private let legacyStorageKey: String
    @ObservationIgnored private let indexKey: String
    @ObservationIgnored private let timestampsKey: String
    @ObservationIgnored private let entryPrefix: String

    private struct Entry: Codable {
        let position: TimeInterval
        let duration: TimeInterval?
        let updatedAt: Date
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let maximumEntries: Int
    @ObservationIgnored private let decoder = JSONDecoder()
    @ObservationIgnored private let encoder = JSONEncoder()
    @ObservationIgnored private lazy var keys = Set(defaults.stringArray(forKey: indexKey) ?? [])
    @ObservationIgnored private lazy var timestamps: [String: TimeInterval] =
        (defaults.dictionary(forKey: timestampsKey) as? [String: TimeInterval]) ?? [:]
    @ObservationIgnored private var decodedEntries: [String: Entry] = [:]

    /// 统一的离线缓存播放进度存储：固定走 `defaults` + `"offline"` 命名空间，
    /// 并在首次访问 `.standard` 时无损迁移历史 `neobili.offline-progress` suite 中的旧记录。
    static func offline(
        defaults: UserDefaults = .standard,
        maximumEntries: Int = 2_000,
        notificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init
    ) -> PlaybackProgressStore {
        let store = PlaybackProgressStore(
            defaults: defaults,
            maximumEntries: maximumEntries,
            storageNamespace: offlineStorageNamespace,
            notificationCenter: notificationCenter,
            now: now
        )
        if defaults === UserDefaults.standard {
            store.migrateLegacyOfflineSuiteIfNeeded()
        }
        return store
    }

    init(defaults: UserDefaults = .standard, maximumEntries: Int = 2_000, storageNamespace: String? = nil,
         notificationCenter: NotificationCenter = .default,
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.storageNamespace = storageNamespace
        self.notificationCenter = notificationCenter
        let prefix = storageNamespace.map { "neobili.\($0).playbackProgress" } ?? "neobili.playbackProgress"
        legacyStorageKey = prefix + ".v1"
        indexKey = prefix + ".v2.keys"
        timestampsKey = prefix + ".v2.timestamps"
        entryPrefix = prefix + ".v2.entry."
        self.maximumEntries = max(maximumEntries, 1)
        self.now = now
        // Keep the one-time legacy copy off the first playback path. The
        // index is authoritative if the app exited before removing v1.
        if let legacy = defaults.data(forKey: legacyStorageKey), defaults.stringArray(forKey: indexKey) == nil {
            migrateLegacy(legacy)
        }
    }

    func resumePosition(bvid: String, cid: Int, duration: TimeInterval? = nil) -> TimeInterval {
        let key = key(bvid: bvid, cid: cid)
        guard let entry = entry(for: key) else { return 0 }
        let effectiveDuration = validDuration(duration) ?? entry.duration
        guard entry.position.isFinite, entry.position > 0,
              !Self.isNearEnd(position: entry.position, duration: effectiveDuration) else {
            remove(bvid: bvid, cid: cid)
            return 0
        }
        return entry.position
    }

    /// 按 bvid 查询最新一次保存的进度（当列表条目缺少 cid 时也能匹配对应视频进度）。
    func latestProgress(bvid: String) -> (position: TimeInterval, duration: TimeInterval?)? {
        guard !bvid.isEmpty else { return nil }
        let prefix = bvid + ":"
        var best: (entry: Entry, timestamp: TimeInterval)?
        for candidate in keys where candidate.hasPrefix(prefix) {
            guard let loaded = entry(for: candidate),
                  loaded.position.isFinite,
                  loaded.position > 0,
                  !Self.isNearEnd(position: loaded.position, duration: loaded.duration) else { continue }
            let ts = timestamps[candidate] ?? loaded.updatedAt.timeIntervalSince1970
            if best == nil || ts > best!.timestamp {
                best = (loaded, ts)
            }
        }
        return best.map { ($0.entry.position, $0.entry.duration) }
    }

    func save(bvid: String, cid: Int, position: TimeInterval, duration: TimeInterval) {
        guard !bvid.isEmpty, cid > 0, position.isFinite, position >= 0 else { return }
        let duration = validDuration(duration)
        // 拖回开头和已接近片尾都从头重播。短视频仅舍弃最后 2%，最多 5 秒。
        guard position > 0, !Self.isNearEnd(position: position, duration: duration) else {
            remove(bvid: bvid, cid: cid)
            return
        }
        let key = key(bvid: bvid, cid: cid)
        let previous = entry(for: key)
        guard previous?.position != position || previous?.duration != duration else { return }
        let isNewEntry = previous == nil
        let next = Entry(position: position, duration: duration, updatedAt: now())
        decodedEntries[key] = next
        keys.insert(key)
        timestamps[key] = next.updatedAt.timeIntervalSince1970
        persistEntry(next, for: key)
        let needsTrimming = keys.count > maximumEntries
        if needsTrimming {
            // Avoid decoding thousands of blobs on MainActor when timestamps are already indexed.
            for k in keys where timestamps[k] == nil {
                if let loaded = entry(for: k) {
                    timestamps[k] = loaded.updatedAt.timeIntervalSince1970
                }
            }
            let expiredKeys = keys.sorted { (timestamps[$0] ?? -.infinity) > (timestamps[$1] ?? -.infinity) }
                .dropFirst(maximumEntries)
            for expiredKey in expiredKeys {
                decodedEntries[expiredKey] = nil
                keys.remove(expiredKey)
                timestamps.removeValue(forKey: expiredKey)
                defaults.removeObject(forKey: entryPrefix + expiredKey)
            }
        }
        if isNewEntry || needsTrimming { persistIndex() }
        broadcastProgressChange(bvid: bvid, cid: cid, position: position, duration: duration)
    }

    func remove(bvid: String, cid: Int) {
        let key = key(bvid: bvid, cid: cid)
        guard entry(for: key) != nil else { return }
        decodedEntries[key] = nil
        keys.remove(key)
        timestamps.removeValue(forKey: key)
        persistIndex()
        defaults.removeObject(forKey: entryPrefix + key)
        broadcastProgressChange(bvid: bvid, cid: cid, position: nil, duration: nil)
    }

    private func broadcastProgressChange(bvid: String, cid: Int, position: TimeInterval?, duration: TimeInterval?) {
        progressRevision &+= 1
        let update = PlaybackProgressUpdate(
            bvid: bvid,
            cid: cid,
            position: position,
            duration: duration,
            storageNamespace: storageNamespace
        )
        notificationCenter.post(name: .playbackProgressDidChange, object: update)
    }

    private func migrateLegacyOfflineSuiteIfNeeded() {
        let migrationFlag = "neobili.offline.playbackProgress.v2.suiteMigrated"
        guard !defaults.bool(forKey: migrationFlag) else { return }
        defer { defaults.set(true, forKey: migrationFlag) }
        guard let legacySuite = UserDefaults(suiteName: Self.legacyOfflineSuiteName) else { return }
        let legacyIndexKey = "neobili.playbackProgress.v2.keys"
        let legacyEntryPrefix = "neobili.playbackProgress.v2.entry."
        guard let legacyKeys = legacySuite.stringArray(forKey: legacyIndexKey), !legacyKeys.isEmpty else { return }
        var didCopy = false
        for legacyKey in legacyKeys where !keys.contains(legacyKey) {
            guard let data = legacySuite.data(forKey: legacyEntryPrefix + legacyKey),
                  let decoded = try? decoder.decode(Entry.self, from: data) else { continue }
            decodedEntries[legacyKey] = decoded
            keys.insert(legacyKey)
            timestamps[legacyKey] = decoded.updatedAt.timeIntervalSince1970
            persistEntry(decoded, for: legacyKey)
            didCopy = true
        }
        if didCopy {
            persistIndex()
        }
    }

    private func migrateLegacy(_ legacy: Data) {
        guard let entries = try? decoder.decode([String: Entry].self, from: legacy) else { return }
        // Commit the index after every old record has been copied. A process
        // interruption before this point safely retries the v1 migration.
        for (key, entry) in entries {
            persistEntry(entry, for: key)
            timestamps[key] = entry.updatedAt.timeIntervalSince1970
        }
        keys = Set(entries.keys)
        decodedEntries = entries
        persistIndex()
        defaults.removeObject(forKey: legacyStorageKey)
    }

    private func entry(for key: String) -> Entry? {
        guard keys.contains(key) else { return nil }
        if let entry = decodedEntries[key] { return entry }
        guard let data = defaults.data(forKey: entryPrefix + key),
              let entry = try? decoder.decode(Entry.self, from: data) else {
            keys.remove(key)
            return nil
        }
        decodedEntries[key] = entry
        return entry
    }

    private func key(bvid: String, cid: Int) -> String { "\(bvid):\(cid)" }

    private func validDuration(_ duration: TimeInterval?) -> TimeInterval? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    private static func isNearEnd(position: TimeInterval, duration: TimeInterval?) -> Bool {
        guard let duration, duration.isFinite, duration > 0 else { return false }
        return position >= duration - min(5, duration * 0.02)
    }

    /// Playback checkpoints touch only one small record. Re-encoding every
    /// saved video on the main actor every five seconds scales with history.
    private func persistEntry(_ entry: Entry, for key: String) {
        guard let data = try? encoder.encode(entry) else { return }
        defaults.set(data, forKey: entryPrefix + key)
    }

    /// Membership changes only when a new video is watched or a record removed;
    /// ordinary progress updates and repeated pause/exit callbacks skip this.
    private func persistIndex() {
        defaults.set(Array(keys), forKey: indexKey)
        defaults.set(timestamps, forKey: timestampsKey)
    }
}

/// 开流/拖动完成前会收到旧位置或短暂的 0；只有抵达请求位置才接管进度。
/// 独立于播放器内核，便于在 macOS 上验证事件次序和退出时的保存规则。
struct PlaybackResumeState {
    private(set) var position: TimeInterval
    private(set) var hasUpdatedPosition = false
    private(set) var isCompleted = false
    private var pendingPosition: TimeInterval?

    init(position: TimeInterval) {
        self.position = position.isFinite ? max(position, 0) : 0
        self.pendingPosition = self.position > 0 ? self.position : nil
    }

    mutating func prepareForOpen(at position: TimeInterval) {
        self.position = position
        pendingPosition = position > 0 ? position : nil
    }

    mutating func seek(to position: TimeInterval) {
        self.position = position
        pendingPosition = position
        hasUpdatedPosition = true
        isCompleted = false
    }

    @discardableResult
    mutating func accept(position: TimeInterval) -> Bool {
        guard !isCompleted, position.isFinite, position >= 0 else { return false }
        if let target = pendingPosition {
            guard !(target > 0 && position == 0), abs(position - target) <= 2 else { return false }
            pendingPosition = nil
        }
        self.position = position
        hasUpdatedPosition = true
        return true
    }

    /// mpv 的 PLAYBACK_RESTART 携带解码器确认的位置。即使关键帧、时间戳
    /// 或调度延迟使它偏离目标，也必须解除等待，不能把进度永久锁在目标上。
    @discardableResult
    mutating func confirm(position: TimeInterval) -> Bool {
        guard !isCompleted, position.isFinite, position >= 0 else { return false }
        pendingPosition = nil
        self.position = position
        hasUpdatedPosition = true
        return true
    }

    mutating func complete() {
        isCompleted = true
        pendingPosition = nil
    }
}
