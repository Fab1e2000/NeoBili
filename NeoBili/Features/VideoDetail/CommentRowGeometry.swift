import NeoBiliCore
import NeoBiliDomain
import Synchronization
import SwiftUI
import UIKit

struct CommentGeometryEnvironment: Hashable, Sendable {
    let width: CGFloat
    let size: DynamicTypeSize
    let scale: CGFloat
    let bold: Bool
    let scheme: ColorScheme
    let theme: Color
    let includesTimes: Bool
    let allowsReply: Bool

    private struct FontKey: Hashable {
        let style: Font.TextStyle
        let weightRaw: CGFloat
        let size: DynamicTypeSize
        let bold: Bool
    }
    private static let fontCache = Mutex<[FontKey: UIFont]>([:])

    func font(_ style: Font.TextStyle, weight: UIFont.Weight = .regular) -> UIFont {
        let effectiveWeight: UIFont.Weight = bold ? .bold : weight
        let key = FontKey(style: style, weightRaw: effectiveWeight.rawValue, size: size, bold: bold)
        return Self.fontCache.withLock { cache in
            if let existing = cache[key] { return existing }
            let resolved: UIFont
            if style == .caption2 {
                let traits = UITraitCollection(preferredContentSizeCategory: CommentEmoteText.contentCategory(size))
                resolved = AppFont.preferred(.caption2, weight: effectiveWeight, traits: traits)
            } else {
                let base = CommentEmoteText.scaledFont(textStyle: style, typeSize: size)
                resolved = AppFont.uiFont(ofSize: base.pointSize, weight: effectiveWeight)
            }
            if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
            cache[key] = resolved
            return resolved
        }
    }

    func aligned(_ value: CGFloat) -> CGFloat { ceil(value * scale) / scale }
}

/// Each TextKit stack belongs to one prepared paragraph. After construction its
/// drawing state is serialized by the lock, including transient attachment images.
final class CommentTextLayout: @unchecked Sendable {
    struct Emote: Hashable, Sendable {
        let url: URL
        let size: CommentEmoteStore.RenderSize
    }
    struct Placement: Sendable {
        let emote: Emote
        let frame: CGRect
    }
    struct Link: Sendable {
        let url: URL
        let title: String
        let frames: [CGRect]
    }

    private struct Prefix: Hashable, Sendable {
        let name: String
        let authorID: Int?
        let uploader: Bool
    }

    private struct Key: Hashable, Sendable {
        let message: String
        let emotes: [String: CommentEmote]
        let links: [String: CommentJumpLink]
        let prefix: Prefix?
        let expanded: Bool
        let width: CGFloat
        let size: DynamicTypeSize
        let scale: CGFloat
        let bold: Bool
        let scheme: ColorScheme
        let theme: Color
        let includesTimes: Bool
    }

    private static let cache = ImageMemoryCache<Key, CommentTextLayout>(maximumBytes: 16 * 1024 * 1024, maximumEntries: 2048)

    static func prepared(comment: Comment, width: CGFloat, environment: CommentGeometryEnvironment,
                         prefix: Bool, uploader: Bool = false, expanded: Bool = false,
                         reusing previous: CommentTextLayout? = nil) -> CommentTextLayout {
        let author = prefix ? Prefix(name: comment.member.uname, authorID: comment.authorID, uploader: uploader) : nil
        let key = Key(message: comment.message, emotes: comment.emotes, links: comment.content.jumpURLs, prefix: author,
                      expanded: expanded, width: max(1, width), size: environment.size, scale: environment.scale,
                      bold: environment.bold, scheme: environment.scheme, theme: environment.theme,
                      includesTimes: environment.includesTimes)
        if let previous, previous.key == key { return previous }
        if let cached = cache.value(for: key) { return cached }
        let layout = CommentTextLayout(key: key, environment: environment)
        cache.insert(layout, for: key, cost: layout.cacheCost)
        return layout
    }

