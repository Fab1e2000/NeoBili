import NeoBiliDomain
import UIKit

@MainActor
struct NativeCommentActions {
    let author: (CommentMember) -> Void
    let link: (URL) -> Void
    let like: (Comment) -> Void
    let reply: (Comment) -> Void
    let expand: (Comment) -> Void
    let thread: (Comment) -> Void
    let picture: (ImageViewerPayload) -> Void
    let menu: CommentMenuRegistry?
}

final class NativeCommentCell: UICollectionViewCell {
    private let avatar = CommentImageButton()
    private let name = CommentLabelButton()
    private let badge = CommentLabelButton()
    private let pin = CommentLabelButton()
    private let message = NativeCommentTextView()
    private let expansion = CommentLabelButton()
    private let replyBlock = UIView()
    private let allReplies = CommentLabelButton()
    private let metadata = CommentLabelButton()
    private let like = CommentLabelButton()
    private let reply = CommentLabelButton()
    private var pictureViews: [CommentImageButton] = []
    private var interactionViews: [CommentLabelButton] = []
    private var previews: [NativeCommentTextView] = []
    private var markers: [ResolvedMenuMarkerView<CommentMenuTarget>] = []
    private var activeMarkers = 0
    private var imageTask: Task<Void, Never>?
    private var emoteTask: Task<Void, Never>?
    private let emoteObserver = UUID()
    private(set) var commentID: Int?
    private(set) var resources: CommentResources?
    private var displayed = false
    private var emoteStore: CommentEmoteStore?
    private weak var imageCache: BiliImageCache?

#if NEOBILI_REGRESSION
    var scheduledEmoteLoad: Task<Void, Never>? { emoteTask }
#endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.layer.cornerRadius = CommentLayout.avatarSize / 2
        replyBlock.backgroundColor = .secondarySystemBackground
        replyBlock.layer.cornerRadius = CommentLayout.replyCornerRadius
        replyBlock.layer.cornerCurve = .continuous
        replyBlock.isUserInteractionEnabled = false
        contentView.addSubview(replyBlock)
        for view in [avatar, name, badge, pin, message, expansion, allReplies, metadata, like, reply] as [UIView] {
            contentView.addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        endDisplaying()
        clear()
    }

    func clear() {
        stopLoading()
        clearContent()
        resources = nil
        commentID = nil
    }

    private func clearContent(keepingTextImages: Bool = false) {
        untrackMarkers()
        activeMarkers = 0
        for view in contentView.subviews { view.isHidden = true }
        if !keepingTextImages {
            message.reset()
            for preview in previews { preview.reset() }
        }
        accessibilityElements = []
    }

