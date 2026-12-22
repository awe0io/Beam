import Foundation

// 设备验证（docs/M2.md §2.1）：同一个账号的两台设备比对 7 个表情，确认没有人在中间冒充。

/// 这台设备有没有被自己的另一台设备（或恢复密码）认证过。
public enum DeviceVerification: Sendable, Equatable {
    /// 还不知道（加密层还在初始化）。
    case unknown
    case verified
    /// 没验证：看不到以前的消息，别的设备也不信任它。
    case unverified
}

/// 好友（另一个账号）的加密身份有没有当面或语音比对过。
public enum PeerVerification: Sendable, Equatable {
    /// 还没比对过（按第一次见到的身份记住）。
    case unverified
    /// 已比对过 7 个表情，确认是本人。
    case verified
    /// 以前验证过，但对方重置了加密身份，需要重新验证。
    case violation
}

/// 另一台设备或好友发来的验证请求。
public struct VerificationRequest: Sendable, Equatable, Identifiable {
    public let flowID: String
    public let senderID: String
    /// 发请求的人的姓名（好友验证时显示）。
    public let senderName: String?
    public let deviceID: String
    /// 对方设备的名字（“Beam Mac”），没有就是 nil。
    public let deviceName: String?
    /// true：自己账号的另一台设备；false：好友发来的身份核对请求。
    public let isOwnDevice: Bool

    public var id: String { flowID }

    public init(
        flowID: String,
        senderID: String,
        senderName: String? = nil,
        deviceID: String,
        deviceName: String?,
        isOwnDevice: Bool = true
    ) {
        self.flowID = flowID
        self.senderID = senderID
        self.senderName = senderName
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.isOwnDevice = isOwnDevice
    }
}

/// 要两边比对的一个表情。
public struct VerificationEmoji: Sendable, Equatable, Hashable {
    public let symbol: String
    /// 界面是中文时用中文名（规范 sas-emoji.json 的 zh_Hans 翻译），否则用规范的英文原名
    /// （和 Element 等别的客户端核对时一字不差）。
    public let name: String

    public init(symbol: String, englishName: String, locale: Locale? = nil) {
        self.symbol = symbol
        name = isChinese(locale) ? Self.chineseNames[englishName] ?? englishName : englishName
    }

    /// matrix-org/matrix-spec `data-definitions/sas-emoji.json` 的 zh_Hans 翻译（Apache-2.0）。
    // l10n: 不翻 开始（规范自带的中文译名，只在中文界面用）
    static let chineseNames: [String: String] = [
        "Dog": "狗",
        "Cat": "猫",
        "Lion": "狮子",
        "Horse": "马",
        "Unicorn": "独角兽",
        "Pig": "猪",
        "Elephant": "大象",
        "Rabbit": "兔子",
        "Panda": "熊猫",
        "Rooster": "公鸡",
        "Penguin": "企鹅",
        "Turtle": "乌龟",
        "Fish": "鱼",
        "Octopus": "章鱼",
        "Butterfly": "蝴蝶",
        "Flower": "花",
        "Tree": "树",
        "Cactus": "仙人掌",
        "Mushroom": "蘑菇",
        "Globe": "地球",
        "Moon": "月亮",
        "Cloud": "云",
        "Fire": "火",
        "Banana": "香蕉",
        "Apple": "苹果",
        "Strawberry": "草莓",
        "Corn": "玉米",
        "Pizza": "披萨",
        "Cake": "蛋糕",
        "Heart": "心",
        "Smiley": "笑脸",
        "Robot": "机器人",
        "Hat": "帽子",
        "Glasses": "眼镜",
        "Spanner": "扳手",
        "Santa": "圣诞老人",
        "Thumbs Up": "赞",
        "Umbrella": "伞",
        "Hourglass": "沙漏",
        "Clock": "时钟",
        "Gift": "礼物",
        "Light Bulb": "灯泡",
        "Book": "书",
        "Pencil": "铅笔",
        "Paperclip": "回形针",
        "Scissors": "剪刀",
        "Lock": "锁",
        "Key": "钥匙",
        "Hammer": "锤子",
        "Telephone": "电话",
        "Flag": "旗帜",
        "Train": "火车",
        "Bicycle": "自行车",
        "Aeroplane": "飞机",
        "Rocket": "火箭",
        "Trophy": "奖杯",
        "Ball": "球",
        "Guitar": "吉他",
        "Trumpet": "喇叭",
        "Bell": "铃铛",
        "Anchor": "锚",
        "Headphones": "耳机",
        "Folder": "文件夹",
        "Pin": "图钉",
    ]
    // l10n: 不翻 结束
}

