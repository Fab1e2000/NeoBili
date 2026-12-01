import Foundation
import Synchronization

/// One byte-bounded bitmap store for synchronous UI reads and asynchronous
/// loaders. Recency links keep hits and each eviction constant-time under the
/// lock; scrolling never scans every retained bitmap to choose a victim.
public final class ImageMemoryCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private struct Entry {
        let value: Value
        let cost: Int
        var older: Key?
        var newer: Key?
    }
    private struct State {
        var entries: [Key: Entry] = [:]
        var bytes = 0
        var oldest: Key?
        var newest: Key?

        mutating func unlink(_ key: Key, entry: Entry) {
            if let older = entry.older { entries[older]?.newer = entry.newer }
            else { oldest = entry.newer }
            if let newer = entry.newer { entries[newer]?.older = entry.older }
            else { newest = entry.older }
        }

        mutating func append(_ key: Key, entry: Entry) {
            var entry = entry
            entry.older = newest
            entry.newer = nil
            if let newest { entries[newest]?.newer = key }
            else { oldest = key }
            newest = key
            entries[key] = entry
        }

        mutating func value(for key: Key) -> Value? {
            guard let entry = entries[key] else { return nil }
            if newest != key {
                unlink(key, entry: entry)
                append(key, entry: entry)
            }
            return entry.value
        }

        mutating func remove(_ key: Key) -> Entry? {
            guard let entry = entries.removeValue(forKey: key) else { return nil }
            unlink(key, entry: entry)
            bytes -= entry.cost
            return entry
        }
    }
    private let state = Mutex(State())
    private let maximumBytes: Int
    private let maximumEntries: Int

    public init(maximumBytes: Int, maximumEntries: Int) {
        self.maximumBytes = max(0, maximumBytes)
        self.maximumEntries = max(1, maximumEntries)
    }

    public var cachedByteCount: Int { state.withLock { $0.bytes } }

    public func value(for key: Key) -> Value? {
        state.withLock { $0.value(for: key) }
    }

    /// For a one-off presentation that accepts multiple sizes. The predicate
    /// runs under the cache lock and must only inspect the supplied key.
    public func mostRecentValue(where matches: (Key) -> Bool) -> Value? {
        state.withLock { state in
            var candidate = state.newest
            while let key = candidate {
                if matches(key) { return state.value(for: key) }
                candidate = state.entries[key]?.older
            }
            return nil
        }
    }

    public func insert(_ value: Value, for key: Key, cost: Int) {
        guard cost >= 0, cost <= maximumBytes else { return }
        let retired = state.withLock { state in
            var evicted: [Entry] = []
            if let replaced = state.remove(key) { evicted.append(replaced) }
            while state.bytes > maximumBytes - cost || state.entries.count >= maximumEntries {
                guard let oldest = state.oldest, let entry = state.remove(oldest) else { break }
                evicted.append(entry)
            }
            state.append(key, entry: Entry(value: value, cost: cost))
            state.bytes += cost
            return evicted
        }
        withExtendedLifetime(retired) {}
    }

    public func removeAll() {
        let retired = state.withLock { state in
            var empty = State()
            swap(&state, &empty)
            return empty
        }
        withExtendedLifetime(retired) {}
    }
}
