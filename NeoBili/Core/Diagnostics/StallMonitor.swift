import Foundation
import QuartzCore
import os

struct StallContext: Codable, Equatable, Sendable {
    var selectedTab: String?
    var playerExpanded = false
    var playing = false
}

struct StallEvent: Codable, Sendable {
    let startedAt: Date
    let durationMs: Int
    let contextAtStart: StallContext
    let contextAtRecovery: StallContext
    let lowPowerMode: Bool
    let thermalState: Int
    let appVersion: String
    let build: String
    let osVersion: String
}

/// Observe existing run-loop work. An idle foreground app needs no timer or display link.
@MainActor
final class StallMonitor {
    static let enabledKey = "neobili.stallMonitor.enabled"
    static let defaultEnabled = false
    nonisolated static let thresholdMs = 100
    static let shared = StallMonitor(record: persist)

    private static func persist(_ event: StallEvent) {
        Task {
            do { try await StallReportStore.shared.append(event) }
            catch { Logger.stalls.error("Could not persist main run-loop stall") }
        }
    }

    var context = StallContext()
    private let record: @MainActor (StallEvent) -> Void
    private var observers: [CFRunLoopObserver] = []
    private var start: (time: CFTimeInterval, context: StallContext)?

    init(record: @escaping @MainActor (StallEvent) -> Void) {
        self.record = record
    }

    func setActive(_ active: Bool) {
        let observing = !observers.isEmpty
        guard active != observing else { return }
        if active {
            // Start before event handlers and finish after layout/transaction commits.
            observe([.entry, .afterWaiting, .beforeSources], order: CFIndex.min) {
                if self.start == nil { self.start = (CACurrentMediaTime(), self.context) }
            }
            observe([.beforeWaiting, .exit], order: CFIndex.max) { self.finish() }
        } else {
            observers.forEach(CFRunLoopObserverInvalidate)
            observers.removeAll()
            start = nil
        }
    }

    private func observe(_ activities: [CFRunLoopActivity], order: CFIndex, _ callback: @escaping @MainActor () -> Void) {
        let mask = activities.reduce(CFOptionFlags(0)) { $0 | $1.rawValue }
        let observer = CFRunLoopObserverCreateWithHandler(nil, mask, true, order) { _, _ in
            // Both observers are installed exclusively on the main run loop.
            MainActor.assumeIsolated { callback() }
        }!
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        observers.append(observer)
    }

    private func finish() {
        guard let start else { return }
        self.start = nil
        let elapsed = CACurrentMediaTime() - start.time
        guard elapsed * 1000 >= Double(Self.thresholdMs) else { return }
        let process = ProcessInfo.processInfo
        record(StallEvent(startedAt: Date().addingTimeInterval(-elapsed), durationMs: Int(elapsed * 1000),
                          contextAtStart: start.context, contextAtRecovery: context,
                          lowPowerMode: process.isLowPowerModeEnabled, thermalState: process.thermalState.rawValue,
                          appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
                          build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
                          osVersion: process.operatingSystemVersionString))
    }
}

extension Logger {
    static let stalls = Logger(subsystem: "NeoBili", category: "StallDiagnostics")
}
