import Foundation

actor StallReportStore {
    static let shared = StallReportStore(directory: URL.applicationSupportDirectory.appending(path: "StallDiagnostics"),
                                         exportDirectory: URL.temporaryDirectory)
    static let eventLimit = 200
    private let directory: URL
    private let exportDirectory: URL
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(date.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true)))
        }
        return encoder
    }()

    init(directory: URL, exportDirectory: URL) {
        self.directory = directory
        self.exportDirectory = exportDirectory
    }

    func append(_ event: StallEvent) throws {
        let url = directory.appending(path: "events.json")
        var events = try objects(at: url)
        events.append(try JSONSerialization.jsonObject(with: encoder.encode(event)))
        try persist(Array(events.suffix(Self.eventLimit)), to: url)
    }

    func appendSystemHang(_ data: Data) throws {
        let url = directory.appending(path: "system-hangs.json")
        var hangs = try objects(at: url)
        var report = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if data.count > 512 * 1024 {
            report.removeValue(forKey: "callStackTree")
            report["callStackTreeOmittedForSize"] = true
        }
        hangs.append(report)
        try persist(Array(hangs.suffix(8)), to: url)
    }

    func export() throws -> URL? {
        let events = try objects(at: directory.appending(path: "events.json"))
        let hangs = try objects(at: directory.appending(path: "system-hangs.json"))
        guard !events.isEmpty || !hangs.isEmpty else { return nil }
        let report: [String: Any] = ["schemaVersion": 1, "exportedAt": Date().ISO8601Format(),
                                     "thresholdMs": StallMonitor.thresholdMs,
                                     "mainRunLoopStalls": events, "systemHangDiagnostics": hangs]
        let url = exportDirectory.appending(path: "NeoBili-stalls.json")
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        return url
    }

    private func objects(at url: URL) throws -> [Any] {
        do { return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [Any] ?? [] }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    private func persist(_ values: [Any], to url: URL) throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        try JSONSerialization.data(withJSONObject: values).write(to: url, options: .atomic)
    }
}
