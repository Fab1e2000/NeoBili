import NeoBiliDomain
import SwiftUI

struct PlaybackSettingsView: View {
    @AppStorage(DetailPlaybackSettings.storageKey) private var detailAutoPlay = DetailPlaybackSettings.defaultValue
    @AppStorage(PlaybackWindowSettings.storageKey) private var miniPlayerEnabled = PlaybackWindowSettings.defaultValue
    @AppStorage(PlaybackWindowSettings.autoBackgroundPiPKey) private var autoBackgroundPiPEnabled = PlaybackWindowSettings.defaultAutoBackgroundPiP
    @AppStorage(PlaybackQuality.videoStorageKey) private var preferredQuality = PlaybackQuality.defaultVideoQuality
    @AppStorage(PlayerGestureSettings.reverseKey) private var reversed = false

    var body: some View {
        Form {
            Section("默认画质") {
                Picker("分辨率", selection: $preferredQuality) {
                    ForEach(PlaybackQuality.videoOptions, id: \.id) { option in
                        Text(option.title).tag(option.id)
                    }
                }
            }
            Section("播放方式") {
                Toggle("详情页直接播放", isOn: $detailAutoPlay)
                Toggle("应用内小窗", isOn: $miniPlayerEnabled)
                Toggle("切出应用自动画中画", isOn: $autoBackgroundPiPEnabled)
            }
            Section("手势") {
                Toggle("反转上下滑", isOn: $reversed)
            }
        }
        .settingsPage("播放与画质")
    }
}
