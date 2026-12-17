import Foundation

/// 按日期分组时的组标题（界面规范硬规则 7）：今天、昨天、明天直接写字，
/// 其他日期写月日和星期，例如“12月9日 周三”；不是今年的前面加年份，例如“2025年12月9日 周二”（#118）。
/// 英文界面按系统的日期格式写，例如“Wed, Dec 9”“Tue, Dec 9, 2025”。
///
/// “哪一天”只按传进来的日历和时区算；`locale` 只管写成哪种语言（nil 跟界面语言），测试里显式传。
public enum RelativeDay {
    private static let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"] // l10n: 不翻

    public static func title(for date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale? = nil) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        if let offset = calendar.dateComponents([.day], from: today, to: day).day {
            switch offset {
            case 0: return localized("今天", locale: locale)
            case -1: return localized("昨天", locale: locale)
            case 1: return localized("明天", locale: locale)
            default: break
            }
        }
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        let thisYear = calendar.component(.year, from: now)
        let showYear = parts.year != thisYear
        guard isChinese(locale) else {
            var style = Date.FormatStyle(locale: formattingLocale(locale), calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.abbreviated).month(.abbreviated).day()
            if showYear { style = style.year() }
            return date.formatted(style)
        }
        // 中文照原来的样子手拼（系统的中文格式是“12月9日周三”，中间没有空格）。
        let month = parts.month ?? 1
        let dayOfMonth = parts.day ?? 1
        let weekday = weekdays[((parts.weekday ?? 1) - 1 + 7) % 7]
        let year = showYear ? "\(parts.year ?? 0)年" : "" // l10n: 不翻
        return "\(year)\(month)月\(dayOfMonth)日 \(weekday)" // l10n: 不翻
    }

    /// 聊天列表里不是今天的时间：昨天写“昨天”，更早写“12月9日”（英文“Dec 9”），不带星期；
    /// 不是今年的带年份，“2025年1月5日”（英文“Jan 5, 2025”），不然去年的会被当成今年的（第二轮审查）。
    public static func shortTitle(for date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale? = nil) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        if calendar.dateComponents([.day], from: today, to: day).day == -1 {
            return localized("昨天", locale: locale)
        }
        let showYear = calendar.component(.year, from: date) != calendar.component(.year, from: now)
        guard isChinese(locale) else {
            var style = Date.FormatStyle(locale: formattingLocale(locale), calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day()
            if showYear { style = style.year() }
            return date.formatted(style)
        }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = showYear ? "\(parts.year ?? 0)年" : "" // l10n: 不翻
        return "\(year)\(parts.month ?? 1)月\(parts.day ?? 1)日" // l10n: 不翻
    }
}
