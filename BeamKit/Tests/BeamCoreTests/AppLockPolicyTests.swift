import Foundation
import Testing
@testable import BeamCore

@Suite struct AppLockPolicyTests {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func storedTimeoutFallsBackToFiveMinutes() {
        #expect(MacLockTimeout(storedValue: nil) == .fiveMinutes)
        #expect(MacLockTimeout(storedValue: 999) == .fiveMinutes)
        #expect(MacLockTimeout(storedValue: 0) == .immediately)
        #expect(MacLockTimeout(storedValue: 60) == .oneMinute)
        #expect(MacLockTimeout(storedValue: 300) == .fiveMinutes)
        #expect(MacLockTimeout(storedValue: 900) == .fifteenMinutes)
        #expect(MacLockTimeout(storedValue: -1) == .never)
        #expect(MacLockTimeout.never.seconds == nil)
        #expect(MacLockTimeout.fiveMinutes.seconds == 300)
    }

    @Test func schedulesAndTriggersWhenExpiredOnReturn() {
        var schedule = MacLockSchedule()
        let action = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .fiveMinutes
        )
        #expect(action == .schedule(deadline: base.addingTimeInterval(300)))
        #expect(schedule.deadline == base.addingTimeInterval(300))

        // 超过 5 分钟回来：即使定时任务没醒也要立刻锁。
        let shouldLock = schedule.becameActive(
            at: base.addingTimeInterval(301), isEnabled: true, isSignedIn: true, isLocked: false
        )
        #expect(shouldLock)
        #expect(schedule.deadline == nil)
    }

    @Test func cancelsPendingTimeoutWhenReturningEarly() {
        var schedule = MacLockSchedule()
        _ = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .fiveMinutes
        )
        let shouldLock = schedule.becameActive(
            at: base.addingTimeInterval(120), isEnabled: true, isSignedIn: true, isLocked: false
        )
        #expect(!shouldLock)
        #expect(schedule.deadline == nil)
    }

    @Test func immediatelyLocksUnlessAuthenticatingSystemPanelOrGracePeriod() {
        var schedule = MacLockSchedule()

        // 正在认证：忽略
        #expect(schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: true, hasSystemPanel: false, timeout: .immediately
        ) == .ignore)

        // 开着文件选择器：忽略
        #expect(schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: true, timeout: .immediately
        ) == .ignore)

        // 刚解锁 0.3 秒内的焦点抖动：忽略
        schedule.noteUnlocked(at: base)
        #expect(schedule.resignActive(
            at: base.addingTimeInterval(0.3), isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .immediately
        ) == .ignore)

        // 超过宽限期：立即锁
        #expect(schedule.resignActive(
            at: base.addingTimeInterval(1.0), isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .immediately
        ) == .lockNow)
    }

    @Test func neverAndDisabledAndSignedOutDoNotSchedule() {
        var schedule = MacLockSchedule()
        #expect(schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .never
        ) == .ignore)
        #expect(schedule.resignActive(
            at: base, isEnabled: false, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .fiveMinutes
        ) == .ignore)
        #expect(schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: false, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .fiveMinutes
        ) == .ignore)
        #expect(schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: true,
            isAuthenticating: false, hasSystemPanel: false, timeout: .fiveMinutes
        ) == .ignore)
    }

    @Test func localizedTitlesInChineseAndEnglish() {
        let zh = Locale(identifier: "zh-Hans")
        let en = Locale(identifier: "en")
        for timeout in MacLockTimeout.allCases {
            #expect(!timeout.title(locale: zh).isEmpty)
            #expect(!timeout.title(locale: en).isEmpty)
            #expect(timeout.title(locale: zh) != timeout.title(locale: en))
        }
    }
}