    let height: CGFloat
    let canExpand: Bool
    let spokenText: String
    let emotes: [Placement]
    let emoteFramesByURL: [URL: [Emote: [CGRect]]]
    let links: [Link]
    let cacheCost: Int
    private let emoteAttachments: [(Emote, NSTextAttachment)]
    private let badge: (frame: CGRect, title: String, font: UIFont)?
    private let storage: NSTextStorage
    private let manager: NSLayoutManager
    private let container: NSTextContainer
    private let glyphs: NSRange
    private let key: Key
    private let lock = NSLock()
    private static let emptyAttachmentImage = UIImage()

    private init(key: Key, environment: CommentGeometryEnvironment) {
        self.key = key
        let font = environment.font(key.prefix == nil ? .subheadline : .footnote)
        let ink = environment.scheme == .dark ? UIColor.white : .black
        let traits = UITraitCollection(userInterfaceStyle: environment.scheme == .dark ? .dark : .light)
        let linkColor = UIColor(environment.theme).resolvedColor(with: traits)
        let text = NSMutableAttributedString()
        var pendingEmotes: [(Int, Emote)] = []
        var attachments: [(Emote, NSTextAttachment)] = []
        var pendingLinks: [(NSRange, URL, String)] = []
        var pendingBadge: (index: Int, size: CGSize, title: String, font: UIFont)?
        var spoken = ""
        func append(_ value: String, font: UIFont, color: UIColor, link: URL? = nil) {
            if let link { pendingLinks.append((NSRange(location: text.length, length: value.utf16.count), link, value)) }
            text.append(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color]))
            spoken += value
        }
        @discardableResult func attachment(_ size: CGSize, baseline: CGFloat) -> NSTextAttachment {
            let attachment = NSTextAttachment()
            attachment.image = Self.emptyAttachmentImage
            attachment.bounds = CGRect(x: 0, y: baseline, width: size.width, height: size.height)
            let run = NSMutableAttributedString(attachment: attachment)
            run.addAttribute(.font, value: font, range: NSRange(location: 0, length: run.length))
            text.append(run)
            return attachment
        }
        if let prefix = key.prefix {
            let url = prefix.authorID.flatMap { URL(string: "neobili://comment-author/\($0)") }
            append(prefix.name, font: environment.font(.footnote, weight: .medium),
                   color: ink.withAlphaComponent(CommentLayout.emphasisOpacity), link: url)
            if prefix.uploader {
                append(" ", font: font, color: ink)
                let title = String(localized: "UP 主")
                let face = environment.font(.caption2, weight: .semibold)
                let measured = (title as NSString).size(withAttributes: [.font: face])
                // 苹方 / 思源宋体的 CJK 行盒（11pt 下约 15.4pt）本身已包含约 5.5pt 的上下字面留白，
                // 直接作为徽标外框高度即可与主评徽标保持一致，且不会撑破 13pt 楼中楼单行行盒。
                let boxHeight = environment.aligned(max(measured.height, CJKTextMetrics.metrics(for: face).lineHeight))
                let boxWidth = environment.aligned(measured.width) + 10
                pendingBadge = (text.length, CGSize(width: boxWidth, height: boxHeight), title, face)
                // 占位附件仅声明横向宽度与大写字高（`y: 0`），使该行基线与多行行距完全等同于普通文本，
                // 真实徽标框在排版后直接围绕该位置基线上方的光学中心定位。
                attachment(CGSize(width: boxWidth, height: font.capHeight), baseline: 0)
                spoken += title
            }
            append("：", font: font, color: ink)
        }
        func appendMessage(_ value: String) {
            let detected = CommentLinks.links(in: value, metadata: key.links, includesTimes: key.includesTimes)
            if detected.isEmpty {
                append(value, font: font, color: ink)
                return
            }
            let source = value as NSString
            var cursor = 0
            for link in detected {
                if link.range.location > cursor {
                    append(source.substring(with: NSRange(location: cursor, length: link.range.location - cursor)),
                           font: font, color: ink)
                }
                append(link.title, font: font, color: linkColor, link: link.url)
                cursor = NSMaxRange(link.range)
            }
            if cursor < source.length {
                append(source.substring(from: cursor), font: font, color: ink)
            }
        }
        for segment in CommentEmoteSegments.prepared(message: key.message, emotes: key.emotes) {
            switch segment {
            case .text(let value): appendMessage(value)
            case .emote(let literal, let emote):
                guard let url = emote.secureURL else { appendMessage(literal); continue }
                let size = CommentEmoteText.renderSize(for: emote, font: font, scale: environment.scale)
                let variant = Emote(url: url, size: size)
                pendingEmotes.append((text.length, variant))
                let baseline = CommentEmoteText.baseline(for: emote, height: size.points.height, font: font)
                attachments.append((variant, attachment(size.points, baseline: baseline)))
                spoken += literal
            }
        }
        // 纯表情 / 纯拉丁字母的行不会触发苹方回退，行盒会比带汉字的行矮一截。
        // 给整段一个最小行高，保证正文、楼中楼和纯表情评论的行距一致。
        if text.length > 0 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = CJKTextMetrics.metrics(for: font).lineHeight
            text.addAttribute(.paragraphStyle, value: paragraph,
                              range: NSRange(location: 0, length: text.length))
        }
        // UIKit text objects are created and laid out together on the worker.
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: key.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        let glyphs: NSRange
        if key.prefix == nil {
            container.maximumNumberOfLines = CommentLayout.collapsedMessageLines + 1
            let probe = manager.glyphRange(for: container)
            var lines = manager.extraLineFragmentTextContainer == nil ? 0 : 1
            manager.enumerateLineFragments(forGlyphRange: probe) { _, _, _, _, _ in lines += 1 }
            canExpand = lines > CommentLayout.collapsedMessageLines
            if canExpand {
                container.maximumNumberOfLines = key.expanded ? 0 : CommentLayout.collapsedMessageLines
                container.lineBreakMode = key.expanded ? .byWordWrapping : .byTruncatingTail
                glyphs = manager.glyphRange(for: container)
            } else {
                glyphs = probe
            }
        } else {
            canExpand = false
            container.maximumNumberOfLines = CommentLayout.previewReplyMaxLines
            container.lineBreakMode = .byTruncatingTail
            glyphs = manager.glyphRange(for: container)
        }
        let used = manager.usedRect(for: container)
        let extra = manager.extraLineFragmentUsedRect
        let opticalCenter = CJKTextMetrics.metrics(for: font).opticalCenter
        spokenText = spoken
        func visibleGlyphs(_ characters: NSRange) -> NSRange {
            NSIntersectionRange(glyphs, manager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil))
        }
        func frames(_ characters: NSRange) -> [CGRect] {
            let range = visibleGlyphs(characters)
            guard range.length > 0 else { return [] }
            var rects: [CGRect] = []
            manager.enumerateLineFragments(forGlyphRange: range) { _, _, _, line, _ in
                var part = NSIntersectionRange(line, range)
                let truncated = manager.truncatedGlyphRange(inLineFragmentForGlyphAt: line.location)
                if truncated.location != NSNotFound {
                    part.length = max(0, min(NSMaxRange(part), truncated.location) - part.location)
                }
                guard part.length > 0 else { return }
                manager.enumerateEnclosingRects(forGlyphRange: part,
                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                    if rect.width > 0 { rects.append(rect) }
                }
            }
            return rects
        }
        func attachmentFrame(at index: Int) -> CGRect? {
            let characters = NSRange(location: index, length: 1)
            let range = visibleGlyphs(characters)
            guard range.length > 0,
                  let attachment = text.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment else { return nil }
            let glyph = range.location
            let truncated = manager.truncatedGlyphRange(inLineFragmentForGlyphAt: glyph)
            guard truncated.location == NSNotFound || !NSLocationInRange(glyph, truncated) else { return nil }
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let location = manager.location(forGlyphAt: glyph)
            let bounds = attachment.bounds
            // UIKit TextKit 1 中带图附件的 `location.y` 已位于附件底边（即基线减去 `bounds.minY`），
            // 顶边只需减去 `bounds.height`；若再减 `bounds.maxY` 会把负向 `bounds.minY` 重复扣两次导致徽标下沉。
            return CGRect(x: line.minX + location.x + bounds.minX,
                          y: line.minY + location.y - bounds.height, width: bounds.width, height: bounds.height)
        }
        let placements = pendingEmotes.compactMap { index, emote in
            attachmentFrame(at: index).map { frame in
                let glyph = manager.glyphIndexForCharacter(at: index)
                let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                return Placement(emote: emote, frame: CGRect(x: frame.minX.rounded(.down), y: line.minY,
                    width: frame.width.rounded(.up) + 1, height: line.height).union(frame))
            }
        }
        emoteAttachments = attachments
        emotes = placements
        var framesByURL: [URL: [Emote: [CGRect]]] = [:]
        for placement in placements {
            framesByURL[placement.emote.url, default: [:]][placement.emote, default: []].append(placement.frame)
        }
        emoteFramesByURL = framesByURL
        links = pendingLinks.compactMap { range, url, title in
            let rects = frames(range)
            return rects.isEmpty ? nil : Link(url: url, title: title, frames: rects)
        }
        badge = pendingBadge.flatMap { pending in
            let characters = NSRange(location: pending.index, length: 1)
            let range = visibleGlyphs(characters)
            guard range.length > 0 else { return nil }
            let glyph = range.location
            let truncated = manager.truncatedGlyphRange(inLineFragmentForGlyphAt: glyph)
            guard truncated.location == NSNotFound || !NSLocationInRange(glyph, truncated) else { return nil }
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let location = manager.location(forGlyphAt: glyph)
            let centerY = line.minY + location.y - opticalCenter
            let frame = CGRect(x: line.minX + location.x,
                               y: centerY - pending.size.height / 2,
                               width: pending.size.width,
                               height: pending.size.height)
            return (frame, pending.title, pending.font)
        }
        height = environment.aligned(max(font.lineHeight, used.maxY, extra.maxY, badge?.frame.maxY ?? 0))
        cacheCost = text.length * 80 + 512 + placements.count * MemoryLayout<CGRect>.stride
        self.storage = storage
        self.manager = manager
        self.container = container
        self.glyphs = glyphs
    }

    @MainActor func draw(theme: UIColor, images: [Emote: UIImage], in dirtyRect: CGRect) {
        lock.withLock {
            let intersecting = manager.glyphRange(forBoundingRect: dirtyRect, in: container)
            let visible = NSIntersectionRange(glyphs, intersecting)
            if visible.length > 0 {
                let uiStyle: UIUserInterfaceStyle = key.scheme == .dark ? .dark : .light
                for (emote, attachment) in emoteAttachments {
                    attachment.image = images[emote] ?? CommentEmoteText.placeholder(size: emote.size, style: uiStyle)
                }
                manager.drawGlyphs(forGlyphRange: visible, at: .zero)
                for (_, attachment) in emoteAttachments { attachment.image = Self.emptyAttachmentImage }
            }
        }
        if let (frame, title, font) = badge, dirtyRect.intersects(frame) {
            theme.withAlphaComponent(0.78).setStroke()
            let border = UIBezierPath(roundedRect: frame.insetBy(dx: 0.35, dy: 0.35), cornerRadius: 4)
            border.lineWidth = 0.7
            border.stroke()
            // `NSString.draw(at:)` 以主字体的 `ascender` 定位基线；反推顶边使字面光学中心严格落在框中心。
            let opticalCenterOffset = font.ascender - CJKTextMetrics.metrics(for: font).opticalCenter
            let textTop = frame.midY - opticalCenterOffset
            (title as NSString).draw(at: CGPoint(x: frame.minX + 5, y: textTop),
                                     withAttributes: [.font: font, .foregroundColor: theme])
        }
    }

}

