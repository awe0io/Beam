import Foundation

/// 把恢复密码存成文件时的文件名和内容。
///
/// 文件名带账号和生成时间（“Beam 聊天恢复密码 alice 2026-12-14 1530.txt”）：系统默认的“text.txt”
/// 会和别的文件重名，也看不出是哪个账号、哪一次的（重置过就有新旧两份）。文件名里不用冒号（“文件”App 不认）。
public enum RecoveryKeyFile {
    public static func fileName(localpart: String, date: Date, timeZone: TimeZone = .current) -> String {
        "Beam 聊天恢复密码 \(safe(localpart)) \(stamp(date, timeZone: timeZone, format: "yyyy-MM-dd HHmm")).txt"
    }

    public static func contents(key: String, userID: String, date: Date, timeZone: TimeZone = .current) -> String {
        """
        Beam 聊天恢复密码

        账号：\(userID)
        生成时间：\(stamp(date, timeZone: timeZone, format: "yyyy-MM-dd HH:mm"))

        \(key)

        换手机、重装或退出后重新登录时，在 Beam 里输入这串字符就能找回以前的消息。它不是登录密码。
        Beam 和服务器都不保存它。忘了的话，在还登录着的设备上换一个新的；设备都退出了又忘了它，以前的加密消息就找不回了。以后再生成新的，这份就作废了。

        """
    }

    private static func stamp(_ date: Date, timeZone: TimeZone, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    /// 文件名里不能有的字符换成“-”。
    private static func safe(_ text: String) -> String {
        String(text.map { "/\\:?*\"<>|".contains($0) ? "-" : $0 })
    }
}