/// 两边要比对的东西：通常是 7 个表情；对方只支持数字时是三组四位数。
public enum VerificationCodes: Sendable, Equatable {
    case emojis([VerificationEmoji])
    case decimals([UInt16])
}

/// 验证为什么停了。
public enum VerificationCancel: Sendable, Equatable {
    /// 被自己的另一台设备接过去了：静默收起。
    case acceptedElsewhere
    /// 对方太久没回应。
    case timedOut
    /// 两边的表情不一样。
    case mismatch
    /// 我们自己取消的。
    case byUs
    /// 对方取消或别的原因，附 SDK 给的说明。
    case other(String)

    /// 取消码（`m.accepted` 等）→ 原因。表情不一致优先：自己点了“不一样”也算这种。
    public init(code: String, reason: String, cancelledByUs: Bool) {
        switch code {
        case "m.mismatched_sas", "m.key_mismatch", "m.mismatched_commitment": self = .mismatch
        case "m.accepted": self = .acceptedElsewhere
        case "m.timeout": self = .timedOut
        default: self = cancelledByUs ? .byUs : .other(reason)
        }
    }
}

/// 验证过程中 SDK 推来的事。
public enum VerificationEvent: Sendable, Equatable {
    /// 自己的另一台设备请求验证（别人发来的用户验证不在这里出现）。
    case request(VerificationRequest)
    /// 我们发起的请求被另一台设备接了，接着自动开始比对。
    case accepted
    /// 开始比对，等着拿表情。
    case started
    case codes(VerificationCodes)
    case finished
    case cancelled(VerificationCancel)
    case failed
}

/// 别人发来的验证请求被拒过以后的冷却（第二轮审查）：同在一个加密群里的陌生人也能一遍遍发请求，
/// 每次都弹全局提示。拒绝过的人在冷却期内再发来，不弹，直接拒掉；冷却从 10 分钟起，每拒一次翻倍，最长一天。
/// 只管别人（`isOwnDevice == false`）：自己另一台设备的请求照常弹。只放内存，重开 App 就清空。
public struct VerificationDeclines: Sendable {
    public static let firstCooldown: TimeInterval = 10 * 60
    public static let maxCooldown: TimeInterval = 24 * 60 * 60

    private var entries: [String: (count: Int, until: Date)] = [:]

    public init() {}

    /// 用户拒绝了这个人的请求。
    public mutating func recordDecline(of senderID: String, now: Date = .now) {
        let count = (entries[senderID]?.count ?? 0) + 1
        let cooldown = min(Self.maxCooldown, Self.firstCooldown * pow(2, Double(count - 1)))
        entries[senderID] = (count, now.addingTimeInterval(cooldown))
    }

    /// 这个请求要不要直接拒掉、不弹出来。
    public func shouldSuppress(_ request: VerificationRequest, now: Date = .now) -> Bool {
        guard !request.isOwnDevice, let entry = entries[request.senderID] else { return false }
        return now < entry.until
    }

    /// 用户接受了（或自己主动去验证了）这个人：不再冷却。
    public mutating func forget(_ senderID: String) {
        entries[senderID] = nil
    }
}