    func configure(row: CommentRowModel, layout: CommentRowGeometry, actions: NativeCommentActions,
                   store: CommentEmoteStore, pipeline: BiliImagePipeline) {
        let resources = layout.resources
        let retainsImages = imageCache === pipeline.cache && self.resources?.images == resources.images
            && commentID == row.comment.id
        let retainsTextImages = emoteStore === store && commentID == row.comment.id
        let retainsLoads = retainsImages && retainsTextImages && self.resources?.emotes == resources.emotes
        if !retainsLoads { stopLoading() }
        clearContent(keepingTextImages: retainsTextImages)
        imageCache = pipeline.cache
        self.resources = resources
        commentID = row.comment.id
        emoteStore = store
        let comment = row.comment
        let style: UIUserInterfaceStyle = layout.environment.scheme == .dark ? .dark : .light
        let theme = UIColor(layout.environment.theme).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        let authorLabel = String(localized: "查看\(comment.member.uname)的主页")
        let openAuthor: (() -> Void)? = comment.authorID == nil ? nil : { actions.author(comment.member) }
        accessibilityIdentifier = "comment.row.\(comment.id)"
        contentView.alpha = row.isDeleting ? 0.5 : 1
        contentView.isUserInteractionEnabled = !row.isDeleting

        avatar.frame = layout.avatar
        avatar.isHidden = false
        avatar.accessibilityLabel = authorLabel
        avatar.setAction(openAuthor)
        name.apply(layout.name, color: .label.withAlphaComponent(CommentLayout.emphasisOpacity),
                   accessibility: openAuthor == nil ? nil : authorLabel, action: openAuthor)
        badge.apply(layout.badge, color: theme)
        badge.layer.borderWidth = 0.7
        badge.layer.borderColor = theme.withAlphaComponent(0.65).cgColor
        badge.layer.cornerRadius = 4
        pin.apply(layout.pin, color: theme)
        let target = CommentMenuTarget(comment: comment, root: row.root, isDeleting: row.isDeleting)
        message.configure(layout.message, theme: theme, surface: .systemBackground, store: store,
                          scale: layout.environment.scale,
                          commands: { actions.menu?.commands(target) ?? [] }, open: actions.link)
        expansion.apply(layout.expansion, color: .label,
                        accessibility: row.isExpanded ? String(localized: "收起评论正文") : String(localized: "展开评论正文"),
                        action: { actions.expand(comment) })
        let menuFrame = layout.expansion.map { layout.message.frame.union($0.frame) } ?? layout.message.frame
        mark(index: 0, target: target, frame: menuFrame, surface: .systemBackground, text: message, registry: actions.menu?.markers,
             expansion: layout.expansion)

        var elements: [UIView] = openAuthor == nil ? [name] : [avatar, name]
        elements += [badge, pin, message, expansion]
        for (index, picture) in layout.pictures.enumerated() {
            let button = reuse(&pictureViews, index: index) { CommentImageButton() }
            if !retainsImages { button.imageView.image = nil }
            button.layer.cornerCurve = .continuous
            button.layer.cornerRadius = 4
            button.isHidden = false
            button.frame = picture.frame
            button.accessibilityLabel = String(localized: "第 \(index + 1) 张图片，共 \(comment.pictures.count) 张")
            button.setAction {
                actions.picture(ImageViewerPayload(urls: comment.pictures.map(\.secureURL), startIndex: index))
            }
            elements.append(button)
        }
        for (index, item) in layout.interactions.enumerated() {
            let label = reuse(&interactionViews, index: index) { CommentLabelButton() }
            label.apply(item, color: .secondaryLabel)
            elements.append(label)
        }
        metadata.apply(layout.metadata, color: .label.withAlphaComponent(CommentLayout.metadataOpacity))
        like.apply(layout.like, color: row.isLiked ? .label : .label.withAlphaComponent(CommentLayout.emphasisOpacity),
                   accessibility: row.isLiked ? String(localized: "取消点赞") : String(localized: "点赞"),
                   centered: true, action: { actions.like(comment) })
        like.accessibilityValue = "\(row.likeCount)"
        if row.isLiked { like.accessibilityTraits.insert(.selected) }
        reply.apply(layout.reply, color: .label.withAlphaComponent(CommentLayout.emphasisOpacity),
                    accessibility: String(localized: "回复评论"), centered: true, action: { actions.reply(comment) })
        elements += [metadata, like, reply]

        if let frame = layout.replyBlock {
            replyBlock.frame = frame
            replyBlock.isHidden = false
            for (index, item) in layout.previews.enumerated() {
                let preview = reuse(&previews, index: index) { NativeCommentTextView() }
                let row = row.previewReplies[index]
                let target = CommentMenuTarget(comment: row.comment, root: comment, isDeleting: row.isDeleting)
                preview.configure(item, theme: theme, surface: .secondarySystemBackground,
                                  store: store, scale: layout.environment.scale,
                                  commands: { actions.menu?.commands(target) ?? [] }) { url in
                    if url.scheme == "neobili", url.host == "comment-author" { actions.author(row.comment.member) }
                    else { actions.link(url) }
                }
                preview.accessibilityIdentifier = "comment.preview.\(row.comment.id)"
                preview.alpha = row.isDeleting ? 0.5 : 1
                preview.isUserInteractionEnabled = !row.isDeleting
                mark(index: index + 1, target: target, frame: item.frame, surface: .secondarySystemBackground,
                     text: preview, registry: actions.menu?.markers)
                elements.append(preview)
            }
            allReplies.apply(layout.allReplies, color: .label, action: { actions.thread(comment) })
            elements.append(allReplies)
        }
        for preview in previews.dropFirst(layout.previews.count) { preview.reset() }
        accessibilityElements = elements.filter { !$0.isHidden }
        if !retainsImages { avatar.imageView.image = nil }
        for button in pictureViews.dropFirst(layout.pictures.count) { button.imageView.image = nil }
        showCachedImages(pipeline: pipeline)
        if displayed && !retainsLoads { startLoading(pipeline: pipeline) }
    }

