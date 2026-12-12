import NeoBiliDomain
import SwiftUI

private enum VideoSectionBarLayout {
    /// 与下方 UP 主行、标题简介、操作栏及评论列表统一对齐在 16pt 基准线上。
    static let horizontalPadding: CGFloat = 16
    /// 内容区顶部为 21pt 连续圆角，留出同心呼吸间距。
    static let topPadding: CGFloat = 10
    static let bottomPadding: CGFloat = 6
    static let controlSpacing: CGFloat = 8
    static let capsuleHorizontalPadding: CGFloat = 12
    static let defaultControlHeight: CGFloat = 32
}

/// 播放器下方、内容区顶部的悬浮玻璃选项栏：
/// 左侧紧凑分段控件切换「简介 / 评论」，右侧玻璃胶囊随分页液态变形——
/// 简介页显示「发弹幕」，切到评论页时分裂为「发弹幕圆钮 + 热门/最新排序胶囊」。
///
/// 本身不画底栏背景或分隔线；列表内容真正从下方滑过，由外层顶部柔化边缘自然衬底。
struct VideoSectionBar: View {
    @Binding var selection: VideoPageSection
    /// 评论总数，跟在「评论」后面显示。还没加载出来（为 0）时不显示，
    /// 免得先出现一个 0 再跳成真实数字。
    var commentCount: Int = 0
    var showsComments = true
    var showsDanmaku = true
    var commentSort: CommentSort = .hot
    var isSortingComments = false
    var onSelectCommentSort: ((CommentSort) -> Void)?
    /// 打开发弹幕面板。为 nil（详情还没加载好）时按钮常驻在位但变淡暂不可点，避免反复消失再弹出。
    var onSendDanmaku: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .footnote) private var minimumSegmentedWidth: CGFloat = 200
    @Namespace private var glassNamespace
    @State private var segmentHeight: CGFloat = VideoSectionBarLayout.defaultControlHeight

    private var stableSegmentedMinWidth: CGFloat? {
        guard showsComments, !dynamicTypeSize.isAccessibilitySize else { return nil }
        return min(minimumSegmentedWidth, 224)
    }

    private var isCommentsSelected: Bool {
        showsComments && selection == .comments
    }

    private var controlHeight: CGFloat {
        segmentHeight > 1 ? segmentHeight : VideoSectionBarLayout.defaultControlHeight
    }

    private var morphAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28)
    }

    var body: some View {
        HStack(spacing: VideoSectionBarLayout.controlSpacing) {
            Picker("视频内容", selection: animatedSelection) {
                ForEach(showsComments ? VideoPageSection.allCases : [.description]) { section in
                    Text(title(for: section)).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(minWidth: stableSegmentedMinWidth)
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if height > 1 { segmentHeight = height }
            }

            Spacer(minLength: VideoSectionBarLayout.controlSpacing)

            trailingControls
        }
        .padding(.horizontal, VideoSectionBarLayout.horizontalPadding)
        .padding(.top, VideoSectionBarLayout.topPadding)
        .padding(.bottom, VideoSectionBarLayout.bottomPadding)
    }

    private var trailingControls: some View {
        GlassEffectContainer(spacing: VideoSectionBarLayout.controlSpacing) {
            HStack(spacing: VideoSectionBarLayout.controlSpacing) {
                if showsDanmaku {
                    danmakuButton(action: onSendDanmaku)
                }
                if isCommentsSelected {
                    commentSortMenu
                }
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        .layoutPriority(1)
        .animation(morphAnimation, value: isCommentsSelected)
        .animation(morphAnimation, value: onSendDanmaku != nil)
    }

    private func danmakuButton(action: (() -> Void)?) -> some View {
        let isReady = action != nil
        return Button {
            action?()
        } label: {
            HStack(spacing: isCommentsSelected ? 0 : 5) {
                Image(systemName: "text.bubble")
                if !isCommentsSelected {
                    Text("发弹幕")
                        .lineLimit(1)
                }
            }
            .font(.app(.footnote, weight: .medium))
            .padding(.horizontal, isCommentsSelected ? 0 : VideoSectionBarLayout.capsuleHorizontalPadding)
            .frame(width: isCommentsSelected ? controlHeight : nil, height: controlHeight)
            .opacity(isReady ? 1 : 0.45)
        }
        .buttonStyle(SectionBarGlassButtonStyle())
        .disabled(!isReady)
        .glassEffectID("danmaku", in: glassNamespace)
        .accessibilityLabel("发弹幕")
        .accessibilityIdentifier("video.sendDanmaku")
    }

    private var commentSortMenu: some View {
        Menu {
            Picker("评论排序", selection: sortBinding) {
                ForEach(CommentSort.allCases, id: \.rawValue) { sort in
                    Text(sort.title).tag(sort)
                }
            }
        } label: {
            HStack(spacing: 4) {
                if isSortingComments {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.app(.caption2, weight: .semibold))
                }
                Text(commentSort.title)
                    .font(.app(.footnote, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, VideoSectionBarLayout.capsuleHorizontalPadding)
            .frame(height: controlHeight)
            .glassEffect(.regular.interactive(), in: Capsule())
            .contentShape(Capsule())
        }
        .glassEffectID("commentSort", in: glassNamespace)
        .disabled(onSelectCommentSort == nil)
        .accessibilityLabel(String(localized: "评论排序，\(commentSort.title)"))
        .accessibilityIdentifier("comment.sort")
    }

    private var sortBinding: Binding<CommentSort> {
        Binding(
            get: { commentSort },
            set: { newSort in
                guard newSort != commentSort else { return }
                onSelectCommentSort?(newSort)
            }
        )
    }

    /// 分段控件改选中项时带上动画，下面那对分页与右侧玻璃变形同步过渡；
    /// 手指横向滑动分页时由外部直接写绑定，不经过此 setter，不会与手势打架。
    private var animatedSelection: Binding<VideoPageSection> {
        Binding(
            get: { selection },
            set: { newValue in
                guard newValue != selection else { return }
                withAnimation(morphAnimation) { selection = newValue }
            }
        )
    }

    private func title(for section: VideoPageSection) -> String {
        guard section == .comments, commentCount > 0 else { return section.title }
        return "\(section.title) \(commentCount.biliCountText)"
    }
}

/// 胶囊外径跟分段控件一致，启用原生交互式 Liquid Glass 高光与按压反馈。
private struct SectionBarGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .glassEffect(.regular.interactive(), in: Capsule())
            .contentShape(Capsule())
    }
}
