import Foundation

/// 按日期分组时的组标题（界面规范硬规则 7）：今天、昨天、明天直接写字，
/// 其他日期写月日和星期，例如“12月9日 周三”；不是今年的前面加年份，例如“2025年12月9日 周二”（#118）。
///
/// 结果与语言设置无关，只按传进来的日历和时区算“哪一天”。
public enum RelativeDay {
    private static let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    public static func title(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        if let offset = calendar.dateComponents([.day], from: today, to: day).day {
            switch offset {
            case 0: return "今天"
            case -1: return "昨天"
            case 1: return "明天"
            default: break
            }
        }
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        let month = parts.month ?? 1
        let dayOfMonth = parts.day ?? 1
        let weekday = weekdays[((parts.weekday ?? 1) - 1 + 7) % 7]
        let thisYear = calendar.component(.year, from: now)
        let year = parts.year.flatMap { $0 == thisYear ? nil : "\($0)年" } ?? ""
        return "\(year)\(month)月\(dayOfMonth)日 \(weekday)"
    }
}
