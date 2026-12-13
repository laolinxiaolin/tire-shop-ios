import Foundation

/// The shop's configured calendar is the source of truth for every operator,
/// regardless of the iPhone's own time zone.
enum ShopClock {
    static let defaultTimeZoneIdentifier = "America/Los_Angeles"

    private static let storageKey = "tireShop.shopTimeZone"

    static var timeZone: TimeZone {
        resolveTimeZone(UserDefaults.standard.string(forKey: storageKey))
    }

    static var calendar: Calendar {
        calendar(in: timeZone)
    }

    static func resolveTimeZone(_ identifier: String?) -> TimeZone {
        if let identifier, let timeZone = TimeZone(identifier: identifier) {
            return timeZone
        }
        return TimeZone(identifier: defaultTimeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)!
    }

    static func persist(_ identifier: String) {
        guard TimeZone(identifier: identifier) != nil else { return }
        UserDefaults.standard.set(identifier, forKey: storageKey)
    }

    static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = timeZone
        return calendar
    }

    // Never retune a shared formatter. A shop time-zone change selects a
    // different formatter, including while another scene is reading a date.
    private static let dayFormatters: NSCache<NSString, DateFormatter> = {
        let cache = NSCache<NSString, DateFormatter>()
        cache.countLimit = 8
        return cache
    }()

    private static func dayFormatter(in timeZone: TimeZone) -> DateFormatter {
        let key = timeZone.identifier as NSString
        if let cached = dayFormatters.object(forKey: key) { return cached }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar(in: timeZone)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        dayFormatters.setObject(formatter, forKey: key)
        return formatter
    }

    static func dayString(from date: Date, in timeZone: TimeZone? = nil) -> String {
        dayFormatter(in: timeZone ?? self.timeZone).string(from: date)
    }

    static func date(fromDayString value: String, in timeZone: TimeZone? = nil) -> Date? {
        dayFormatter(in: timeZone ?? self.timeZone).date(from: value)
    }

    static func startOfDay(for date: Date = Date(), in timeZone: TimeZone? = nil) -> Date {
        calendar(in: timeZone ?? self.timeZone).startOfDay(for: date)
    }

    static func monthStart(for date: Date = Date(), in timeZone: TimeZone? = nil) -> Date {
        let calendar = calendar(in: timeZone ?? self.timeZone)
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? calendar.startOfDay(for: date)
    }
}
