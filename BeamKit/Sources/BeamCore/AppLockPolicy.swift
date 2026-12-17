import Foundation

/// Mac 端切走后多久自动锁定应用（持久化在 UserDefaults 的 `macAppLockTimeout`）。
public enum MacLockTimeout: Int, CaseIterable, Identifiable, Sendable {
    case immediately = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case never = -1

    public static let storageKey = "macAppLockTimeout"
    public static let defaultValue: MacLockTimeout = .fiveMinutes

    public var id: Int { rawValue }

    /// 切出后等待的秒数；`never` 返回 nil（仅在隐藏、全部最小化、系统锁屏、休眠或手动锁定时锁）。
    public var seconds: TimeInterval? {
        switch self {
        case .never: nil
        default: TimeInterval(rawValue)
        }
    }

    public init(storedValue: Int?) {
        if let storedValue, let resolved = MacLockTimeout(rawValue: storedValue) {
            self = resolved
        } else {
            self = Self.defaultValue
        }
    }

    public func title(locale: Locale? = nil) -> String {
        switch self {
        case .immediately: localized("立即", locale: locale)
        case .oneMinute: localized("1 分钟后", locale: locale)
        case .fiveMinutes: localized("5 分钟后", locale: locale)
        case .fifteenMinutes: localized("15 分钟后", locale: locale)
        case .never: localized("仅隐藏和锁屏", locale: locale)
        }
    }
}

/// Mac 端失活倒计时锁定的状态机（纯逻辑，放 BeamCore 便于单元测试）。
/// 解决三个边界：
/// 1. 正在弹 Touch ID / 密码认证框、刚解锁完弹窗收起（0.8 秒内）、或开着系统文件选择器时，
///    系统也会发 `didResignActive`，不该误触发“立即锁定”。
/// 2. 系统休眠或时钟跳变时，定时器可能没来得及醒：回到活跃时再对照 `deadline` 核一次，超期就立刻锁。
/// 3. 未登录、未开锁、已经锁着、或设为 `never` 时不排定时器。
public struct MacLockSchedule: Sendable, Equatable {
    /// 解锁成功后短暂忽略“立即锁定”，避免 Touch ID 认证框收起时的焦点抖动把刚解开的锁又锁上。
    public static let unlockGracePeriod: TimeInterval = 0.8

    public private(set) var deadline: Date?
    public private(set) var lastUnlockedAt: Date?

    public init() {}

    public enum ResignAction: Sendable, Equatable {
        case ignore
        case lockNow
        case schedule(deadline: Date)
    }

    /// 成功解锁后调：记下时间并清掉旧倒计时。
    public mutating func noteUnlocked(at now: Date) {
        lastUnlockedAt = now
        deadline = nil
    }

    /// 退出登录、关闭应用锁、手动锁定或更改超时选项时清掉挂起的倒计时。
    public mutating func cancelPending() {
        deadline = nil
    }

    /// 应用失去活跃（切到别的 App）时决定下一步。
    public mutating func resignActive(
        at now: Date,
        isEnabled: Bool,
        isSignedIn: Bool,
        isLocked: Bool,
        isAuthenticating: Bool,
        hasSystemPanel: Bool,
        timeout: MacLockTimeout
    ) -> ResignAction {
        guard isEnabled, isSignedIn, !isLocked, !isAuthenticating else {
            deadline = nil
            return .ignore
        }
        guard let seconds = timeout.seconds else {
            deadline = nil
            return .ignore
        }
        if seconds == 0 {
            if hasSystemPanel {
                deadline = nil
                return .ignore
            }
            if let unlockedAt = lastUnlockedAt, now.timeIntervalSince(unlockedAt) < Self.unlockGracePeriod {
                deadline = nil
                return .ignore
            }
            deadline = nil
            return .lockNow
        }
        let target = now.addingTimeInterval(seconds)
        deadline = target
        return .schedule(deadline: target)
    }

    /// 应用回到活跃时核对：挂起的倒计时是否已经到期（真则立刻锁，假则取消倒计时）。
    public mutating func becameActive(
        at now: Date,
        isEnabled: Bool,
        isSignedIn: Bool,
        isLocked: Bool
    ) -> Bool {
        guard let target = deadline else { return false }
        deadline = nil
        guard isEnabled, isSignedIn, !isLocked else { return false }
        return now >= target
    }
}
