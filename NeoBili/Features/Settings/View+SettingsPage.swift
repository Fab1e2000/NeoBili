import SwiftUI
import UIKit

extension Color {
    /// 设置页「重新打开后生效」提示色（浅色 #D97214 明亮暖橙，深色 #FFA033 清透亮橙）。
    static let settingsRelaunchNotice = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: CGFloat(0xFF) / 255, green: CGFloat(0xA0) / 255, blue: CGFloat(0x33) / 255, alpha: 1)
            : UIColor(red: CGFloat(0xD9) / 255, green: CGFloat(0x72) / 255, blue: CGFloat(0x14) / 255, alpha: 1)
    })
}

extension View {
    func settingsPage(_ title: LocalizedStringKey) -> some View {
        leftEdgeTapDeadZone()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}
