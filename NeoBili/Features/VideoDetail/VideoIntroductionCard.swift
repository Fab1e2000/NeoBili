import NeoBiliDomain
import SwiftUI
import UIKit

/// Shared typography and selection behavior for the native collection cell
/// and standalone previews. The collection uses IntroductionView directly.
struct VideoIntroductionCard: View {
    let title: String
    let metadata: String
    let bvid: String
    let desc: String
    @Binding var isExpanded: Bool
    var onCopyBvid: ((String) -> Void)? = nil
    var onOpenLink: ((URL) -> Void)? = nil

    init(title: String, stat: VideoStat, pubdate: Int, bvid: String = "", desc: String,
         isExpanded: Binding<Bool>, onCopyBvid: ((String) -> Void)? = nil, onOpenLink: ((URL) -> Void)? = nil) {
        self.init(title: title, metadata: NativeVideoIntroductionCard.metadataText(stat: stat, pubdate: pubdate),
                  bvid: bvid, desc: desc, isExpanded: isExpanded, onCopyBvid: onCopyBvid, onOpenLink: onOpenLink)
    }

    init(title: String, metadata: String, bvid: String = "", desc: String = "",
         isExpanded: Binding<Bool>, onCopyBvid: ((String) -> Void)? = nil, onOpenLink: ((URL) -> Void)? = nil) {
        self.title = title
        self.metadata = metadata
        self.bvid = bvid
        self.desc = desc
        self._isExpanded = isExpanded
        self.onCopyBvid = onCopyBvid
        self.onOpenLink = onOpenLink
    }

    var body: some View {
        NativeVideoIntroductionCard(title: title, metadata: metadata, bvid: bvid, desc: desc,
                                    isExpanded: isExpanded, onToggle: { isExpanded.toggle() },
                                    onCopyBvid: onCopyBvid, onOpenLink: onOpenLink)
    }
}

struct NativeVideoIntroductionCard: UIViewRepresentable {
    let title: String
    let metadata: String
    var bvid: String = ""
    let desc: String
    let isExpanded: Bool
    let onToggle: () -> Void
    var onCopyBvid: ((String) -> Void)? = nil
    var onOpenLink: ((URL) -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.appThemeUIAccentColor) private var uiAccentColor
    @Environment(\.openURL) private var openURL
    @Environment(\.commentTimeJump) private var commentTimeJump

