import NeoBiliDomain
import SwiftUI

struct AboutSettingsView: View {
    @Environment(AppUpdateStore.self) private var appUpdate: AppUpdateStore?
    @State private var showingUpdateSheet = false

    var body: some View {
        Form {
            Section {
                LabeledContent("版本", value: appVersion)
                LabeledContent("播放内核", value: "mpv (MPVKit)")
                NavigationLink("开源许可与致谢") {
                    OpenSourceNoticesView()
                }
            }

            if let store = appUpdate {
                updateSection(store)
            }
        }
        .settingsPage("关于")
        .sheet(isPresented: $showingUpdateSheet) {
            if let store = appUpdate {
                AppUpdateSheet(store: store)
                    .appTextSize()
            }
        }
    }

    @ViewBuilder
    private func updateSection(_ store: AppUpdateStore) -> some View {
        Section("应用更新") {
            Toggle(
                "自动检查更新",
                isOn: Binding(
                    get: { store.autoCheckEnabled },
                    set: { store.autoCheckEnabled = $0 }
                )
            )
            .accessibilityIdentifier("about.autoCheckUpdate")

            if let release = store.availableRelease {
                Button {
                    showingUpdateSheet = true
                } label: {
                    LabeledContent("发现新版本") {
                        HStack(spacing: 6) {
                            if store.showsUpdateBadge {
                                Circle()
                                    .fill(.red)
                                    .frame(width: 8, height: 8)
                            }
                            Text("v\(release.version)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("about.availableUpdate")
            }

            Button {
                Task { await store.checkManually() }
            } label: {
                LabeledContent("检查更新") {
                    checkStatusView(store)
                }
            }
            .foregroundStyle(.primary)
            .disabled(store.checkState == .checking)
            .accessibilityIdentifier("about.checkUpdate")

            if case .failed(let message) = store.checkState {
                Text(message)
                    .font(.app(.footnote))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func checkStatusView(_ store: AppUpdateStore) -> some View {
        switch store.checkState {
        case .idle:
            Text("立即检查")
                .foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 6) {
                ProgressView()
                Text("正在检查")
                    .foregroundStyle(.secondary)
            }
        case .upToDate:
            Text("已是最新版本")
                .foregroundStyle(.secondary)
        case .available:
            Text("重新检查")
                .foregroundStyle(.secondary)
        case .failed:
            Text("重试")
                .foregroundStyle(.secondary)
        }
    }

    private var appVersion: String {
        let short = appUpdate?.currentVersion
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }
}


private struct OpenSourceNoticesView: View {
    var body: some View {
        List {
            Section("播放与投屏") {
                externalLink("MPVKit", urlString: "https://github.com/mpvkit/MPVKit")
                externalLink("mpv", urlString: "https://github.com/mpv-player/mpv")
                externalLink("FFmpeg", urlString: "https://ffmpeg.org/")
            }
            Section("字体") {
                externalLink("Source Han Serif · 思源宋体", urlString: "https://github.com/adobe-fonts/source-han-serif")
            }
            Section("参考项目") {
                externalLink("PiliPlus · 接口与播放行为", urlString: "https://github.com/bggRGjQaUbCoE/PiliPlus")
                externalLink("MeloX · 项目说明文档结构", urlString: "https://github.com/youshen2/MeloX")
            }
            Section("许可文本") {
                license("GNU LGPL 2.1", resource: "LGPL-2.1")
                license("GNU LGPL 3", resource: "LGPL-3")
                license("GNU GPL 3", resource: "GPL-3")
                license("SIL Open Font License 1.1 · 思源宋体", resource: "SourceHanSerif-LICENSE")
            }
        }
        .settingsPage("开源许可与致谢")
    }

    @ViewBuilder
    private func externalLink(_ title: LocalizedStringKey, urlString: String) -> some View {
        if let url = URL(string: urlString) {
            Link(title, destination: url)
        }
    }

    private func license(_ title: String, resource: String) -> some View {
        NavigationLink(title) {
            ScrollView {
                if let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    Text(verbatim: text)
                        .font(.app(.footnote))
                        .textSelection(.enabled)
                        .padding()
                } else {
                    Text("无法读取许可文本")
                }
            }
            .settingsPage(LocalizedStringKey(title))
        }
    }
}
