import NeoBiliDomain
import SwiftUI
import UIKit

/// Shared typography and selection behavior for the native collection cell
/// and standalone previews. The collection uses IntroductionView directly.
struct VideoIntroductionCard: View {
    let title: String
    let metadata: String
    let desc: String
    @Binding var isExpanded: Bool

    init(title: String, stat: VideoStat, pubdate: Int, desc: String, isExpanded: Binding<Bool>) {
        self.init(title: title, metadata: NativeVideoIntroductionCard.metadataText(stat: stat, pubdate: pubdate),
                  desc: desc, isExpanded: isExpanded)
    }

    init(title: String, metadata: String, desc: String = "", isExpanded: Binding<Bool>) {
        self.title = title; self.metadata = metadata; self.desc = desc; _isExpanded = isExpanded
    }

    var body: some View {
        NativeVideoIntroductionCard(title: title, metadata: metadata, desc: desc,
                                    isExpanded: isExpanded, onToggle: { isExpanded.toggle() })
    }
}

struct NativeVideoIntroductionCard: UIViewRepresentable {
    let title: String
    let metadata: String
    let desc: String
    let isExpanded: Bool
    let onToggle: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeUIView(context: Context) -> IntroductionView { IntroductionView() }
    func updateUIView(_ view: IntroductionView, context: Context) {
        view.configure(title: title, metadata: metadata,
                       description: desc, expanded: isExpanded, typeSize: typeSize)
        view.onToggle = onToggle
    }
    /// 标题下方的信息行：播放 · 弹幕 · 发布时间。
    static func metadataText(stat: VideoStat, pubdate: Int) -> String {
        [String(localized: "\(stat.view.biliCountText)播放"), String(localized: "\(stat.danmaku.biliCountText)弹幕"), pubdate.biliPubdateText]
            .joined(separator: " · ")
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: IntroductionView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.height(for: width))
    }

    /// 平铺在页面上，不加底色：左右与页面正文对齐，上下只留很小的间距，层次靠字号区分。
    final class IntroductionView: UIView, UIGestureRecognizerDelegate {
        private static let verticalInset: CGFloat = 2
        /// 展开箭头占用的宽度，标题为它让出右侧空间。
        private static let arrowWidth: CGFloat = 16
        private static let arrowGap: CGFloat = 8
        /// 元信息与展开后的正文之间的距离。
        private static let descriptionGap: CGFloat = 10
        /// 标题字号，按 title3 的档位随动态字体缩放。
        private static let titlePointSize: CGFloat = 18
        /// 元信息与展开箭头相对主文字色的强度，正文用 80%。
        private static let metadataColor = UIColor.label.withAlphaComponent(0.6)
        private static let descriptionColor = UIColor.label.withAlphaComponent(0.8)

        let titleLabel = UILabel()
        private let metadataLabel = UILabel()
        private let arrow = UIImageView()
        private var descriptionView: UITextView?
        private var descriptionText = ""
        private var needsDescriptionUpdate = false
        private var typeSize: DynamicTypeSize?
        private var expanded = false
        private var hasDescription = false
        private var cachedMeasurements: Measurements?
        var onToggle: (() -> Void)?

        private struct Measurements {
            let width: CGFloat
            let titleWidth: CGFloat
            let titleHeight: CGFloat
            let metadataHeight: CGFloat
            var descriptionHeight: CGFloat?
        }

        init() {
            super.init(frame: .zero)
            clipsToBounds = true
            titleLabel.numberOfLines = 0
            titleLabel.textColor = .label
            titleLabel.accessibilityIdentifier = "video.introduction.title"
            metadataLabel.numberOfLines = 0
            metadataLabel.textColor = Self.metadataColor
            metadataLabel.accessibilityIdentifier = "video.introduction.metadata"
            arrow.tintColor = Self.metadataColor
            // 图片按原生尺寸居中放置；`scaleAspectFit` 会把它放大到整个行高。
            arrow.contentMode = .center
            arrow.isAccessibilityElement = false
            for view in [titleLabel, metadataLabel, arrow] { addSubview(view) }
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggle))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            addGestureRecognizer(tap)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        @discardableResult
        func configure(title: String, metadata: String, description: String, expanded: Bool, typeSize: DynamicTypeSize) -> Bool {
            let fontChanged = self.typeSize != typeSize
            let titleChanged = titleLabel.text != title
            let metadataChanged = metadataLabel.text != metadata
            let descriptionChanged = descriptionText != description
            guard fontChanged || titleChanged || metadataChanged || descriptionChanged || self.expanded != expanded else {
                return false
            }
            if fontChanged {
                self.typeSize = typeSize
                let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
                titleLabel.font = UIFontMetrics(forTextStyle: .title3).scaledFont(
                    for: AppFont.uiFont(ofSize: Self.titlePointSize, weight: .semibold), compatibleWith: traits)
                metadataLabel.font = AppFont.preferred(.footnote, traits: traits)
                descriptionView?.font = AppFont.preferred(.subheadline, traits: traits)
            }
            // Expansion never assigns or retypesets the title.
            let previouslyHadDescription = hasDescription
            if titleChanged { titleLabel.text = title }
            if metadataChanged { metadataLabel.text = metadata }
            if descriptionChanged {
                descriptionText = description
                needsDescriptionUpdate = true
                hasDescription = !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if fontChanged || titleChanged || metadataChanged || previouslyHadDescription != hasDescription {
                cachedMeasurements = nil
            } else if descriptionChanged {
                cachedMeasurements?.descriptionHeight = nil
            }
            self.expanded = expanded
            if expanded && hasDescription {
                let view = descriptionView ?? makeDescriptionView(typeSize: typeSize)
                if needsDescriptionUpdate {
                    view.text = descriptionText
                    needsDescriptionUpdate = false
                }
                view.isHidden = false
            } else {
                descriptionView?.isHidden = true
            }
            arrow.isHidden = !hasDescription
            // 箭头跟着标题字号缩放，不再固定 14pt；大字号下不会显得过小。
            let arrowPointSize = max(11, (titleLabel.font.pointSize * 0.78).rounded())
            arrow.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: arrowPointSize, weight: .semibold))
            titleLabel.accessibilityCustomActions = hasDescription ? [UIAccessibilityCustomAction(
                name: expanded ? String(localized: "收起简介") : String(localized: "展开简介"), target: self, selector: #selector(accessibilityToggle))] : []
            titleLabel.accessibilityValue = hasDescription ? (expanded ? String(localized: "已展开") : String(localized: "已收起")) : nil
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            return true
        }

        private func makeDescriptionView(typeSize: DynamicTypeSize) -> UITextView {
            let view = UITextView()
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
            view.font = AppFont.preferred(.subheadline, traits: traits)
            view.backgroundColor = .clear
            view.textColor = Self.descriptionColor
            view.isEditable = false
            view.isSelectable = true
            view.isScrollEnabled = false
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.accessibilityIdentifier = "video.introduction.description"
            insertSubview(view, belowSubview: arrow)
            descriptionView = view
            return view
        }

        private func measured(_ label: UILabel, width: CGFloat) -> CGFloat {
            ceil(label.sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude)).height)
        }
        private var titleTrailingInset: CGFloat { hasDescription ? Self.arrowWidth + Self.arrowGap : 0 }

        private func measurements(for width: CGFloat) -> Measurements {
            let contentWidth = max(1, width)
            var result: Measurements
            if let cachedMeasurements, cachedMeasurements.width == contentWidth {
                result = cachedMeasurements
            } else {
                let titleWidth = max(1, contentWidth - titleTrailingInset)
                result = Measurements(width: contentWidth, titleWidth: titleWidth,
                    titleHeight: measured(titleLabel, width: titleWidth),
                    metadataHeight: measured(metadataLabel, width: contentWidth))
            }
            // A collapsed card never needs TextKit to lay out its hidden body.
            if expanded, hasDescription, let descriptionView, result.descriptionHeight == nil {
                let proposal = CGSize(width: contentWidth, height: .greatestFiniteMagnitude)
                result.descriptionHeight = ceil(descriptionView.sizeThatFits(proposal).height)
            }
            cachedMeasurements = result
            return result
        }

        func height(for width: CGFloat) -> CGFloat {
            let layout = measurements(for: width)
            var height = 2 * Self.verticalInset + layout.titleHeight + 6 + layout.metadataHeight
            if expanded, let bodyHeight = layout.descriptionHeight {
                height += Self.descriptionGap + bodyHeight
            }
            return height
        }
        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: bounds.width > 0 ? height(for: bounds.width) : UIView.noIntrinsicMetric)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            UIView.performWithoutAnimation {
                let layout = measurements(for: bounds.width)
                titleLabel.frame = CGRect(x: 0, y: Self.verticalInset, width: layout.titleWidth, height: layout.titleHeight)
                // 单行 18pt 中文标题的真实行盒是 25.2pt，不是 SF Pro 的 21.5pt；
                // 箭头在首行真实行盒内居中，才不会比标题中心偏高约 2pt。
                let firstLineHeight = max(titleLabel.font.lineHeight,
                                          CJKTextMetrics.metrics(for: titleLabel.font).lineHeight)
                arrow.frame = CGRect(x: bounds.width - Self.arrowWidth, y: Self.verticalInset,
                                     width: Self.arrowWidth, height: firstLineHeight)
                metadataLabel.frame = CGRect(x: 0, y: titleLabel.frame.maxY + 6, width: layout.width, height: layout.metadataHeight)
                if expanded, let bodyHeight = layout.descriptionHeight {
                    descriptionView?.frame = CGRect(x: 0, y: metadataLabel.frame.maxY + Self.descriptionGap,
                                                    width: layout.width, height: bodyHeight)
                }
            }
        }
        @objc private func toggle() { if hasDescription { onToggle?() } }
        @objc private func accessibilityToggle() -> Bool { toggle(); return hasDescription }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // Leave text selection and its menu to UITextView.
            guard let descriptionView else { return true }
            return !(touch.view?.isDescendant(of: descriptionView) ?? false)
        }
    }
}
