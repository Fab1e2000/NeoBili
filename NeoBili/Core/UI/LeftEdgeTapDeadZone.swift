import SwiftUI

enum LeftEdgeTapDeadZone {
    static let defaultWidth: Double = 30
}

extension View {
    /// 拦截左缘误触，祖先导航容器仍能接收系统边缘返回手势。
    func leftEdgeTapDeadZone() -> some View {
        overlay(alignment: .leading) {
            Color.clear
                .frame(width: LeftEdgeTapDeadZone.defaultWidth)
                .contentShape(Rectangle())
                .onTapGesture {}
        }
    }
}
