import Foundation
import Synchronization

/// Reuse the expensive localized formatter setup across list rows. Lightweight
/// identifier strings form the cache key, avoiding bridged CF hashing per cell.
public enum BiliDateFormatting {
    public struct DayAndYearBounds: Sendable {
        public let yesterdayStart: TimeInterval
        public let todayStart: TimeInterval
        public let tomorrowStart: TimeInterval
        public let yearStart: TimeInterval
        public let nextYearStart: TimeInterval
        let timeZoneSeconds: Int
    }

    private struct Key: Hashable {
        let template: String
        let localeID: String
        let timeZoneID: String
        let calendarID: Calendar.Identifier
    }
    private static let formatters = Mutex<[Key: DateFormatter]>([:])
    private static let cachedBounds = Mutex<DayAndYearBounds?>(nil)

    public static func dayAndYearBounds(around now: TimeInterval) -> DayAndYearBounds {
        let tzSeconds = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: now))
        return cachedBounds.withLock { current in
            if let current, now >= current.todayStart, now < current.tomorrowStart,
               current.timeZoneSeconds == tzSeconds {
                return current
            }
            let calendar = Calendar.current
            let nowDate = Date(timeIntervalSince1970: now)
            let todayStart = calendar.startOfDay(for: nowDate)
            let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
            let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
            let year = calendar.component(.year, from: nowDate)
            let yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? todayStart
            let nextYearStart = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) ?? tomorrowStart
            let bounds = DayAndYearBounds(
                yesterdayStart: yesterdayStart.timeIntervalSince1970,
                todayStart: todayStart.timeIntervalSince1970,
                tomorrowStart: tomorrowStart.timeIntervalSince1970,
                yearStart: yearStart.timeIntervalSince1970,
                nextYearStart: nextYearStart.timeIntervalSince1970,
                timeZoneSeconds: tzSeconds
            )
            current = bounds
            return bounds
        }
    }

    public static func string(
        from date: Date,
        template: String,
        locale: Locale,
        timeZone: TimeZone = .current
    ) -> String {
        let key = Key(template: template, localeID: locale.identifier,
                      timeZoneID: timeZone.identifier, calendarID: Calendar.current.identifier)
        return formatters.withLock { cache in
            if let formatter = cache[key] { return formatter.string(from: date) }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            // Only three templates are used in production. Bound unusual locale
            // and zone combinations without adding a periodic invalidation task.
            if cache.count >= 16 { cache.removeAll(keepingCapacity: true) }
            cache[key] = formatter
            return formatter.string(from: date)
        }
    }
}
