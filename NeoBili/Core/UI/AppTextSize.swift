import SwiftUI

extension View {
    /// 根视图和模态页共用外观，系统字号最高到 xxxLarge。
    func appTextSize() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xxxLarge).appTheme().appFontStyle()
    }
}