    func makeUIView(context: Context) -> IntroductionView { IntroductionView() }
    func updateUIView(_ view: IntroductionView, context: Context) {
        view.configure(title: title, metadata: metadata, bvid: bvid,
                       description: desc, expanded: isExpanded, typeSize: typeSize,
                       accentColor: uiAccentColor)
        view.onToggle = onToggle
        view.onCopyBvid = onCopyBvid
        if let onOpenLink {
            view.onOpenLink = onOpenLink
        } else {
            let jump = commentTimeJump
            let open = openURL
            view.onOpenLink = { url in
                if let seconds = CommentTimeLinks.seconds(from: url) {
                    jump?(seconds)
                } else {
                    open(url)
                }
            }
        }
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

    /// 平铺在页面上，不加底色：左右与页面正文对齐，未展开时标题折叠为两行，展开后展示完整标题、可复制 BV 号与富文本简介。
    final class IntroductionView: UIView, UIGestureRecognizerDelegate, UITextViewDelegate {
        private static let collapsedTitleLines = 2
        private static let verticalInset: CGFloat = 2
        /// 展开箭头占用的宽度，标题为它让出右侧空间。
        private static let arrowWidth: CGFloat = 16
        private static let arrowGap: CGFloat = 8
        /// 元信息、BV 号胶囊与展开正文之间的纵向间距。
        private static let bvidGap: CGFloat = 8
        private static let descriptionGap: CGFloat = 10
        private static let bodyLineSpacing: CGFloat = 4
        private static let bodyParagraphSpacing: CGFloat = 8
        /// 标题字号，按 title3 的档位随动态字体缩放。
        private static let titlePointSize: CGFloat = 18
        /// 元信息与展开箭头统一使用系统次级标签色，正文用 80% 动态主文字色。
        private static let metadataColor = UIColor.secondaryLabel
        static let descriptionColor = UIColor { traits in
            UIColor.label.resolvedColor(with: traits).withAlphaComponent(0.8)
        }

        private final class HitExpandedCapsuleButton: UIButton {
            override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
                guard isUserInteractionEnabled, !isHidden else { return false }
                let dx = min(0, (bounds.width - 44) / 2)
                let dy = min(0, (bounds.height - 44) / 2)
                return bounds.insetBy(dx: dx, dy: dy).contains(point)
            }
        }

        let titleLabel = UILabel()
        private let metadataLabel = UILabel()
        private let arrow = UIImageView()
        private let bvidButton = HitExpandedCapsuleButton(type: .system)
        private var descriptionView: UITextView?
        private var bvidText = ""
        private var rawDescriptionInput: String?
        private var descriptionText = ""
        private var accentColor: UIColor = AppTheme.current.uiAccentColor

        var currentDescriptionAttributedText: NSAttributedString? {
            descriptionView?.attributedText
        }
        private var needsDescriptionUpdate = false
        private var typeSize: DynamicTypeSize?
        private var expanded = false
        private var hasDescription = false
        private var hasBvid = false
        private var cachedMeasurements: Measurements?
        var onToggle: (() -> Void)?
        var onCopyBvid: ((String) -> Void)?
        var onOpenLink: ((URL) -> Void)?

        private struct Measurements {
            let width: CGFloat
            let titleWidth: CGFloat
            let collapsedTitleHeight: CGFloat
            let expandedTitleHeight: CGFloat
            let metadataHeight: CGFloat
            let bvidSize: CGSize
            let canExpand: Bool
            var descriptionHeight: CGFloat?

            func titleHeight(expanded: Bool) -> CGFloat {
                expanded ? expandedTitleHeight : collapsedTitleHeight
            }
        }

        init() {
            super.init(frame: .zero)
            clipsToBounds = true
            titleLabel.numberOfLines = Self.collapsedTitleLines
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.textColor = .label
            titleLabel.accessibilityIdentifier = "video.introduction.title"
            metadataLabel.numberOfLines = 0
            metadataLabel.textColor = Self.metadataColor
            metadataLabel.accessibilityIdentifier = "video.introduction.metadata"
            arrow.tintColor = Self.metadataColor
            // 图片按原生尺寸居中放置；`scaleAspectFit` 会把它放大到整个行高。
            arrow.contentMode = .center
            arrow.isAccessibilityElement = false

            bvidButton.isHidden = true
            bvidButton.accessibilityIdentifier = "video.introduction.bvid"
            bvidButton.addAction(UIAction { [weak self] _ in self?.copyBvid() }, for: .primaryActionTriggered)

            for view in [titleLabel, metadataLabel, bvidButton, arrow] { addSubview(view) }
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggle))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            addGestureRecognizer(tap)

            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.refreshDescriptionAppearanceForTraitChange()
            }
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private static let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        private static let darkTraits = UITraitCollection(userInterfaceStyle: .dark)

        private static func colorsMatch(_ lhs: UIColor, _ rhs: UIColor) -> Bool {
            lhs.resolvedColor(with: lightTraits) == rhs.resolvedColor(with: lightTraits)
                && lhs.resolvedColor(with: darkTraits) == rhs.resolvedColor(with: darkTraits)
        }

        @discardableResult
        func configure(title: String, metadata: String, bvid: String = "", description: String,
                       expanded: Bool, typeSize: DynamicTypeSize,
                       accentColor: UIColor = AppTheme.current.uiAccentColor) -> Bool {
            let trimmedBvid = bvid.trimmingCharacters(in: .whitespacesAndNewlines)
            let fontChanged = self.typeSize != typeSize
            let accentChanged = !Self.colorsMatch(self.accentColor, accentColor)
            let titleChanged = titleLabel.text != title
            let metadataChanged = metadataLabel.text != metadata
            let bvidChanged = bvidText != trimmedBvid
            let descriptionChanged = rawDescriptionInput != description
            let expandedChanged = self.expanded != expanded
            guard fontChanged || accentChanged || titleChanged || metadataChanged || bvidChanged || descriptionChanged || expandedChanged else {
                return false
            }
            if accentChanged {
                self.accentColor = accentColor
                descriptionView?.linkTextAttributes = [.foregroundColor: accentColor]
                needsDescriptionUpdate = true
            }
            if fontChanged {
                self.typeSize = typeSize
                let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
                titleLabel.font = UIFontMetrics(forTextStyle: .title3).scaledFont(
                    for: AppFont.uiFont(ofSize: Self.titlePointSize, weight: .semibold), compatibleWith: traits)
                metadataLabel.font = AppFont.preferred(.footnote, traits: traits)
                needsDescriptionUpdate = true
            }
            let previouslyHadDescription = hasDescription
            let previouslyHadBvid = hasBvid
            if titleChanged { titleLabel.text = title }
            if metadataChanged { metadataLabel.text = metadata }
            if bvidChanged {
                bvidText = trimmedBvid
                hasBvid = !trimmedBvid.isEmpty
            }
            if fontChanged || bvidChanged {
                updateBvidButton(typeSize: typeSize)
            }
            if descriptionChanged {
                rawDescriptionInput = description
                // 单遍解码 HTML 实体（如 `&amp;` -> `&`），既避免 `&amp;#34;` 二次解码，也让简介内带多参数的 URL 正常识别。
                let decoded = CommentTextEntities.decode(description)
                descriptionText = decoded
                needsDescriptionUpdate = true
                hasDescription = !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if fontChanged || titleChanged || metadataChanged
                || previouslyHadDescription != hasDescription || previouslyHadBvid != hasBvid || bvidChanged {
                cachedMeasurements = nil
            } else if descriptionChanged {
                cachedMeasurements?.descriptionHeight = nil
            }
            self.expanded = expanded
            titleLabel.numberOfLines = expanded ? 0 : Self.collapsedTitleLines
            titleLabel.lineBreakMode = expanded ? .byWordWrapping : .byTruncatingTail

            bvidButton.isHidden = !(expanded && hasBvid)
            if expanded && hasDescription {
                let view = descriptionView ?? makeDescriptionView()
                if needsDescriptionUpdate {
                    applyFormattedDescription(to: view, typeSize: typeSize)
                    needsDescriptionUpdate = false
                    cachedMeasurements?.descriptionHeight = nil
                }
                view.isHidden = false
            } else {
                descriptionView?.isHidden = true
            }
            let arrowPointSize = max(11, (titleLabel.font.pointSize * 0.78).rounded())
            arrow.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: arrowPointSize, weight: .semibold))
            updateExpandAffordance(canExpand: hasDescription || hasBvid || (cachedMeasurements?.canExpand ?? false))
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            return true
        }

        private func updateBvidButton(typeSize: DynamicTypeSize) {
            guard hasBvid else { return }
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
            let font = AppFont.preferred(.caption1, weight: .medium, traits: traits)
            var config = UIButton.Configuration.filled()
            config.cornerStyle = .capsule
            config.baseBackgroundColor = .tertiarySystemFill
            config.baseForegroundColor = .secondaryLabel
            config.image = UIImage(systemName: "doc.on.doc",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: max(10, font.pointSize * 0.9), weight: .medium))
            config.imagePadding = 5
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
            config.attributedTitle = AttributedString(bvidText, attributes: AttributeContainer([.font: font]))
            bvidButton.configuration = config
            bvidButton.accessibilityLabel = String(localized: "稿件编号 \(bvidText)，轻点复制")
        }

        private func updateExpandAffordance(canExpand: Bool) {
            arrow.isHidden = !canExpand
            titleLabel.accessibilityCustomActions = canExpand ? [UIAccessibilityCustomAction(
                name: expanded ? String(localized: "收起简介") : String(localized: "展开简介"),
                target: self, selector: #selector(accessibilityToggle))] : []
            titleLabel.accessibilityValue = canExpand
                ? (expanded ? String(localized: "已展开") : String(localized: "已收起"))
                : nil
        }

        private func makeDescriptionView() -> UITextView {
            let view = UITextView()
            view.backgroundColor = .clear
            view.isEditable = false
            view.isSelectable = true
            view.isScrollEnabled = false
            view.delegate = self
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.linkTextAttributes = [.foregroundColor: accentColor]
            view.accessibilityIdentifier = "video.introduction.description"
            insertSubview(view, belowSubview: arrow)
            descriptionView = view
            return view
        }

        private func applyFormattedDescription(to view: UITextView, typeSize: DynamicTypeSize) {
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
            let font = AppFont.preferred(.subheadline, traits: traits)
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = CJKTextMetrics.metrics(for: font).lineHeight
            paragraph.lineSpacing = Self.bodyLineSpacing
            paragraph.paragraphSpacing = Self.bodyParagraphSpacing

            let baseAttributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: Self.descriptionColor,
                .paragraphStyle: paragraph
            ]
            let detected = CommentLinks.links(in: descriptionText, metadata: [:], includesTimes: true)
            if detected.isEmpty {
                view.attributedText = NSAttributedString(string: descriptionText, attributes: baseAttributes)
                return
            }
            let source = descriptionText as NSString
            let attributed = NSMutableAttributedString()
            var cursor = 0
            for link in detected {
                if link.range.location > cursor {
                    let plain = source.substring(with: NSRange(location: cursor, length: link.range.location - cursor))
                    attributed.append(NSAttributedString(string: plain, attributes: baseAttributes))
                }
                var linkAttrs = baseAttributes
                linkAttrs[.link] = link.url
                linkAttrs[.foregroundColor] = accentColor
                attributed.append(NSAttributedString(string: link.title, attributes: linkAttrs))
                cursor = NSMaxRange(link.range)
            }
            if cursor < source.length {
                attributed.append(NSAttributedString(string: source.substring(from: cursor), attributes: baseAttributes))
            }
            view.attributedText = attributed
        }

        private func refreshDescriptionAppearanceForTraitChange() {
            guard expanded, hasDescription, let view = descriptionView, let typeSize else { return }
            let selectedRange = view.selectedRange
            view.linkTextAttributes = [.foregroundColor: accentColor]
            applyFormattedDescription(to: view, typeSize: typeSize)
            if selectedRange.location != NSNotFound,
               NSMaxRange(selectedRange) <= view.attributedText.length {
                view.selectedRange = selectedRange
            }
            view.setNeedsDisplay()
        }

        private func measuredTitleHeight(lines: Int, width: CGFloat) -> CGFloat {
            let savedLines = titleLabel.numberOfLines
            let savedMode = titleLabel.lineBreakMode
            titleLabel.numberOfLines = lines
            titleLabel.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
            let height = ceil(titleLabel.sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude)).height)
            titleLabel.numberOfLines = savedLines
            titleLabel.lineBreakMode = savedMode
            return height
        }

        private func measured(_ label: UILabel, width: CGFloat) -> CGFloat {
            ceil(label.sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude)).height)
        }

        private func measurements(for width: CGFloat) -> Measurements {
            let contentWidth = max(1, width)
            var result: Measurements
            if let cachedMeasurements, cachedMeasurements.width == contentWidth {
                result = cachedMeasurements
            } else {
                let arrowSpace = Self.arrowWidth + Self.arrowGap
                let candidateArrowWidth = max(1, contentWidth - arrowSpace)
                let collapsedWithArrow = measuredTitleHeight(lines: Self.collapsedTitleLines, width: candidateArrowWidth)
                let expandedWithArrow = measuredTitleHeight(lines: 0, width: candidateArrowWidth)
                let needsExpand: Bool
                let resolvedTitleWidth: CGFloat
                let collapsedHeight: CGFloat
                let expandedHeight: CGFloat
                if hasDescription || hasBvid {
                    needsExpand = true
                    resolvedTitleWidth = candidateArrowWidth
                    collapsedHeight = collapsedWithArrow
                    expandedHeight = expandedWithArrow
                } else {
                    let collapsedFull = measuredTitleHeight(lines: Self.collapsedTitleLines, width: contentWidth)
                    let expandedFull = measuredTitleHeight(lines: 0, width: contentWidth)
                    if expandedFull > collapsedFull + 1 {
                        needsExpand = true
                        resolvedTitleWidth = candidateArrowWidth
                        collapsedHeight = collapsedWithArrow
                        expandedHeight = expandedWithArrow
                    } else {
                        needsExpand = false
                        resolvedTitleWidth = contentWidth
                        collapsedHeight = collapsedFull
                        expandedHeight = expandedFull
                    }
                }
                let bvidFitting = hasBvid
                    ? bvidButton.sizeThatFits(CGSize(width: contentWidth, height: 44))
                    : .zero
                let bvidSize = hasBvid
                    ? CGSize(width: min(contentWidth, ceil(bvidFitting.width)), height: max(26, ceil(bvidFitting.height)))
                    : .zero
                result = Measurements(
                    width: contentWidth,
                    titleWidth: resolvedTitleWidth,
                    collapsedTitleHeight: collapsedHeight,
                    expandedTitleHeight: expandedHeight,
                    metadataHeight: measured(metadataLabel, width: contentWidth),
                    bvidSize: bvidSize,
                    canExpand: needsExpand
                )
            }
            if expanded, hasDescription, let descriptionView, result.descriptionHeight == nil {
                let proposal = CGSize(width: contentWidth, height: .greatestFiniteMagnitude)
                result.descriptionHeight = ceil(descriptionView.sizeThatFits(proposal).height)
            }
            cachedMeasurements = result
            return result
        }

        func height(for width: CGFloat) -> CGFloat {
            let layout = measurements(for: width)
            var height = 2 * Self.verticalInset + layout.titleHeight(expanded: expanded) + 6 + layout.metadataHeight
            if expanded {
                if hasBvid {
                    height += Self.bvidGap + layout.bvidSize.height
                }
                if let bodyHeight = layout.descriptionHeight {
                    height += Self.descriptionGap + bodyHeight
                }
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
                updateExpandAffordance(canExpand: layout.canExpand)
                let currentTitleHeight = layout.titleHeight(expanded: expanded)
                titleLabel.frame = CGRect(x: 0, y: Self.verticalInset, width: layout.titleWidth, height: currentTitleHeight)
                let firstLineHeight = max(titleLabel.font.lineHeight,
                                          CJKTextMetrics.metrics(for: titleLabel.font).lineHeight)
                arrow.frame = CGRect(x: bounds.width - Self.arrowWidth, y: Self.verticalInset,
                                     width: Self.arrowWidth, height: firstLineHeight)
                metadataLabel.frame = CGRect(x: 0, y: titleLabel.frame.maxY + 6, width: layout.width, height: layout.metadataHeight)
                var cursorY = metadataLabel.frame.maxY
                if expanded, hasBvid {
                    bvidButton.frame = CGRect(x: 0, y: cursorY + Self.bvidGap,
                                              width: layout.bvidSize.width, height: layout.bvidSize.height)
                    cursorY = bvidButton.frame.maxY
                }
                if expanded, let bodyHeight = layout.descriptionHeight {
                    descriptionView?.frame = CGRect(x: 0, y: cursorY + Self.descriptionGap,
                                                    width: layout.width, height: bodyHeight)
                }
            }
        }

        @objc private func copyBvid() {
            guard hasBvid else { return }
            UIPasteboard.general.string = bvidText
            AppHaptics.selection()
            onCopyBvid?(bvidText)
        }

        @objc private func toggle() {
            let canExpand = cachedMeasurements?.canExpand ?? (hasDescription || hasBvid)
            if canExpand { onToggle?() }
        }

        @objc private func accessibilityToggle() -> Bool {
            let canExpand = cachedMeasurements?.canExpand ?? (hasDescription || hasBvid)
            if canExpand { onToggle?() }
            return canExpand
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if touch.view === bvidButton || (touch.view?.isDescendant(of: bvidButton) ?? false) {
                return false
            }
            if let descriptionView, touch.view?.isDescendant(of: descriptionView) ?? false {
                return false
            }
            return true
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            if case .link(let url) = textItem.content {
                return UIAction { [weak self] _ in
                    if let onOpenLink = self?.onOpenLink {
                        onOpenLink(url)
                    } else {
                        UIApplication.shared.open(url)
                    }
                }
            }
            return defaultAction
        }
    }
}