    private func reuse<View: UIView>(_ pool: inout [View], index: Int, make: () -> View) -> View {
        if index == pool.count {
            let view = make()
            contentView.addSubview(view)
            pool.append(view)
        }
        return pool[index]
    }

    private func mark(index: Int, target: CommentMenuTarget, frame: CGRect, surface: UIColor,
                      text: NativeCommentTextView, registry: ResolvedMenuRegistry<CommentMenuTarget>?,
                      expansion: CommentRowGeometry.Label? = nil) {
        let marker = reuse(&markers, index: index) { ResolvedMenuMarkerView<CommentMenuTarget>() }
        marker.isUserInteractionEnabled = false
        marker.isAccessibilityElement = false
        marker.isHidden = false
        marker.frame = frame
        marker.id = target
        marker.cornerRadius = 4
        marker.previewBackground = surface
        marker.registry = registry
        marker.makeDarkPreview = { [weak text] in
            let elevated = UIColor { traits in
                surface.resolvedColor(with: traits.modifyingTraits { $0.userInterfaceLevel = .elevated })
            }
            let preview = UIView(frame: CGRect(origin: .zero, size: frame.size))
            preview.backgroundColor = elevated
            if let copy = text?.copyForPreview(surface: elevated) {
                copy.frame.origin = .zero
                preview.addSubview(copy)
            }
            if let expansion {
                let label = CommentLabelButton()
                let spec = CommentRowGeometry.Label(frame: expansion.frame.offsetBy(dx: -frame.minX, dy: -frame.minY),
                             title: expansion.title, font: expansion.font, textWidth: expansion.textWidth)
                label.apply(spec, color: .label)
                preview.addSubview(label)
            }
            return preview
        }
        activeMarkers = index + 1
        if displayed { registry?.track(marker) }
    }

    func willDisplay(pipeline: BiliImagePipeline) {
        guard !displayed else { return }
        displayed = true
        for marker in markers.prefix(activeMarkers) { marker.registry?.track(marker) }
        // A prepared cell may have been configured before prefetch finished.
        showCachedImages(pipeline: pipeline, onlyMissing: true)
        startLoading(pipeline: pipeline)
    }

    func endDisplaying() {
        displayed = false
        untrackMarkers()
        stopLoading()
    }

    private func stopLoading() {
        imageTask?.cancel()
        imageTask = nil
        emoteTask?.cancel()
        emoteTask = nil
        emoteStore?.stopObservingRenders(emoteObserver)
    }

    private func untrackMarkers() {
        for marker in markers.prefix(activeMarkers) { marker.registry?.untrack(marker) }
    }

    private func imageView(for slot: CommentResources.Image.Slot) -> UIImageView {
        switch slot {
        case .avatar: avatar.imageView
        case .picture(let index): pictureViews[index].imageView
        }
    }

    private func showCachedImages(pipeline: BiliImagePipeline, onlyMissing: Bool = false) {
        for image in resources?.images ?? [] {
            let view = imageView(for: image.slot)
            if onlyMissing, view.image != nil { continue }
            if let bitmap = BiliImageMemoryCache.image(for: image.url, pixelSize: image.pixels, pipeline: pipeline) {
                view.image = bitmap
            }
        }
    }

    private func startLoading(pipeline: BiliImagePipeline) {
        guard let resources, let store = emoteStore else { return }
        let missing = resources.images.filter { imageView(for: $0.slot).image == nil }
        if !missing.isEmpty {
            imageTask = Task { [weak self] in
                await withTaskGroup(of: (CommentResources.Image.Slot, UIImage?).self) { group in
                    for image in missing {
                        group.addTask {
                            (image.slot, try? await BiliImageLoader.load(image.url, pixelSize: image.pixels, pipeline: pipeline))
                        }
                    }
                    for await (slot, bitmap) in group {
                        guard !Task.isCancelled else { return }
                        self?.imageView(for: slot).image = bitmap
                    }
                }
            }
        }
        if !resources.emotes.isEmpty {
            store.observeRenders(Set(resources.emotes.keys), observer: emoteObserver) { [weak self, weak store] url in
                guard let self, let store, let sizes = self.resources?.emotes[url] else { return }
                self.refreshEmotes(for: url, sizes: sizes, store: store)
            }
            var missing: [URL: Set<CommentEmoteStore.RenderSize>] = [:]
            for (url, sizes) in resources.emotes {
                let absent = refreshEmotes(for: url, sizes: sizes, store: store)
                if !absent.isEmpty { missing[url] = absent }
            }
            if !missing.isEmpty {
                emoteTask = Task { [missing] in await store.preload(renderSizes: missing) }
            }
        }
    }