struct CommentRowGeometry: Sendable {
    struct TextFrame: Sendable {
        let frame: CGRect
        let text: CommentTextLayout
    }
    struct Label: Sendable {
        enum Alignment: Sendable {
            case leading
            case center
            case trailing
        }

        let frame: CGRect
        let title: String
        let font: UIFont
        var symbol: String? = nil
        var textWidth: CGFloat
        var trailingSymbol = false
        var alignment: Alignment = .leading

        var symbolSide: CGFloat { symbol == nil ? 0 : font.pointSize * (trailingSymbol ? 0.78 : 1) }
        var symbolSpacing: CGFloat { symbol == nil ? 0 : (trailingSymbol ? 2 : 4) }
        var contentWidth: CGFloat { textWidth + symbolSide + symbolSpacing }
    }
    struct Picture: Sendable {
        let frame: CGRect
        let pixelSize: ImagePixelSize?
    }

    let avatar: CGRect
    let name: Label
    let badge: Label?
    let pin: Label?
    let message: TextFrame
    let expansion: Label?
    let pictures: [Picture]
    let interactions: [Label]
    let metadata: Label
    let like: Label
    let reply: Label?
    let replyBlock: CGRect?
    let previews: [TextFrame]
    let allReplies: Label?
    let totalHeight: CGFloat
    let environment: CommentGeometryEnvironment
    let resources: CommentResources

