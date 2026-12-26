import Foundation

/// 文件大小的写法，文件卡片和“照片和文件”页用。
///
/// 和 Finder、“文件” App 一样按 1000 进位，结果与语言设置无关（不用
/// `ByteCountFormatter`，它的输出随系统语言变，没法测）：
///
///     FileSize.string(bytes: 999)           // "999 B"
///     FileSize.string(bytes: 1_234)         // "1.2 KB"
///     FileSize.string(bytes: 48_000_000)    // "48 MB"
///     FileSize.string(bytes: 3_210_000_000) // "3.2 GB"
///
/// 不到 1000 字节写整数；往上保留一位小数，末尾的 `.0` 去掉。小数点跟地区设置走
/// （德国、法国等写“1,2 MB”，第二轮审查），测试里显式传 `locale`。界面上配 `.monospacedDigit()`。
public enum FileSize {
    private static let units = ["KB", "MB", "GB", "TB", "PB"]

    public static func string(bytes: Int64, locale: Locale = .autoupdatingCurrent) -> String {
        let bytes = max(bytes, 0)
        if bytes < 1000 { return "\(bytes) B" }

        var value = Double(bytes) / 1000
        var unit = 0
        // 四舍五入到一位小数之后再看要不要进位，免得出现 "1000 KB"。
        while unit < units.count - 1, (value * 10).rounded() / 10 >= 1000 {
            value /= 1000
            unit += 1
        }
        let tenths = Int64((value * 10).rounded())
        let whole = tenths / 10
        let fraction = tenths % 10
        let point = locale.decimalSeparator ?? "."
        let number = fraction == 0 ? "\(whole)" : "\(whole)\(point)\(fraction)"
        return "\(number) \(units[unit])"
    }
}
