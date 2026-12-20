import NeoBiliDomain
import SwiftUI
import UIKit

struct NativeRelatedVideoCard: UIViewRepresentable {
    let video: VideoSummary
    var isMenuPreview = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var scale
    @Environment(\.imagePipeline) private var pipeline
    func makeUIView(context: Context) -> CardView {
        let card = CardView(frame: .zero, pipeline: pipeline)
        if isMenuPreview { card.traitOverrides.userInterfaceLevel = .elevated }
        return card
    }
    func updateUIView(_ view: CardView, context: Context) { view.configure(video, typeSize: typeSize, scale: scale) }

    /// 卡面外的半间距与卡面内的内边距，使按下高亮和上下文菜单抬起时四周都有均匀留白，同时封面左缘仍对齐 16pt 基准线。
    static let verticalInset: CGFloat = VideoListCardLayout.cardVerticalSpacing
    static let contentPadding: CGFloat = VideoListCardLayout.contentPadding
    static let coverSize = CGSize(width: 160, height: 90)
    static let coverTextSpacing: CGFloat = 10
    private static let minimumOwnerY: CGFloat = 54
    static let secondaryTextColor = UIColor.secondaryLabel
    static let tertiaryTextColor = UIColor.tertiaryLabel

    static func cardHeight(typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let titleFont = AppFont.uiFont(ofSize: AppFont.preferred(.subheadline, traits: traits).pointSize, weight: .medium)
        let titleHeight = ceil(titleLineHeight(for: titleFont) * 2)
        let ownerFont = AppFont.preferred(.caption1, traits: traits)
        let ownerHeight = ceil(max(ownerFont.lineHeight, CJKTextMetrics.metrics(for: ownerFont).lineHeight))
        let metadataHeight = ownerHeight
        let innerHeight = max(coverSize.height, max(minimumOwnerY, titleHeight + 4) + max(18, ownerHeight) + 1 + max(17, metadataHeight))
        return innerHeight + 2 * contentPadding
    }

    /// 15pt 苹方两行标题需要 42pt；之前按 SF Pro 的 `lineHeight` 只留了 36pt。
    private static func titleLineHeight(for font: UIFont) -> CGFloat {
        max(font.lineHeight, CJKTextMetrics.metrics(for: font).lineHeight)
    }

    final class CardView: UIView {
        private let cover: NativeHomeVideoCard.CardImageView
        private let title = UILabel()
        private let owner = UILabel()
        private let playIcon = UIImageView()
        private let playCountLabel = UILabel()
        private let clockIcon = UIImageView()
        private let durationLabel = UILabel()
        private var playCountWidth: CGFloat = 0
        private var durationWidth: CGFloat = 0
        private var video: VideoSummary?
        private var typeSize: DynamicTypeSize?
        private var scale: CGFloat = 0
        override convenience init(frame: CGRect) {
            self.init(frame: frame, pipeline: .live)
        }

