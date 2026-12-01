import MetricKit
import os

/// The iOS 26-compatible subscriber receives diagnostics on a MetricKit background queue.
final class SystemHangSubscriber: NSObject, MXMetricManagerSubscriber {
    @MainActor static let shared = SystemHangSubscriber()
    @MainActor private var subscribed = false

    @MainActor func setEnabled(_ enabled: Bool) {
        guard enabled != subscribed else { return }
        subscribed = enabled
        if enabled { MXMetricManager.shared.add(self) }
        else { MXMetricManager.shared.remove(self) }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for hang in payload.hangDiagnostics ?? [] {
                do {
                    let tree = try JSONSerialization.jsonObject(with: hang.callStackTree.jsonRepresentation())
                    let report: [String: Any] = [
                        "periodBegin": payload.timeStampBegin.ISO8601Format(),
                        "periodEnd": payload.timeStampEnd.ISO8601Format(),
                        "appVersion": hang.applicationVersion,
                        "durationMs": hang.hangDuration.converted(to: .milliseconds).value,
                        "callStackTree": tree
                    ]
                    let data = try JSONSerialization.data(withJSONObject: report)
                    Task {
                        do { try await StallReportStore.shared.appendSystemHang(data) }
                        catch { Logger.stalls.error("Could not persist system hang") }
                    }
                } catch { Logger.stalls.error("Could not encode system hang") }
            }
        }
    }
}