    @discardableResult
    private func refreshEmotes(for url: URL, sizes: Set<CommentEmoteStore.RenderSize>,
                               store: CommentEmoteStore) -> Set<CommentEmoteStore.RenderSize> {
        var missing: Set<CommentEmoteStore.RenderSize> = []
        for size in sizes {
            guard let image = store.image(for: url, height: size.height, scale: size.scale, observesChanges: false) else {
                missing.insert(size)
                continue
            }
            let emote = CommentTextLayout.Emote(url: url, size: size)
            message.updateImage(image, for: emote)
            for view in previews where !view.isHidden { view.updateImage(image, for: emote) }
        }
        return missing
    }
}

private final class CommentLabelButton: UIControl {
    private let title = UILabel()
    private let icon = UIImageView()
    private var action: (() -> Void)?
    private var centered = false
    private var measuredTitleWidth: CGFloat = 0
    private var symbolSide: CGFloat = 0
    private var symbolSpacing: CGFloat = 0
    private var trailingSymbol = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        for view in [title, icon] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        title.lineBreakMode = .byTruncatingTail
        icon.contentMode = .scaleAspectFit
        addTarget(self, action: #selector(activate), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func activate() { action?() }
    override func accessibilityActivate() -> Bool {
        guard let action else { return false }
        action()
        return true
    }

    func apply(_ spec: CommentRowGeometry.Label?, color: UIColor, accessibility: String? = nil,
               centered: Bool = false, action: (() -> Void)? = nil) {
        isHidden = spec == nil
        self.action = action
        guard let spec else { return }
        frame = spec.frame
        self.centered = centered
        measuredTitleWidth = spec.textWidth
        title.text = spec.title
        title.font = spec.font
        title.textColor = color
        symbolSide = spec.symbolSide
        symbolSpacing = spec.symbolSpacing
        trailingSymbol = spec.trailingSymbol
        icon.image = spec.symbol.flatMap { symbol in
            let configuration = trailingSymbol
                ? UIImage.SymbolConfiguration(pointSize: symbolSide, weight: .semibold)
                : UIImage.SymbolConfiguration(font: spec.font)
            return UIImage(systemName: symbol, withConfiguration: configuration)
        }
        icon.tintColor = color
        isUserInteractionEnabled = action != nil
        isAccessibilityElement = true
        accessibilityLabel = accessibility ?? spec.title
        accessibilityTraits = action == nil ? .staticText : .button
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let center = centered || layer.borderWidth > 0
        let textWidth = max(0, min(bounds.width - symbolSide - symbolSpacing, measuredTitleWidth))
        let x = center ? max(0, (bounds.width - textWidth - symbolSide - symbolSpacing) / 2) : 0
        let iconX = trailingSymbol ? x + textWidth + symbolSpacing : x
        let titleX = trailingSymbol ? x : x + symbolSide + symbolSpacing
        icon.frame = CGRect(x: iconX, y: (bounds.height - symbolSide) / 2, width: symbolSide, height: symbolSide)
        title.frame = CGRect(x: titleX, y: 0, width: textWidth, height: bounds.height)
    }
}

private final class CommentImageButton: UIControl {
    let imageView = UIImageView()
    private var action: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.isUserInteractionEnabled = false
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.frame = bounds
        backgroundColor = .tertiarySystemFill
        addSubview(imageView)
        addTarget(self, action: #selector(activate), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func activate() { action?() }

    override func accessibilityActivate() -> Bool {
        guard let action else { return false }
        action()
        return true
    }

    func setAction(_ action: (() -> Void)?) {
        self.action = action
        isUserInteractionEnabled = action != nil
        isAccessibilityElement = action != nil
        accessibilityTraits = .button
    }
}

class NativeCommentTextView: UIView {
    private var text: CommentTextLayout?
    private var images: [CommentTextLayout.Emote: UIImage] = [:]
    private var theme = UIColor.tintColor
    private var drawingTraits: UITraitCollection?
    private var open: ((URL) -> Void)?
    private var commands: (() -> [CommentMenuCommand])?

#if NEOBILI_REGRESSION
    var renderedEmotes: Set<CommentTextLayout.Emote> { Set(images.keys) }
#endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        clipsToBounds = true
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ item: CommentRowGeometry.TextFrame, theme: UIColor, surface: UIColor, store: CommentEmoteStore,
                   scale: CGFloat, commands: @escaping () -> [CommentMenuCommand], open: @escaping (URL) -> Void) {
        let textChanged = text !== item.text
        let surfaceChanged = backgroundColor != surface
        let scaleChanged = contentScaleFactor != scale
        let traits = traitCollection
        var needsRedraw = textChanged || bounds.size != item.frame.size
            || self.theme != theme || surfaceChanged || scaleChanged
            || traits.hasDifferentColorAppearance(comparedTo: drawingTraits)
        drawingTraits = traits
        if frame != item.frame { frame = item.frame }
        if surfaceChanged { backgroundColor = surface }
        if textChanged, !images.isEmpty {
            images = images.filter { item.text.emoteFramesByURL[$0.key.url]?[$0.key] != nil }
        }
        text = item.text
        self.theme = theme
        self.commands = commands
        self.open = open
        for (url, variants) in item.text.emoteFramesByURL {
            for emote in variants.keys {
                // A visible paragraph can still use its bitmap after cache eviction.
                if let image = store.image(for: url, height: emote.size.height, scale: emote.size.scale, observesChanges: false),
                   images[emote] !== image {
                    images[emote] = image
                    needsRedraw = true
                }
            }
        }
        if scaleChanged { contentScaleFactor = scale }
        isHidden = false
        // Changes such as a like or reply count still rebind the actions.
        if needsRedraw { setNeedsDisplay() }
    }

