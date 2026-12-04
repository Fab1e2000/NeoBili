import SwiftUI

/// Stable destination IDs also identify rows to accessibility and regression tests.
enum SettingsDestination: String, CaseIterable, Identifiable {
    case theme, fontStyle, language
    case tabBar, contentFilter, recommendation
    case playback, danmaku
    case account, deviceIdentity, about
    #if PERFORMANCE_DEMO
    case stalls, diagnostics
    #endif
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .theme: "主题色"
        case .fontStyle: "字体风格"
        case .language: "语言"
        case .tabBar: "标签栏"
        case .contentFilter: "内容过滤"
        case .recommendation: "推荐流"
        case .playback: "播放与画质"
        case .danmaku: "弹幕"
        case .account: "账号管理"
        case .deviceIdentity: "设备编号"
        #if PERFORMANCE_DEMO
        case .stalls: "卡顿诊断"
        case .diagnostics: "推荐实验日志"
        #endif
        case .about: "关于"
        }
    }
}

enum SettingsCategory: String, CaseIterable, Identifiable {
    case appearance, browsing, playback, account, advanced, information
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .appearance: "外观"
        case .browsing: "浏览"
        case .playback: "播放"
        case .account: "账号"
        case .advanced: "高级"
        case .information: "关于"
        }
    }
    var destinations: [SettingsDestination] {
        switch self {
        case .appearance: [.theme, .fontStyle, .language]
        case .browsing: [.tabBar, .contentFilter, .recommendation]
        case .playback: [.playback, .danmaku]
        case .account: [.account]
        case .advanced:
            #if PERFORMANCE_DEMO
            [.deviceIdentity, .stalls, .diagnostics]
            #else
            [.deviceIdentity]
            #endif
        case .information: [.about]
        }
    }
}
