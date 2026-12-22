import Foundation
import Testing
@testable import BeamCore

@Suite struct PushTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "beam-test-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func defaultPayloadAsksForTheExtensionAndCarriesTheSession() throws {
        let json = Push.defaultPayload(session: "S1")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let aps = try #require(object["aps"] as? [String: Any])
        #expect(aps["mutable-content"] as? Int == 1)
        #expect((aps["alert"] as? [String: Any])?["loc-key"] as? String == "新消息")
        #expect(aps["sound"] as? String == "default")
        #expect((object["beam"] as? [String: Any])?["session"] as? String == "S1")
    }

    @Test func pushkeyIsBase64OfTheToken() {
        #expect(Push.pushkey(token: Data([0xDE, 0xAD, 0xBE, 0xEF])) == "3q2+7w==")
    }

    /// Sygnal 发来的样子：default_payload 原样，顶层补 room_id、event_id、unread_count。
    @Test func readsWhatSygnalSends() {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["mutable-content": 1, "alert": ["loc-key": "新消息"]],
            "beam": ["session": "S1"],
            "room_id": "!r:beam.awe0.com",
            "event_id": "$e",
            "unread_count": NSNumber(value: 3),
        ]
        let payload = PushPayload(userInfo: userInfo)
        #expect(payload == PushPayload(roomID: "!r:beam.awe0.com", eventID: "$e", unreadCount: 3, session: "S1"))
    }

    @Test func badgeOnlyPushHasNoEvent() {
        let payload = PushPayload(userInfo: ["aps": ["badge": 0], "unread_count": NSNumber(value: -1), "room_id": ""])
        #expect(payload.roomID == nil)
        #expect(payload.eventID == nil)
        #expect(payload.unreadCount == 0)
        #expect(payload.session == nil)
    }

    @Test func onlyTheCurrentSessionIsTrusted() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let push = PushPayload(roomID: "!r", eventID: "$e", session: "old")
        // 没登录（记号清掉了）：谁的都不认。
        #expect(!push.isCurrent(defaults))
        #expect(!PushPayload(roomID: "!r", eventID: "$e").isCurrent(defaults))

        let session = PushSession.ensure(defaults)
        #expect(PushSession.ensure(defaults) == session)
        #expect(!push.isCurrent(defaults))
        #expect(PushPayload(roomID: "!r", eventID: "$e", session: session).isCurrent(defaults))

        PushSession.clear(defaults)
        #expect(!PushPayload(roomID: "!r", eventID: "$e", session: session).isCurrent(defaults))
        #expect(PushSession.ensure(defaults) != session)
    }

    /// 通知扩展交给系统前最后核一次：解的时候退出了、开了应用锁，解好的字就不能再显示（#188）。
    @Test func decryptedTextIsHiddenAfterSigningOutOrLocking() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let secret = NotificationText(title: "小林", body: "晚上见")
        let push = PushPayload(roomID: "!r", eventID: "$e", session: PushSession.ensure(defaults))
        #expect(push.displayable(secret, defaults) == secret)

        defaults.set(true, forKey: AppLockSetting.key)
        #expect(push.displayable(secret, defaults).isFallback)
        defaults.removeObject(forKey: AppLockSetting.key)

        PushSession.clear(defaults)
        #expect(push.displayable(secret, defaults).isFallback)
        // 马上又登录了：新的记号对不上旧推送。
        _ = PushSession.ensure(defaults)
        #expect(push.displayable(secret, defaults).isFallback)
    }

    @Test func remembersTheLastRegistration() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(PushRegistration.last(defaults) == nil)
        PushRegistration(pushkey: "k", appID: Push.productionAppID, session: "s", deviceName: "iPhone", language: "zh-Hans")
            .remember(defaults)
        #expect(PushRegistration.last(defaults)?.pushkey == "k")
        #expect(PushRegistration.last(defaults)?.appID == "io.awe0.beam.ios")
        PushRegistration.forget(defaults)
        #expect(PushRegistration.last(defaults) == nil)
    }

    @Test func queuesAndDrainsPendingPusherDeletions() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(PushRegistration.pendingDeletions(defaults).isEmpty)
        PushRegistration.queueDeletion(pushkey: "old1", appID: Push.productionAppID, defaults)
        PushRegistration.queueDeletion(pushkey: "old1", appID: Push.productionAppID, defaults)
        PushRegistration.queueDeletion(pushkey: "old2", appID: Push.developmentAppID, defaults)
        #expect(PushRegistration.pendingDeletions(defaults) == [
            .init(pushkey: "old1", appID: Push.productionAppID),
            .init(pushkey: "old2", appID: Push.developmentAppID),
        ])
        PushRegistration.removePendingDeletion(pushkey: "old1", appID: Push.productionAppID, defaults)
        #expect(PushRegistration.pendingDeletions(defaults) == [
            .init(pushkey: "old2", appID: Push.developmentAppID),
        ])
        PushRegistration.clearPendingDeletions(defaults)
        #expect(PushRegistration.pendingDeletions(defaults).isEmpty)
    }

    @Test func directMessageTitleIsTheSender() {
        let text = NotificationText.message(sender: "小林", room: "小林", isDirect: true, kind: .text("晚上见\n带伞"))
        #expect(text == NotificationText(title: "小林", body: "晚上见 带伞"))
    }

    @Test func groupMessageTitleIsTheRoomAndSubtitleTheSender() {
        let text = NotificationText.message(sender: "小林", room: "周末爬山", isDirect: false, kind: .text("几点集合"))
        #expect(text == NotificationText(title: "周末爬山", subtitle: "小林", body: "几点集合"))
    }

    /// 首字圆的颜色 App 和通知扩展共用，哈希变了大家的头像颜色都会跟着变。
    @Test func letterAvatarIsStable() {
        #expect(AvatarSeed.colorIndex(for: "") == Int(14_695_981_039_346_656_037 % UInt64(AvatarSeed.colorCount)))
        #expect(AvatarSeed.colorIndex(for: "!r:beam.example.com") == AvatarSeed.colorIndex(for: "!r:beam.example.com"))
        #expect((0..<50).allSatisfy { (0..<AvatarSeed.colorCount).contains(AvatarSeed.colorIndex(for: "!\($0)")) })
        #expect(AvatarSeed.initial(of: "lin") == "L")
        #expect(AvatarSeed.initial(of: "") == "?")
    }

    @Test func undecryptableOrEmptyBodyFallsBack() {
        let unknown = NotificationText.message(sender: "小林", room: "", isDirect: true, kind: nil)
        #expect(unknown.title == "小林")
        #expect(unknown.body == Push.fallbackBody)
        let empty = NotificationText.message(sender: "小林", room: "", isDirect: true, kind: .text("  \n "))
        #expect(empty.body == Push.fallbackBody)
        #expect(NotificationText.fallback == NotificationText(body: Push.fallbackBody))
        // 锁上应用时只留这种，带名字的（正文也是“新消息”）要收掉。
        #expect(NotificationText.fallback.isFallback)
        #expect(!NotificationText(title: "小林", body: Push.fallbackBody).isFallback)
    }

    @Test func fileShowsItsName() {
        let file = Attachment(kind: .file, filename: "合同.pdf", source: "")
        let text = NotificationText.message(sender: "小林", room: "", isDirect: true, kind: .attachment(file))
        #expect(text.body.hasSuffix(" 合同.pdf"))
    }

    @Test func groupInviteNamesTheInviter() {
        let text = NotificationText.invite(sender: "小林", room: "周末爬山", isDirect: false)
        #expect(text.title == "周末爬山")
        #expect(text.body.contains("小林"))
        #expect(NotificationText.invite(sender: "小林", room: "", isDirect: true).title == "小林")
    }

    @Test func senderNameFallsBackToTheIDAndDisambiguates() {
        #expect(NotificationText.senderName(displayName: nil, userID: "@lin:b", isAmbiguous: false) == "@lin:b")
        #expect(NotificationText.senderName(displayName: "  ", userID: "@lin:b", isAmbiguous: false) == "@lin:b")
        #expect(NotificationText.senderName(displayName: "小林", userID: "@lin:b", isAmbiguous: false) == "小林")
        #expect(NotificationText.senderName(displayName: "小林", userID: "@lin:b", isAmbiguous: true) == "小林 (@lin:b)")
    }
}
