import SwiftUI
import UIKit

struct AppTheme: Identifiable, Sendable {
    static let storageKey = "neobili.themeColor"
    static let defaultID = "pink"
    let id: String
    let name: String
    let hex: UInt32

    // 动态 UIColor 按实例比较。复用预设的颜色，避免切集重绘时反复触发 tint 更新。
    private init(id: String, name: String, hex: UInt32) {
        self.id = id
        self.name = name
        self.hex = hex
        let accent = Self.accentHexPair(for: id)
        let fill = Self.fillHexPair(for: id)
        uiAccentColor = Self.dynamicColor(light: accent.light, dark: accent.dark)
        uiFillColor = Self.dynamicColor(light: fill.light, dark: fill.dark)
    }

    /// 主题色盘圆点与桌面图标对应的原始品牌色。
    var swatchColor: Color {
        Color(uiColor: Self.uiColor(hex: hex))
    }

    /// 深浅色自适应的前景文字与交互强调色（保留明亮轻快的品牌主色，深色下适度提亮暗色系预设并与次级灰拉开层次）。
    let uiAccentColor: UIColor

    var color: Color {
        Color(uiColor: uiAccentColor)
    }

    /// 深浅色自适应的实心填充底色（保持明快清透的品牌色感）。
    let uiFillColor: UIColor

    var fillColor: Color {
        Color(uiColor: uiFillColor)
    }

    /// 全站统一的直播状态亮红（不随石墨灰等冷色主题变暗灰）。
    static let uiLiveColor: UIColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 0.31, blue: 0.41, alpha: 1)
            : UIColor(red: 0.98, green: 0.25, blue: 0.36, alpha: 1)
    }

    static var liveColor: Color {
        Color(uiColor: uiLiveColor)
    }

    static var current: AppTheme {
        selected(UserDefaults.standard.string(forKey: storageKey) ?? defaultID)
    }

    static func selected(_ id: String) -> AppTheme {
        presets.first { $0.id == id } ?? presets[0]
    }

    static let presets: [AppTheme] = [
        .init(id: "pink", name: String(localized: "樱花粉"), hex: 0xFB7AB3),
        .init(id: "ruby", name: String(localized: "宝石红"), hex: 0xC43C51),
        .init(id: "orange", name: String(localized: "活力橙"), hex: 0xE77D22),
        .init(id: "amber", name: String(localized: "琥珀金"), hex: 0xBA871B),
        .init(id: "jade", name: String(localized: "翡翠绿"), hex: 0x249B80),
        .init(id: "blue", name: String(localized: "经典蓝"), hex: 0x3478D5),
        .init(id: "violet", name: String(localized: "紫罗兰"), hex: 0x8A62C9),
        .init(id: "graphite", name: String(localized: "石墨灰"), hex: 0x7C8087)
    ]

    private static func accentHexPair(for id: String) -> (light: UInt32, dark: UInt32) {
        switch id {
        case "pink": (0xFB7AB3, 0xFB7AB3)
        case "ruby": (0xC43C51, 0xEE5D72)
        case "orange": (0xE77D22, 0xF49038)
        case "amber": (0xBA871B, 0xE8B23A)
        case "jade": (0x249B80, 0x35BE9F)
        case "blue": (0x3478D5, 0x5596F2)
        case "violet": (0x8A62C9, 0xA680E5)
        case "graphite": (0x555E70, 0xBCC4D4)
        default: (0xFB7AB3, 0xFB7AB3)
        }
    }

    private static func fillHexPair(for id: String) -> (light: UInt32, dark: UInt32) {
        switch id {
        case "pink": (0xFB7AB3, 0xFB7AB3)
        case "ruby": (0xC43C51, 0xD14359)
        case "orange": (0xE77D22, 0xE77D22)
        case "amber": (0xBA871B, 0xC48F1D)
        case "jade": (0x249B80, 0x249B80)
        case "blue": (0x3478D5, 0x3478D5)
        case "violet": (0x8A62C9, 0x8A62C9)
        case "graphite": (0x5C6578, 0x667085)
        default: (0xFB7AB3, 0xFB7AB3)
        }
    }

    private static func uiColor(hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: 1
        )
    }

    private static func dynamicColor(light: UInt32, dark: UInt32) -> UIColor {
        let lightColor = uiColor(hex: light)
        let darkColor = uiColor(hex: dark)
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? darkColor : lightColor
        }
    }

    @MainActor static func syncWindowTint(themeID: String) {
        let tint = selected(themeID).uiAccentColor
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.tintColor != tint {
                window.tintColor = tint
            }
        }
    }
}

private struct AppThemeModifier: ViewModifier {
    @AppStorage(AppTheme.storageKey) private var themeID = AppTheme.defaultID
    func body(content: Content) -> some View {
        let theme = AppTheme.selected(themeID)
        content
            .environment(\.appThemeColor, theme.color)
            .environment(\.appThemeUIAccentColor, theme.uiAccentColor)
            .environment(\.appThemeFillColor, theme.fillColor)
            .accentColor(theme.color)
            .tint(theme.color)
    }
}

extension View {
    func appTheme() -> some View { modifier(AppThemeModifier()) }
}

extension EnvironmentValues {
    @Entry var appThemeColor: Color = AppTheme.selected(AppTheme.defaultID).color
    @Entry var appThemeUIAccentColor: UIColor = AppTheme.selected(AppTheme.defaultID).uiAccentColor
    @Entry var appThemeFillColor: Color = AppTheme.selected(AppTheme.defaultID).fillColor
}
