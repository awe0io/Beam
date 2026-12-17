import Foundation

/// “已登录的设备”里的一台：服务器 `GET /devices` 返回的。
public struct AccountDevice: Sendable, Equatable, Identifiable {
    /// 设备 ID。
    public var id: String
    /// 登录时起的名字（“Beam iPhone”），用户可以在别的客户端改；没有是 nil。
    public var name: String?
    /// 最后一次用这台设备连服务器的时间；服务器没记是 nil。
    public var lastSeen: Date?
    /// 最后一次连服务器时的 IP 地址（用来发现陌生登录）；服务器没记是 nil。
    public var lastSeenIP: String?

    public init(id: String, name: String? = nil, lastSeen: Date? = nil, lastSeenIP: String? = nil) {
        self.id = id
        self.name = name
        self.lastSeen = lastSeen
        self.lastSeenIP = lastSeenIP
    }

    /// 按设备名字挑一个图标：分得清手机、平板和电脑。
    public var systemImage: String {
        let lower = displayName.lowercased()
        // 认设备名里的字（别的客户端起的名字可能是中文），不是给人看的。
        if lower.contains("iphone") || lower.contains("手机") || lower.contains("android") { // l10n: 不翻
            return "iphone"
        }
        if lower.contains("ipad") || lower.contains("平板") { // l10n: 不翻
            return "ipad"
        }
        if lower.contains("mac") || lower.contains("windows") || lower.contains("desktop")
            || lower.contains("linux") || lower.contains("pc") || lower.contains("电脑") { // l10n: 不翻
            return "laptopcomputer"
        }
        return "laptopcomputer.and.iphone"
    }

    /// 列表第二行：最后活跃时间和最后活跃 IP。
    public func activityText(now: Date = .now, calendar: Calendar = .current, locale: Locale? = nil) -> String {
        let ip = lastSeenIP?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanIP = (ip?.isEmpty == false) ? ip : nil
        switch (lastSeen, cleanIP) {
        case let (date?, ip?):
            return localized("最后活跃 \(Self.lastSeenText(date, now: now, calendar: calendar, locale: locale)) · \(ip)", locale: locale)
        case let (date?, nil):
            return localized("最后活跃 \(Self.lastSeenText(date, now: now, calendar: calendar, locale: locale))", locale: locale)
        case let (nil, ip?):
            return "IP \(ip)"
        case (nil, nil):
            return localized("没有活跃记录", locale: locale)
        }
    }

    /// 列表里显示的名字：没起名的用设备 ID。
    public var displayName: String {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return id }
        return name
    }

    /// 名字分不清的设备：两台都叫“Beam iPhone”（同一台手机重装、扫码登录了两次）时，名字后面带上设备 ID（#39）。
    /// - Returns: 设备 ID → 列表里显示的名字。不重名的就是 `displayName`。
    public static func distinctNames(_ devices: [AccountDevice], locale: Locale? = nil) -> [String: String] {
        let counts = Dictionary(devices.map { ($0.displayName, 1) }, uniquingKeysWith: +)
        return Dictionary(devices.map { device in
            let name = device.displayName
            // 没起名的显示的本来就是 ID，不用再带一遍。
            let ambiguous = (counts[name] ?? 0) > 1 && name != device.id
            return (device.id, ambiguous ? localized("\(name)（\(device.id)）", locale: locale) : name)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// 本机放最前，其余按最后活跃从近到远，没有时间的放最后，再按名字排（列表不乱跳）。
    public static func sorted(_ devices: [AccountDevice], current: String?) -> [AccountDevice] {
        devices.sorted { a, b in
            if (a.id == current) != (b.id == current) { return a.id == current }
            switch (a.lastSeen, b.lastSeen) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
            }
        }
    }

    /// “刚刚”“5 分钟前”“3 小时前”“昨天”“12月9日 周三”。
    public static func lastSeenText(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale? = nil) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return localized("刚刚", locale: locale) }
        if seconds < 3600 { return localized("\(Int(seconds / 60)) 分钟前", locale: locale) }
        if calendar.isDate(date, inSameDayAs: now) { return localized("\(Int(seconds / 3600)) 小时前", locale: locale) }
        return RelativeDay.title(for: date, now: now, calendar: calendar, locale: locale)
    }
}

/// 让别的设备退出时，服务器要再确认一次是本人（交互式认证）。
public enum DeviceRemovalError: Error, Sendable, Equatable {
    /// 输入登录密码确认。
    case needsPassword
    /// 服务器不收密码（比如只开了 OAuth），要到账号管理网页上确认。
    case needsBrowser
}
