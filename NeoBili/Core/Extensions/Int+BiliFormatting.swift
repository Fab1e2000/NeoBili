import NeoBiliCore
import NeoBiliDomain
import Foundation

extension Int {
    /// 播放量、点赞数这类大数字的简写：中文界面 1.2万、3.4亿，英文界面 12.3K、1.2M、3.4B。
    /// 纯整数四舍五入拼接，避免滚动期高频触发 Foundation `String(format:)` 桥接开销。
    var biliCountText: String {
        if AppLanguage.isEnglish {
            if self >= 1_000_000_000 { return Self.formatOneDecimal(self, unit: 100_000_000, suffix: "B") }
            if self >= 1_000_000 { return Self.formatOneDecimal(self, unit: 100_000, suffix: "M") }
            if self >= 10_000 { return Self.formatOneDecimal(self, unit: 100, suffix: "K") }
            return String(self)
        }
        if self >= 100_000_000 {
            return Self.formatOneDecimal(self, unit: 10_000_000, suffix: "亿")
        }
        if self >= 10_000 {
            return Self.formatOneDecimal(self, unit: 1_000, suffix: "万")
        }
        return String(self)
    }

    @inline(__always)
    private static func formatOneDecimal(_ value: Int, unit: Int, suffix: String) -> String {
        let tenths = (value + unit / 2) / unit
        return "\(tenths / 10).\(tenths % 10)\(suffix)"
    }

    /// 稿件发布时间（秒级时间戳）的相对写法：刚刚、23分钟前、3小时前、昨天、
    /// 9月4日。关注页的卡片用它，和 B 站客户端动态流的时间行一致。
    var biliRelativeTimeText: String {
        let nowTimestamp = Date().timeIntervalSince1970
        let elapsed = nowTimestamp - TimeInterval(self)
        if elapsed < 60 { return Self.justNowText }
        if elapsed < 3600 { return String(localized: "\(Int(elapsed / 60))分钟前") }
        if elapsed < 86_400 { return String(localized: "\(Int(elapsed / 3600))小时前") }

        let timestamp = TimeInterval(self)
        let bounds = BiliDateFormatting.dayAndYearBounds(around: nowTimestamp)
        if timestamp >= bounds.yesterdayStart && timestamp < bounds.todayStart {
            return Self.yesterdayText
        }
        let isThisYear = timestamp >= bounds.yearStart && timestamp < bounds.nextYearStart
        return BiliDateFormatting.string(from: Date(timeIntervalSince1970: timestamp),
                                         template: isThisYear ? "MMMd" : "yMMMd",
                                         locale: AppLanguage.locale)
    }

    /// 稿件发布日期（秒级时间戳）：今年的只写月日（9月4日 / Sep 4），往年的带上年份；不写时分。
    var biliPubdateText: String {
        let timestamp = TimeInterval(self)
        let bounds = BiliDateFormatting.dayAndYearBounds(around: Date().timeIntervalSince1970)
        let isThisYear = timestamp >= bounds.yearStart && timestamp < bounds.nextYearStart
        return BiliDateFormatting.string(from: Date(timeIntervalSince1970: timestamp),
                                         template: isThisYear ? "MMMd" : "yMMMd",
                                         locale: AppLanguage.locale)
    }

    private static let justNowText = String(localized: "刚刚")
    private static let yesterdayText = String(localized: "昨天")
}
