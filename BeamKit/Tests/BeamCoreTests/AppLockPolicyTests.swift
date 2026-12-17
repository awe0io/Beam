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
        let r1 = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: true, hasSystemPanel: false, timeout: .immediately
        )
        #expect(r1 == .ignore)
        // 超过宽限期、没开文件选择器：立即锁
        schedule.noteUnlocked(at: base)
        let r2 = schedule.resignActive(
            at: base.addingTimeInterval(1.0), isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .immediately
        )
        #expect(r2 == .lockNow)
    }

    /// 刚解锁 0.3 秒就真的切走了：不马上锁，但到点还在别的 App 就锁（以前直接忽略，一直不锁）。
    @Test func switchingAwayRightAfterUnlockStillLocks() {
        var schedule = MacLockSchedule()
        schedule.noteUnlocked(at: base)
        let resign = base.addingTimeInterval(0.3)
        let deadline = resign.addingTimeInterval(MacLockSchedule.unlockGracePeriod)
        let r3 = schedule.resignActive(
            at: resign, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .immediately
        )
        #expect(r3 == .schedule(deadline: deadline))
        let r4 = schedule.deadlineReached(
            at: deadline, isActive: false, hasSystemPanel: false,
            isEnabled: true, isSignedIn: true, isLocked: false
        )
        #expect(r4 == .lockNow)
    }

    /// 只是 Touch ID 框收起时的焦点抖动：回到 Beam 就作罢，不锁。
    @Test func focusBlipAfterUnlockDoesNotLock() {
        var schedule = MacLockSchedule()
        schedule.noteUnlocked(at: base)
        _ = schedule.resignActive(
            at: base.addingTimeInterval(0.3), isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .immediately
        )
        let r5 = schedule.becameActive(
            at: base.addingTimeInterval(2), isEnabled: true, isSignedIn: true, isLocked: false
        )
        #expect(!r5)
        #expect(schedule.deadline == nil)
    }

    /// 开着文件选择器切走：选择器开着时不锁、隔一会儿再核；关了还在别的 App 就锁。
    @Test func systemPanelDefersButKeepsTheDeadline() {
        var schedule = MacLockSchedule()
        let deadline = base.addingTimeInterval(MacLockSchedule.unlockGracePeriod)
        let r6 = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: true, timeout: .immediately
        )
        #expect(r6 == .schedule(deadline: deadline))
        let recheck = deadline.addingTimeInterval(MacLockSchedule.panelRecheckInterval)
        let r7 = schedule.deadlineReached(
            at: deadline, isActive: false, hasSystemPanel: true,
            isEnabled: true, isSignedIn: true, isLocked: false
        )
        #expect(r7 == .recheck(at: recheck))
        let r8 = schedule.deadlineReached(
            at: recheck, isActive: false, hasSystemPanel: false,
            isEnabled: true, isSignedIn: true, isLocked: false
        )
        #expect(r8 == .lockNow)
    }

    /// 定时器醒的时候已经回到 Beam：不锁。
    @Test func deadlineWhileActiveIsIgnored() {
        var schedule = MacLockSchedule()
        _ = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .oneMinute
        )
        let r9 = schedule.deadlineReached(
            at: base.addingTimeInterval(60), isActive: true, hasSystemPanel: false,
            isEnabled: true, isSignedIn: true, isLocked: false
        )
        #expect(r9 == .ignore)
        #expect(schedule.deadline == nil)
    }

    @Test func neverAndDisabledAndSignedOutDoNotSchedule() {
        var schedule = MacLockSchedule()
        let r10 = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .never
        )
        #expect(r10 == .ignore)
        let r11 = schedule.resignActive(
            at: base, isEnabled: false, isSignedIn: true, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .fiveMinutes
        )
        #expect(r11 == .ignore)
        let r12 = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: false, isLocked: false,
            isAuthenticating: false, hasSystemPanel: false, timeout: .fiveMinutes
        )
        #expect(r12 == .ignore)
        let r13 = schedule.resignActive(
            at: base, isEnabled: true, isSignedIn: true, isLocked: true,
            isAuthenticating: false, hasSystemPanel: false, timeout: .fiveMinutes
        )
        #expect(r13 == .ignore)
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
