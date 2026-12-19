import SwiftUI

struct StallDiagnosticsView: View {
    @AppStorage(StallMonitor.enabledKey) private var enabled = StallMonitor.defaultEnabled
    @State private var exporting = false
    @State private var failed = false
    @State private var empty = false
    @State private var report: Report?

    private struct Report: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        Form {
            Toggle("监测前台卡顿", isOn: $enabled)
            Section {
                Button("导出卡顿报告") {
                    exporting = true
                    failed = false
                    empty = false
                    Task {
                        defer { exporting = false }
                        do {
                            if let url = try await StallReportStore.shared.export() { report = Report(url: url) }
                            else { empty = true }
                        } catch { failed = true }
                    }
                }
                .disabled(exporting)
                if exporting { ProgressView() }
                if empty { Text("尚无卡顿记录").foregroundStyle(.secondary) }
                if failed { Text("卡顿报告导出失败，请重试。").foregroundStyle(.red) }
            }
        }
        .settingsPage("卡顿诊断")
        .sheet(item: $report) {
            FileShareSheet(fileURL: $0.url)
                .ignoresSafeArea()
                .appTextSize()
        }
    }
}
