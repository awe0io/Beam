import Foundation
import Observation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 现在是本地的哪一天。用到“今天 / 昨天”的视图（会话里的日期分隔、聊天列表的时间、照片和文件的分组）
/// 把 `today` 当 `now` 传给 `RelativeDay`，跨午夜、换时区、改系统时间、回到前台时它一变，这些视图就跟着重画。
/// 以前只在别的原因重画时才更新，过了零点还写着“今天”（#118）。
///
/// 只精确到天：拿它算“哪一天”没问题，算“几分钟前”要用真正的 `.now`。
@MainActor @Observable
final class DayClock {
    static let shared = DayClock()

    /// 本地日历里今天的零点。
    private(set) var today: Date

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        today = Calendar.current.startOfDay(for: .now)
        var names: [Notification.Name] = [.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange]
        // 挂起的 App 收不到零点的通知，回到前台再核对一次。
        #if os(iOS)
        names += [UIApplication.significantTimeChangeNotification, UIApplication.didBecomeActiveNotification]
        #else
        names.append(NSApplication.didBecomeActiveNotification)
        #endif
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DayClock.shared.refresh() }
            }
        }
    }

    private func refresh() {
        // 系统时区是缓存的，换了时区要先清掉，不然 Calendar.current 还按旧时区算。
        NSTimeZone.resetSystemTimeZone()
        let day = Calendar.current.startOfDay(for: .now)
        if day != today { today = day }
    }
}
