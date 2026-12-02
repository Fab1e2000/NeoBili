import Foundation

private final class RecordingDefaults: UserDefaults, @unchecked Sendable {
    var writes = 0
    var dataBytes = 0
    var indexWrites = 0
    var dataReads = 0
    var indexReads = 0
    override func data(forKey defaultName: String) -> Data? {
        dataReads += 1
        return super.data(forKey: defaultName)
    }
    override func stringArray(forKey defaultName: String) -> [String]? {
        indexReads += 1
        return super.stringArray(forKey: defaultName)
    }
    override func set(_ value: Any?, forKey defaultName: String) {
        writes += 1
        if let data = value as? Data { dataBytes += data.count }
        if value is [String] { indexWrites += 1 }
        super.set(value, forKey: defaultName)
    }
    func resetCounts() {
        writes = 0; dataBytes = 0; indexWrites = 0
        dataReads = 0; indexReads = 0
    }
}

@MainActor
@main
struct PlaybackPersistencePerformance {
    private struct LegacyEntry: Codable {
        let position: Double
        let duration: Double?
        let updatedAt: Date
    }

    static func main() throws {
        let suite = "neobili.persistence.performance.\(UUID().uuidString)"
        let defaults = RecordingDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Dictionary(uniqueKeysWithValues: (1...2_000).map {
            ("BVTest\($0):1", LegacyEntry(position: Double($0), duration: 10_000,
                                         updatedAt: Date(timeIntervalSince1970: Double($0))))
        })
        let legacyData = try JSONEncoder().encode(legacy)
        defaults.set(legacyData, forKey: "neobili.playbackProgress.v1")
        let migrated = PlaybackProgressStore(defaults: defaults, now: { Date(timeIntervalSince1970: 3_000) })
        precondition(defaults.data(forKey: "neobili.playbackProgress.v1") == nil)
        precondition(migrated.resumePosition(bvid: "BVTest1", cid: 1) == 1)
        precondition(migrated.resumePosition(bvid: "BVTest2000", cid: 1) == 2_000)
        defaults.resetCounts()
        let reopened = PlaybackProgressStore(defaults: defaults)
        precondition(defaults.dataReads == 1 && defaults.indexReads == 0 && defaults.writes == 0,
                     "Opening the app checks for legacy data without reading the index or records")
        precondition(reopened.resumePosition(bvid: "BVTest1000", cid: 1) == 1_000)
        precondition(defaults.dataReads == 2 && defaults.indexReads == 1,
                     "First playback must read only the index and the requested record")
        precondition(reopened.resumePosition(bvid: "BVTest1000", cid: 1) == 1_000)
        precondition(defaults.dataReads == 2 && defaults.indexReads == 1,
                     "Repeated resume checks must use the cached record")
        defaults.resetCounts()
        for step in 1...12 {
            migrated.save(bvid: "BVTest1", cid: 1, position: Double(step * 5), duration: 10_000)
        }
        let checkpointWrites = defaults.writes
        let checkpointBytes = defaults.dataBytes
        precondition(checkpointWrites == 12 && defaults.indexWrites == 0,
                     "Heartbeats must update only the active video, without serializing history membership")
        for _ in 0..<6 { migrated.save(bvid: "BVTest1", cid: 1, position: 60, duration: 10_000) }
        precondition(defaults.writes == checkpointWrites,
                     "Pause, background and dismiss at the same position must not repeat writes")
        // A process can exit after committing v2 but before removing v1.
        defaults.set(legacyData, forKey: "neobili.playbackProgress.v1")
        precondition(PlaybackProgressStore(defaults: defaults).resumePosition(bvid: "BVTest1", cid: 1) == 60)
        migrated.remove(bvid: "BVTest1", cid: 1)
        precondition(PlaybackProgressStore(defaults: defaults).resumePosition(bvid: "BVTest1", cid: 1) == 0)
        print("PASS  All 2000 v1 records migrate; new checkpoints persist and completion stays removed")
        print("PLAYBACK_HISTORY_RECORD_READS_2000 startup=0 first_resume=1 repeated_resume=0")
        print("CHECKPOINT_BYTES_12_UPDATES legacy=\(legacyData.count * 12) incremental=\(checkpointBytes)")
        print("ENCODED_RECORDS_PER_CHECKPOINT legacy=2000 incremental=1")
        print("DUPLICATE_SAVE_WRITES_6_CALLBACKS legacy=6 incremental=0")
        print("ALL PLAYBACK PERSISTENCE PERFORMANCE CHECKS PASS")
    }
}