    private struct Key: Hashable, Sendable {
        let comment: Comment
        let uploader: Bool
        let pinned: Bool
        let expanded: Bool
        let liked: Bool
        let likes: Int
        let count: Int
        let allReplies: Bool
        let previews: [Preview]

        struct Preview: Hashable, Sendable {
            let comment: Comment
            let uploader: Bool
        }

        init(_ row: CommentRowModel) {
            comment = row.comment
            uploader = row.isUploader
            pinned = row.isPinned
            expanded = row.isExpanded
            liked = row.isLiked
            likes = row.likeCount
            count = row.showsReplies ? row.replyCount : 0
            allReplies = row.showsAllReplies
            previews = row.showsReplies
                ? row.previewReplies.prefix(CommentLayout.previewReplyLimit).map { Preview(comment: $0.comment, uploader: $0.isUploader) }
                : []
        }
    }

    private struct CacheKey: Hashable, Sendable {
        let content: Key
        let environment: CommentGeometryEnvironment
    }

    private static let cache = ImageMemoryCache<CacheKey, CommentRowGeometry>(maximumBytes: 24 * 1024 * 1024, maximumEntries: 2048)
    private struct MetadataKey: Hashable, Sendable {
        let timestamp: Int
        let location: String?
    }
    private static let metadataCache = ImageMemoryCache<MetadataKey, String>(maximumBytes: 256 * 1024, maximumEntries: 1024)

