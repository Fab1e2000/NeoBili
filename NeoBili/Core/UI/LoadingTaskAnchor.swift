import SwiftUI

/// 不绘制加载提示，但保留分页末尾的视图节点，让其 task 继续触发。
struct LoadingTaskAnchor: View {
    static let side: CGFloat = 1
    var body: some View {
        Color.clear
            .frame(width: Self.side, height: Self.side)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
