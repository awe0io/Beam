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

    @Test func immediatelyLocksUnlessAuthenticating() {
        var schedule = MacLockSchedule()
        // 正在认证（开锁时那次验证）：忽略
        #expect(schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: true, hasSystemPanel: false, timeout: .immediately
        ) == .ignore)
        // 超过宽限期、没开文件选择器：立即锁
        schedule.noteUnlocked(at: base)
        #expect(schedule.resignActive(
            at: base.addingTimeInterval(1.0), isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .immediately
        ) == .lockNow)
    }

    /// 刚解锁 0.3 秒就真的切走了：不马上锁，但到点还在别的 App 就锁（以前直接忽略，一直不锁）。
    @Test func switchingAwayRightAfterUnlockStillLocks() {
        var schedule = MacLockSchedule()
        schedule.noteUnlocked(at: base)
        let resign = base.addingTimeInterval(0.3)
        let deadline = resign.addingTimeInterval(MacLockSchedule.unlockGracePeriod)
        #expect(schedule.resignActive(
            at: resign, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .immediately
        ) == .schedule(deadline: deadline))
        #expect(schedule.deadlineReached(
            at: deadline, isActive: false, hasSystemPanel: false,
            isEnabled: true, isSignedIn: true, isLocked: false
        ) == .lockNow)
    }

    /// 只是 Touch ID 框收起时的焦点抖动：回到 Beam 就作罢，不锁。
    @Test func focusBlipAfterUnlockDoesNotLock() {
        var schedule = MacLockSchedule()
        schedule.noteUnlocked(at: base)
        _ = schedule.resignActive(
            at: base.addingTimeInterval(0.3), isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .immediately
        )
        #expect(!schedule.becameActive(
            at: base.addingTimeInterval(2), isEnabled: true, isSignedIn: true, isLocked: false
        ))
        #expect(schedule.deadline == nil)
    }

    /// 开着文件选择器切走：选择器开着时不锁、隔一会儿再核；关了还在别的 App 就锁。
    @Test func systemPanelDefersButKeepsTheDeadline() {
        var schedule = MacLockSchedule()
        let deadline = base.addingTimeInterval(MacLockSchedule.unlockGracePeriod)
        #expect(schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: true, timeout: .immediately
        ) == .schedule(deadline: deadline))
        let recheck = deadline.addingTimeInterval(MacLockSchedule.panelRecheckInterval)
        #expect(schedule.deadlineReached(
            at: deadline, isActive: false, hasSystemPanel: true,
            isEnabled: true, isSignedIn: true, isLocked: false
        ) == .recheck(at: recheck))
        #expect(schedule.deadlineReached(
            at: recheck, isActive: false, hasSystemPanel: false,
            isEnabled: true, isSignedIn: true, isLocked: false
        ) == .lockNow)
    }

    /// 定时器醒的时候已经回到 Beam：不锁。
    @Test func deadlineWhileActiveIsIgnored() {
        var schedule = MacLockSchedule()
        _ = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .oneMinute
        )
        #expect(schedule.deadlineReached(
            at: base.addingTimeInterval(60), isActive: true, hasSystemPanel: false,
            isEnabled: true, isSignedIn: true, isLocked: false
        ) == .ignore)
        #expect(schedule.deadline == nil)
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