    static func prepared(_ row: CommentRowModel, environment: CommentGeometryEnvironment,
                         reusing previous: Self? = nil) -> Self {
        let key = CacheKey(content: Key(row), environment: environment)
        if let cached = cache.value(for: key) { return cached }
        let result = Self(key.content, environment: environment, reusing: previous)
        let cost = result.message.text.cacheCost + result.previews.reduce(0) { $0 + $1.text.cacheCost } + 1600
        cache.insert(result, for: key, cost: cost)
        return result
    }

    static func cached(_ row: CommentRowModel, environment: CommentGeometryEnvironment) -> Self? {
        cache.value(for: CacheKey(content: Key(row), environment: environment))
    }

    @concurrent static func prepare(_ rows: [CommentRowModel], environment: CommentGeometryEnvironment) async throws -> [Self] {
        try rows.map { row in
            try Task.checkCancellation()
            return prepared(row, environment: environment)
        }
    }

    private init(_ model: Key, environment e: CommentGeometryEnvironment, reusing previous: Self?) {
        environment = e
        let comment = model.comment
        let inset = CommentLayout.pageHorizontalInset
        let x = inset + CommentLayout.avatarSize + CommentLayout.avatarTextSpacing
        let width = max(1, e.width - inset - x)
        let top = CommentLayout.rowVerticalPadding
        var y = top
        avatar = CGRect(x: inset, y: top, width: CommentLayout.avatarSize, height: CommentLayout.avatarSize)
        func label(_ title: String, font: UIFont, x: CGFloat, y: CGFloat, width: CGFloat? = nil,
                   symbol: String? = nil, horizontal: CGFloat = 0, vertical: CGFloat = 0) -> Label {
            let measured = e.aligned((title as NSString).size(withAttributes: [.font: font]).width)
            // 与 `Label.symbolSide + symbolSpacing` 保持一致，避免测量和排布差 2pt。
            let icon: CGFloat = symbol == nil ? 0 : font.pointSize + 4
            let lineHeight = max(font.lineHeight, CJKTextMetrics.metrics(for: font).lineHeight)
            return Label(frame: CGRect(x: x, y: y, width: width ?? measured + icon + horizontal * 2,
                                       height: e.aligned(lineHeight) + vertical * 2),
                         title: title, font: font, symbol: symbol, textWidth: measured)
        }
        let nameFont = e.font(.footnote, weight: .medium)
        let badgeLabel: Label? = model.uploader ? label(String(localized: "UP 主"), font: e.font(.caption2, weight: .semibold),
                                                        x: 0, y: y, horizontal: 5, vertical: 0) : nil
        let availableName = max(1, width - (badgeLabel.map { $0.frame.width + 6 } ?? 0))
        let nameLabel = label(comment.member.uname, font: nameFont, x: x, y: y)
        name = Label(frame: CGRect(x: x, y: y,
                                  width: min(availableName, nameLabel.frame.width), height: nameLabel.frame.height),
                     title: nameLabel.title, font: nameFont, textWidth: nameLabel.textWidth)
        if let badgeLabel {
            // 昵称和徽标各自是完整的一行盒，按垂直中心对齐即可；
            // 按 `ascender` 硬拉基线会让小号徽标整体下坠。
            badge = Label(frame: CGRect(x: name.frame.maxX + 6,
                                        y: y + (name.frame.height - badgeLabel.frame.height) / 2,
                                        width: badgeLabel.frame.width, height: badgeLabel.frame.height),
                          title: badgeLabel.title, font: badgeLabel.font, textWidth: badgeLabel.textWidth)
        } else {
            badge = nil
        }
        y = max(name.frame.maxY, badge?.frame.maxY ?? 0) + CommentLayout.nameMessageSpacing
        if model.pinned {
            let pinLabel = label(String(localized: "置顶"), font: e.font(.caption2, weight: .medium),
                                 x: x, y: y, symbol: "pin.fill")
            pin = pinLabel
            y = pinLabel.frame.maxY + CommentLayout.nameMessageSpacing
        } else { pin = nil }
        let body = CommentTextLayout.prepared(comment: comment, width: width, environment: e, prefix: false,
                                              expanded: model.expanded, reusing: previous?.message.text)
        message = TextFrame(frame: CGRect(x: x, y: y, width: width, height: body.height), text: body)
        y = message.frame.maxY
        if body.canExpand {
            let button = label(model.expanded ? String(localized: "收起") : String(localized: "展开"),
                               font: e.font(.caption, weight: .medium), x: x, y: y)
            // 布局盒保持真实行高以紧贴截断正文，44×44 触控热区由按钮自身 `point(inside:)` 扩展。
            let frame = CGRect(x: x, y: y + 4,
                               width: max(44, button.frame.width), height: button.frame.height)
            expansion = Label(frame: frame, title: button.title, font: button.font, textWidth: button.textWidth)
            y = frame.maxY + 2
        } else { expansion = nil }
        let imageCount = comment.pictures.count
        let gridWidth = max(1, width - inset)
        let columns = imageCount == 1 ? 1 : (imageCount == 2 || imageCount == 4 ? 2 : 3)
        let side = max(1, floor((gridWidth - CGFloat(columns - 1) * 4) / CGFloat(columns) * e.scale) / e.scale)
        let pictureTop = y + CommentLayout.textVerticalSpacing
        pictures = comment.pictures.prefix(9).enumerated().map { index, picture in
            let frame = CGRect(x: x + CGFloat(index % columns) * (side + 4),
                               y: pictureTop + CGFloat(index / columns) * (side + 4), width: side,
                               height: imageCount == 1 ? e.aligned(side / picture.displayAspectRatio) : side)
            return Picture(frame: frame, pixelSize: ImagePixelSize(points: frame.size, scale: e.scale))
        }
        if let last = pictures.last { y = last.frame.maxY }

        let actions: [(String, String)] = [
            comment.upAction?.like == true ? (String(localized: "UP 主觉得很赞"), AppCustomIcon.likeOutline.rawValue) : nil,
            comment.upAction?.reply == true ? (String(localized: "UP 主回复过"), AppSymbol.comment) : nil
        ].compactMap { $0 }
        var interactionLabels: [Label] = []
        if !actions.isEmpty {
            let font = e.font(.caption2)
            let stacked = e.size.isAccessibilitySize
            y += 6
            var nextX = x
            for (title, symbol) in actions {
                let item = label(title, font: font, x: nextX, y: y, symbol: symbol)
                interactionLabels.append(item)
                if stacked { y = item.frame.maxY + 4 }
                else { nextX = item.frame.maxX + 8 }
            }
            y = interactionLabels.last?.frame.maxY ?? y
        }
        interactions = interactionLabels

        y += CommentLayout.actionRowGap
        let metaFont = e.font(.caption)
        let metadataKey = MetadataKey(timestamp: comment.ctime, location: comment.replyControl?.location)
        let metadataText: String
        if let cached = Self.metadataCache.value(for: metadataKey) { metadataText = cached }
        else {
            metadataText = [comment.relativeTime, comment.location].compactMap { $0 }.joined(separator: " · ")
            Self.metadataCache.insert(metadataText, for: metadataKey, cost: metadataText.utf8.count + 96)
        }
        let likeLabel = label(model.likes > 0 ? model.likes.biliCountText : String(localized: "赞"),
            font: metaFont, x: 0, y: y,
            symbol: model.liked ? AppCustomIcon.like.rawValue : AppCustomIcon.likeOutline.rawValue)
        let replyLabel = label(String(localized: "回复"), font: metaFont, x: 0, y: y,
                               symbol: AppSymbol.comment)
        let metaLineHeight = e.aligned(max(metaFont.lineHeight, CJKTextMetrics.metrics(for: metaFont).lineHeight))
        let controlsHeight = e.aligned(max(24, metaLineHeight, likeLabel.frame.height, replyLabel.frame.height))
        let trailingEdge = x + width
        let likeContentWidth = e.aligned(likeLabel.contentWidth)
        let likeWidth = max(44, likeContentWidth)
        let replyContentWidth = e.aligned(replyLabel.contentWidth)
        let replyWidth = e.allowsReply ? max(44, replyContentWidth) : 0
        let actionGap: CGFloat = 16

        let replyFrame: CGRect?
        let likeFrame: CGRect
        if e.allowsReply {
            let rFrame = CGRect(x: trailingEdge - replyWidth, y: y, width: replyWidth, height: controlsHeight)
            replyFrame = rFrame
            let replyVisualMinX = trailingEdge - replyContentWidth
            let likeMaxX = min(rFrame.minX - 4, replyVisualMinX - actionGap)
            likeFrame = CGRect(x: likeMaxX - likeWidth, y: y, width: likeWidth, height: controlsHeight)
        } else {
            replyFrame = nil
            likeFrame = CGRect(x: trailingEdge - likeWidth, y: y, width: likeWidth, height: controlsHeight)
        }

        let measuredMeta = e.aligned((metadataText as NSString).size(withAttributes: [.font: metaFont]).width)
        let metaWidth = min(max(0, likeFrame.minX - x - 8), measuredMeta)
        metadata = Label(
            frame: CGRect(x: x, y: y, width: metaWidth, height: controlsHeight),
            title: metadataText, font: metaFont, symbol: nil, textWidth: measuredMeta
        )
        like = Label(frame: likeFrame, title: likeLabel.title, font: likeLabel.font,
                     symbol: likeLabel.symbol, textWidth: likeLabel.textWidth, alignment: .trailing)
        reply = replyFrame.map {
            Label(frame: $0, title: replyLabel.title, font: replyLabel.font,
                  symbol: replyLabel.symbol, textWidth: replyLabel.textWidth, alignment: .trailing)
        }
        y += controlsHeight

        if model.count > 0 {
            let start = y + CommentLayout.replyBlockGap
            let innerX = x + CommentLayout.replyHorizontalPadding
            let innerWidth = max(1, width - 2 * CommentLayout.replyHorizontalPadding)
            y = start + CommentLayout.replyVerticalPadding
            var entries: [TextFrame] = []
            for (index, preview) in model.previews.enumerated() {
                let oldText = previous.flatMap { $0.previews.indices.contains(index) ? $0.previews[index].text : nil }
                let text = CommentTextLayout.prepared(comment: preview.comment, width: innerWidth, environment: e,
                                                      prefix: true, uploader: preview.uploader, reusing: oldText)
                let frame = CGRect(x: innerX, y: y, width: innerWidth, height: text.height)
                entries.append(TextFrame(frame: frame, text: text))
                y = frame.maxY + CommentLayout.replySpacing
            }
            previews = entries
            if model.allReplies {
                let title = String(localized: "查看全部 \(model.count) 条回复")
                let font = e.font(.footnote, weight: .medium)
                var action = label(title, font: font, x: innerX, y: y, symbol: "chevron.right")
                action.trailingSymbol = true
                let actionWidth = min(innerWidth, max(44, e.aligned(action.contentWidth)))
                // 使用真实文字行高保证灰框上下内边距对称，44pt 垂直热区由按钮自身扩展。
                let frame = CGRect(x: innerX, y: y, width: actionWidth, height: action.frame.height)
                allReplies = Label(frame: frame, title: title, font: font, symbol: action.symbol,
                                   textWidth: action.textWidth, trailingSymbol: true)
                y = frame.maxY
            } else {
                allReplies = nil
                if !entries.isEmpty { y -= CommentLayout.replySpacing }
            }
            y += CommentLayout.replyVerticalPadding
            replyBlock = CGRect(x: x, y: start, width: width, height: y - start)
        } else {
            replyBlock = nil
            previews = []
            allReplies = nil
        }
        totalHeight = max(y, avatar.maxY) + CommentLayout.rowVerticalPadding
        resources = CommentResources(comment: comment, avatarSize: avatar.size, pictures: pictures,
                                     message: body, previews: previews, scale: e.scale)
    }
}

extension EnvironmentValues {
    @MainActor func commentGeometry(width: CGFloat) -> CommentGeometryEnvironment {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let resolvedTheme: Color = if UIColor(appThemeColor).resolvedColor(with: traits)
            .getRed(&r, green: &g, blue: &b, alpha: &a) {
            Color(.sRGB, red: Double(r), green: Double(g), blue: Double(b), opacity: Double(a))
        } else {
            appThemeColor
        }
        return CommentGeometryEnvironment(width: width, size: dynamicTypeSize, scale: max(1, displayScale),
            bold: legibilityWeight == .bold, scheme: colorScheme, theme: resolvedTheme,
            includesTimes: commentTimeJump != nil, allowsReply: replyToComment != nil)
    }
}
