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
/// 边界：
/// 1. 正在弹 Touch ID / 密码认证框、刚解锁完弹窗收起（0.8 秒内）、或开着系统文件选择器时，系统也会发
///    `didResignActive`。设为“立即”时这些情况不马上锁，但也**不丢截止时间**：记一个“待核实”的截止时间，
///    到点还在别的 App（且文件选择器已经关了）就锁；回到 Beam 就作罢（第二轮审查：以前直接忽略，
///    解锁后马上切走或开着文件选择器切走就一直不锁）。
/// 2. 系统休眠或时钟跳变时，定时器可能没来得及醒：回到活跃时再对照真正的超时截止时间核一次，超期就立刻锁。
/// 3. 未登录、未开锁、已经锁着、或设为 `never` 时不排定时器。
public struct MacLockSchedule: Sendable, Equatable {
    /// 解锁成功后短暂不按“立即锁定”处理，避免 Touch ID 认证框收起时的焦点抖动把刚解开的锁又锁上。
    public static let unlockGracePeriod: TimeInterval = 0.8
    /// 开着文件选择器时，到点后隔多久再核一次。
    public static let panelRecheckInterval: TimeInterval = 1

    public private(set) var deadline: Date?
    /// 当前截止时间是不是“待核实”的（宽限期、文件选择器）：回到 Beam 时不算超时。
    public private(set) var deadlineIsSoft = false
    public private(set) var lastUnlockedAt: Date?

    public init() {}

    public enum ResignAction: Sendable, Equatable {
        case ignore
        case lockNow
        case schedule(deadline: Date)
    }

    /// 截止时间到了以后怎么办。
    public enum DeadlineAction: Sendable, Equatable {
        /// 已经回到 Beam，或者没有挂着的截止时间。
        case ignore
        case lockNow
        /// 文件选择器还开着：过一会儿再核。
        case recheck(at: Date)
    }

    /// 成功解锁后调：记下时间并清掉旧倒计时。
    public mutating func noteUnlocked(at now: Date) {
        lastUnlockedAt = now
        cancelPending()
    }

    /// 退出登录、关闭应用锁、手动锁定或更改超时选项时清掉挂起的倒计时。
    public mutating func cancelPending() {
        deadline = nil
        deadlineIsSoft = false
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
        guard isEnabled, isSignedIn, !isLocked, !isAuthenticating, let seconds = timeout.seconds else {
            cancelPending()
            return .ignore
        }
        if seconds == 0 {
            let inGrace = lastUnlockedAt.map { now.timeIntervalSince($0) < Self.unlockGracePeriod } ?? false
            guard hasSystemPanel || inGrace else {
                cancelPending()
                return .lockNow
            }
            let target = now.addingTimeInterval(Self.unlockGracePeriod)
            deadline = target
            deadlineIsSoft = true
            return .schedule(deadline: target)
        }
        let target = now.addingTimeInterval(seconds)
        deadline = target
        deadlineIsSoft = false
        return .schedule(deadline: target)
    }

    /// 截止时间的定时器醒了：还在别的 App、文件选择器也关了就锁；文件选择器还开着就过一会儿再核。
    public mutating func deadlineReached(
        at now: Date,
        isActive: Bool,
        hasSystemPanel: Bool,
        isEnabled: Bool,
        isSignedIn: Bool,
        isLocked: Bool
    ) -> DeadlineAction {
        guard let target = deadline, now >= target else { return .ignore }
        guard isEnabled, isSignedIn, !isLocked, !isActive else {
            cancelPending()
            return .ignore
        }
        if hasSystemPanel {
            let next = now.addingTimeInterval(Self.panelRecheckInterval)
            deadline = next
            deadlineIsSoft = true
            return .recheck(at: next)
        }
        cancelPending()
        return .lockNow
    }

    /// 应用回到活跃时核对：真正的超时截止时间是否已经过了（真则立刻锁）。“待核实”的截止时间回来就作罢。
    public mutating func becameActive(
        at now: Date,
        isEnabled: Bool,
        isSignedIn: Bool,
        isLocked: Bool
    ) -> Bool {
        guard let target = deadline else { return false }
        let soft = deadlineIsSoft
        cancelPending()
        guard isEnabled, isSignedIn, !isLocked, !soft else { return false }
        return now >= target
    }
}