        init(frame: CGRect, pipeline: BiliImagePipeline) {
            cover = NativeHomeVideoCard.CardImageView(pipeline: pipeline)
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isOpaque = true
            // 长按时系统会单独抬起卡面，标题与封面共用卡片自身的底色。
            backgroundColor = .systemBackground
            layer.cornerRadius = VideoListCardLayout.cardCornerRadius
            layer.cornerCurve = .continuous
            clipsToBounds = true
            for view in [cover, title, owner, playIcon, playCountLabel, clockIcon, durationLabel] { addSubview(view) }
            // 与横向视频列表卡片封面同一圆角规格，与外层卡片圆角同心。
            cover.layer.cornerRadius = VideoListCardLayout.imageCornerRadius
            cover.layer.cornerCurve = .continuous
            title.numberOfLines = 2
            title.textColor = .label
            owner.textColor = NativeRelatedVideoCard.secondaryTextColor
            playCountLabel.textColor = NativeRelatedVideoCard.tertiaryTextColor
            durationLabel.textColor = NativeRelatedVideoCard.tertiaryTextColor
            playIcon.tintColor = NativeRelatedVideoCard.tertiaryTextColor
            clockIcon.tintColor = NativeRelatedVideoCard.tertiaryTextColor
            playIcon.contentMode = .scaleAspectFit
            clockIcon.contentMode = .scaleAspectFit
            isAccessibilityElement = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        func configure(_ video: VideoSummary, typeSize: DynamicTypeSize, scale: CGFloat) {
            guard self.video != video || self.typeSize != typeSize || self.scale != scale else { return }
            if self.typeSize != typeSize {
                let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
                let font = AppFont.preferred(.subheadline, traits: traits)
                let metaFont = AppFont.preferred(.caption1, traits: traits)
                title.font = AppFont.uiFont(ofSize: font.pointSize, weight: .medium)
                owner.font = metaFont
                playCountLabel.font = metaFont
                durationLabel.font = metaFont
                playIcon.image = Self.cachedSymbol("play.rectangle", font: metaFont)
                clockIcon.image = Self.cachedSymbol(AppSymbol.duration, font: metaFont)
            }
            self.video = video; self.typeSize = typeSize; self.scale = scale
            // 两行标题按真实 CJK 行盒排版，和 `cardHeight` 的预留一致，汉字不会被裁切。
            let titleFont = title.font ?? AppFont.uiFont(ofSize: 15, weight: .medium)
            let paragraph = NSMutableParagraphStyle()
            let lineHeight = NativeRelatedVideoCard.titleLineHeight(for: titleFont)
            paragraph.minimumLineHeight = lineHeight
            paragraph.maximumLineHeight = lineHeight
            paragraph.lineBreakMode = .byTruncatingTail
            title.attributedText = NSAttributedString(string: video.title, attributes: [
                .font: titleFont,
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph
            ])
            owner.text = video.owner.name
            let viewText = video.stat.view.biliCountText
            let durationText = video.formattedDuration
            playCountLabel.text = viewText
            durationLabel.text = durationText
            playCountWidth = ceil(playCountLabel.intrinsicContentSize.width)
            durationWidth = ceil(durationLabel.intrinsicContentSize.width)
            cover.load(video.secureCoverURL, size: NativeRelatedVideoCard.coverSize, scale: scale)
            accessibilityLabel = String(localized: "\(video.title)，\(video.owner.name)，\(viewText)次播放，\(durationText)")
            setNeedsLayout()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            let pad = NativeRelatedVideoCard.contentPadding
            cover.frame = CGRect(x: pad, y: pad, width: NativeRelatedVideoCard.coverSize.width, height: NativeRelatedVideoCard.coverSize.height)
            let x = cover.frame.maxX + NativeRelatedVideoCard.coverTextSpacing
            let width = max(0, bounds.width - pad - x)
            let titleLineHeight = NativeRelatedVideoCard.titleLineHeight(for: title.font)
            title.frame = CGRect(x: x, y: pad, width: width, height: ceil(titleLineHeight * 2))
            let ownerLineHeight = max(owner.font.lineHeight, CJKTextMetrics.metrics(for: owner.font).lineHeight)
            owner.frame = CGRect(x: x, y: max(pad + NativeRelatedVideoCard.minimumOwnerY, title.frame.maxY + 4), width: width,
                                 height: max(18, ceil(ownerLineHeight)))
            let metaY = owner.frame.maxY + 1
            let metaFont = playCountLabel.font ?? AppFont.preferred(.caption1)
            let metaMetrics = CJKTextMetrics.metrics(for: metaFont)
            let usesCJKBox = metaMetrics.lineHeight >= metaFont.lineHeight
            let metaLineHeight = usesCJKBox ? metaMetrics.lineHeight : metaFont.lineHeight
            let metaAscent = usesCJKBox ? metaMetrics.ascent : metaFont.ascender
            let metaHeight = max(17, ceil(metaLineHeight))
            // SF Symbol 的图片自带透明留白、宽高比与基线偏移，直接按 `image.size` 放置。
            // 塞进 `pointSize × pointSize` 方框会把 `play.rectangle` 压扁。
            let baseline = metaY + (metaHeight - metaLineHeight) / 2 + metaAscent
            let opticalCenter = baseline - metaMetrics.opticalCenter
            if let playImage = playIcon.image {
                let playSize = playImage.size
                let playY = playImage.baselineOffsetFromBottom.map { baseline - (playSize.height - $0) }
                    ?? (opticalCenter - playSize.height / 2)
                playIcon.frame = CGRect(x: x, y: playY, width: playSize.width, height: playSize.height)
            }
            let playX = playIcon.frame.maxX + 3
            let trailingLimit = bounds.width - pad
            playCountLabel.frame = CGRect(x: playX, y: metaY, width: min(playCountWidth, max(0, trailingLimit - playX)), height: metaHeight)
            let clockX = playCountLabel.frame.maxX + 10
            if let clockImage = clockIcon.image {
                let clockSize = clockImage.size
                let clockY = clockImage.baselineOffsetFromBottom.map { baseline - (clockSize.height - $0) }
                    ?? (opticalCenter - clockSize.height / 2)
                clockIcon.frame = CGRect(x: clockX, y: clockY, width: clockSize.width, height: clockSize.height)
            }
            let durX = clockIcon.frame.maxX + 3
            durationLabel.frame = CGRect(x: durX, y: metaY, width: min(durationWidth, max(0, trailingLimit - durX)), height: metaHeight)
        }

        private static var symbolCache: [String: UIImage] = [:]
        private static func cachedSymbol(_ name: String, font: UIFont) -> UIImage? {
            let key = "\(name)|\(font.fontName)|\(font.pointSize)"
            if let cached = symbolCache[key] { return cached }
            guard let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font))?
                .withRenderingMode(.alwaysTemplate) else { return nil }
            symbolCache[key] = image
            return image
        }
    }
}

/// 纯原生相关视频复用单元：直接承载 CardView 与按下高亮，彻底省去
/// UIHostingController / GeometryReader / UIViewRepresentable 双重桥接开销。
final class RelatedVideoCollectionCell: UICollectionViewCell {
    private var cardView: NativeRelatedVideoCard.CardView?
    private weak var imageCache: BiliImageCache?
    private let highlightView: UIView = {
        let view = UIView()
        view.backgroundColor = .tertiarySystemFill
        view.layer.cornerRadius = VideoListCardLayout.cardCornerRadius
        view.layer.cornerCurve = .continuous
        view.isUserInteractionEnabled = false
        view.isHidden = true
        return view
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.addSubview(highlightView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        alpha = 1
    }

    override var isHighlighted: Bool {
        didSet { highlightView.isHidden = !isHighlighted }
    }

    func configure(video: VideoSummary, typeSize: DynamicTypeSize, scale: CGFloat, pipeline: BiliImagePipeline) {
        if cardView == nil || imageCache !== pipeline.cache {
            cardView?.removeFromSuperview()
            let card = NativeRelatedVideoCard.CardView(frame: contentView.bounds, pipeline: pipeline)
            contentView.insertSubview(card, belowSubview: highlightView)
            cardView = card
            imageCache = pipeline.cache
        }
        cardView?.configure(video, typeSize: typeSize, scale: scale)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cardView?.frame = contentView.bounds
        highlightView.frame = contentView.bounds
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        attributes
    }
}
