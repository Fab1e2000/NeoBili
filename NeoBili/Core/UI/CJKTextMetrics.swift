import CoreText
import Synchronization
import UIKit

/// 中文回退字体的真实排版度量。
///
/// `UIFont.systemFont` 报告的是 SF Pro 的 `ascender` / `descender` / `lineHeight`，
/// 但渲染汉字时 CoreText 会回退到苹方，行盒按苹方的 `1.4 × pointSize` 计算。
/// 自绘文本、行内附件和 UILabel 的框高如果直接采用 SF Pro 的度量，汉字就会贴底、
/// 被裁切，或者与图标错位。这里统一取当前字体在渲染「国」时真正使用的字体度量：
///
/// - `lineHeight`：苹方 / 思源宋体的真实行盒高度（15pt 苹方为 21pt）；
/// - `opticalCenter`：基线上方的字面光学中心，取主字体的 `capHeight / 2`。
///   它与汉字字面框中心基本重合，同时也能和同一行的拉丁字母对齐。
enum CJKTextMetrics {
    struct Metrics: Sendable {
        /// 真实 CJK 行盒高度。
        let lineHeight: CGFloat
        /// 基线上方的行盒顶部距离。
        let ascent: CGFloat
        /// 基线下方到行盒底部的距离（正数）。
        let descent: CGFloat
        /// 基线上方的字面光学中心。
        let opticalCenter: CGFloat
    }

    private struct Key: Hashable, Sendable {
        let fontName: String
        let pointSize: CGFloat
        let capHeight: CGFloat
    }

    private static let cache = Mutex<[Key: Metrics]>([:])

    static func metrics(for font: UIFont) -> Metrics {
        let key = Key(fontName: font.fontName, pointSize: font.pointSize, capHeight: font.capHeight)
        return cache.withLock { cache in
            if let cached = cache[key] { return cached }
            let resolved = resolve(font)
            if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
            cache[key] = resolved
            return resolved
        }
    }

    /// 当前字体渲染汉字时实际使用的字体。内置思源宋体本身覆盖汉字；
    /// 系统字体则回退到苹方。`CTFontCreateForString` 返回的回退字体沿用了
    /// SF Pro 的上下行距，不能直接拿来做行盒，需要按字体家族重新取一次。
    private static func resolve(_ font: UIFont) -> Metrics {
        let cjk = cjkFont(for: font)
        let ascent = cjk.ascender
        let descent = -cjk.descender
        return Metrics(
            lineHeight: ascent + descent + max(0, cjk.leading),
            ascent: ascent,
            descent: descent,
            // 主字体的 capHeight 不会因回退被改写，和汉字字面中心也只差 0.2pt 左右。
            opticalCenter: font.capHeight / 2
        )
    }

    private static func cjkFont(for font: UIFont) -> UIFont {
        if font.fontName.contains("PingFang") || font.fontName.contains("SourceHan") {
            return font
        }
        let ctFont = font as CTFont
        let fallback = CTFontCreateForString(ctFont, "国" as CFString, CFRange(location: 0, length: 1))
        let fallbackName = CTFontCopyPostScriptName(fallback) as String
        if fallbackName == font.fontName { return font }
        let family = CTFontCopyFamilyName(fallback) as String
        if family.localizedCaseInsensitiveContains("PingFang"),
           let pingFang = UIFont(name: "PingFangSC-Regular", size: font.pointSize) {
            return pingFang
        }
        // 回退字体是公开字体时按家族/字体名再取一次；`.PingFang...` 这类私有
        // 名字重新创建会得到别的字体，所以只在名字不是私有名字时尝试。
        if !fallbackName.hasPrefix("."), let resolved = UIFont(name: fallbackName, size: font.pointSize) {
            return resolved
        }
        if let resolved = UIFont(name: family, size: font.pointSize) {
            return resolved
        }
        return font
    }
}