    func reset() {
        text = nil
        images.removeAll(keepingCapacity: true)
        commands = nil
        open = nil
    }

    func updateImage(_ image: UIImage, for emote: CommentTextLayout.Emote) {
        guard let frames = text?.emoteFramesByURL[emote.url]?[emote], images[emote] !== image else { return }
        images[emote] = image
        for frame in frames { setNeedsDisplay(frame) }
    }

    override func draw(_ rect: CGRect) {
        backgroundColor?.setFill()
        UIRectFill(rect)
        text?.draw(theme: theme, images: images, in: rect)
    }

    private func link(at point: CGPoint) -> URL? {
        text?.links.first { $0.frames.contains(where: { $0.contains(point) }) }?.url
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) && link(at: point) != nil
    }

    @objc private func tapped(_ sender: UITapGestureRecognizer) {
        if let url = link(at: sender.location(in: self)) { open?(url) }
    }

    // Resolve commands only when accessibility needs them, using the current account.
    override var accessibilityElements: [Any]? {
        get {
            guard let text else { return nil }
            let paragraph = UIAccessibilityElement(accessibilityContainer: self)
            paragraph.accessibilityLabel = text.spokenText
            paragraph.accessibilityIdentifier = accessibilityIdentifier
            paragraph.accessibilityTraits = .staticText
            paragraph.accessibilityFrameInContainerSpace = bounds
            paragraph.accessibilityCustomActions = commands?().compactMap { command in
                guard !command.disabled else { return nil }
                return UIAccessibilityCustomAction(name: command.title) { _ in command.perform(); return true }
            }
            return [paragraph] + text.links.map { link in
                let element = CommentAccessibleLink(accessibilityContainer: self)
                element.accessibilityLabel = link.url.host == "comment-author"
                    ? String(localized: "查看\(link.title)的主页") : link.title
                element.accessibilityTraits = .link
                element.accessibilityFrameInContainerSpace = link.frames.reduce(CGRect.null) { $0.union($1) }
                element.open = { [weak self] in self?.open?(link.url) }
                return element
            }
        }
        set {}
    }

    func copyForPreview(surface: UIColor) -> UIView {
        let copy = NativeCommentTextView(frame: bounds)
        copy.backgroundColor = surface
        copy.text = text
        copy.images = images
        copy.theme = theme
        copy.contentScaleFactor = contentScaleFactor
        copy.setNeedsDisplay()
        return copy
    }
}

private final class CommentAccessibleLink: UIAccessibilityElement {
    var open: (() -> Void)?
    override func accessibilityActivate() -> Bool { open?(); return true }
}
