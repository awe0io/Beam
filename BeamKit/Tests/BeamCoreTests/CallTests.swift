import Foundation
import Testing
@testable import BeamCore

@Suite struct CallSignalTests {
    @Test(arguments: [
        CallSignal.Body.invite(roomID: "!r:x", isVideo: true, expiresAt: Date(timeIntervalSince1970: 1_800_000_000.5)),
        .accept, .answeredElsewhere(deviceID: "D1"), .offer(sdp: "v=0\r\n"), .answer(sdp: "v=0\r\n"),
        .candidates([.init(sdp: "candidate:1", mid: "0", line: 0), .init(sdp: "candidate:2", mid: nil, line: 1)]),
        .camera(isOn: false), .restart, .hangup(.busy),
    ])
    func survivesTheTrip(body: CallSignal.Body) throws {
        let signal = CallSignal(callID: "c1", body: body)
        #expect(CallSignal(json: try signal.json()) == signal)
    }

    @Test func rejectsWhatItCannotRead() {
        #expect(CallSignal(json: "不是 JSON") == nil)
        #expect(CallSignal(json: #"{"version":1,"call_id":"c1","kind":"以后才有的"}"#) == nil)
        #expect(CallSignal(json: #"{"version":1,"call_id":"","kind":"accept"}"#) == nil)
        #expect(CallSignal(json: #"{"version":1,"call_id":"c1","kind":"offer"}"#) == nil)
        #expect(CallSignal(json: #"{"version":1,"call_id":"c1","kind":"invite","room_id":"!r:x"}"#) == nil)
        // 不认识的挂断原因当成普通挂断。
        #expect(CallSignal(json: #"{"version":2,"call_id":"c1","kind":"hangup","reason":"新的"}"#)?.body == .hangup(.ended))
    }
}

@Suite struct CallRecordTests {
    private let chinese = Locale(identifier: "zh-Hans")

    @Test func msgtypeSaysEverything() {
        for isVideo in [true, false] {
            for outcome in CallRecord.Outcome.allCases {
                let record = CallRecord(isVideo: isVideo, outcome: outcome)
                #expect(CallRecord(msgtype: record.msgtype) == record)
            }
        }
        for other in ["m.text", "io.awe0.beam.call.voice", "io.awe0.beam.call.fax.missed", "io.awe0.beam.call.voice.later"] {
            #expect(CallRecord(msgtype: other) == nil)
        }
    }

    @Test func durationIsReadBackFromTheEvent() throws {
        let content = try CallRecord(isVideo: false, outcome: .answered, duration: 185.4).content(callID: "c1")
        #expect(CallRecord.duration(inEventJSON: #"{"type":"m.room.message","content":\#(content)}"#) == 185)
        #expect(content.contains("语音通话 3:05"))
        #expect(CallRecord.duration(inEventJSON: #"{"content":{"io.awe0.beam.call":{"duration":-3}}}"#) == nil)
        #expect(CallRecord.duration(inEventJSON: #"{"content":{"body":"x"}}"#) == nil)
    }

    @Test func clock() {
        #expect(CallRecord.clock(0) == "0:00")
        #expect(CallRecord.clock(185) == "3:05")
        #expect(CallRecord.clock(3723) == "1:02:03")
    }

    @Test func titlesDependOnWhoCalled() {
        let missed = CallRecord(isVideo: false, outcome: .cancelled)
        #expect(missed.title(isOwn: false, locale: chinese) == "未接来电")
        #expect(missed.title(isOwn: true, locale: chinese) == "已取消")
        #expect(missed.isMissed(isOwn: false))
        #expect(!missed.isMissed(isOwn: true))
        // 被拒接不告诉主叫是拒了。
        #expect(CallRecord(isVideo: false, outcome: .declined).title(isOwn: true, locale: chinese) == "对方没接")
        #expect(ChatMessage.preview(of: .call(CallRecord(isVideo: true, outcome: .missed)), locale: chinese) == "[视频通话]")
    }

    @Test func ringIsReadFromTheErrorText() {
        #expect(CallRing.isVideo(in: "Unsupported Event Type: _Custom(\"io.awe0.beam.call.ring.video\")") == true)
        #expect(CallRing.isVideo(in: "Unsupported Event Type: _Custom(\"io.awe0.beam.call.ring.voice\")") == false)
        #expect(CallRing.isVideo(in: "Unsupported Event Type: _Custom(\"io.awe0.beam.reaction.remove\")") == nil)
        #expect(CallAlert.isRinging(sentAt: Date(timeIntervalSince1970: 100), now: Date(timeIntervalSince1970: 110)))
        #expect(!CallAlert.isRinging(sentAt: Date(timeIntervalSince1970: 100), now: Date(timeIntervalSince1970: 160)))
    }
}

/// 两台手机各一个状态机，来回传信令。`a` 的用户 ID 比 `b` 小。
@Suite struct CallMachineTests {
    private let alice = CallPeer(userID: "@alice:x", deviceID: "A1")
    private let bob = CallPeer(userID: "@bob:x", deviceID: "B1")
    private let bobMac = CallPeer(userID: "@bob:x", deviceID: "B2")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func machine(_ peer: CallPeer) -> CallMachine { CallMachine(userID: peer.userID, deviceID: peer.deviceID) }

    private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    /// 发给 `peer` 这台设备的信令（发给所有设备的也算）。
    private func signals(_ actions: [CallMachine.Action], to peer: CallPeer) -> [CallSignal] {
        actions.compactMap {
            guard case .send(let signal, peer.userID, let device) = $0, device == nil || device == peer.deviceID else { return nil }
            return signal
        }
    }

    private func deliver(_ actions: [CallMachine.Action], from: CallPeer, to peer: CallPeer, _ machine: inout CallMachine,
                         at now: Date) -> [CallMachine.Action] {
        signals(actions, to: peer).flatMap { machine.receive($0, from: from, now: now) }
    }

    private func outcome(_ actions: [CallMachine.Action]) -> CallRecord.Outcome? {
        for case .ended(_, let outcome) in actions { return outcome }
        return nil
    }

    private func record(_ actions: [CallMachine.Action]) -> CallRecord? {
        for case .post(let record, _) in actions { return record }
        return nil
    }

    private func rings(_ actions: [CallMachine.Action]) -> Bool {
        actions.contains { if case .ring = $0 { true } else { false } }
    }

    private func offering(_ actions: [CallMachine.Action]) -> Bool? {
        for case .startMedia(_, let isOffering) in actions { return isOffering }
        return nil
    }

    @Test func aCallFromStartToFinish() {
        var a = machine(alice), b = machine(bob)
        let placed = a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: false, now: start)
        #expect(placed.contains { if case .wake = $0 { true } else { false } })
        #expect(rings(deliver(placed, from: alice, to: bob, &b, at: start)))

        let accepted = b.accept(now: after(5))
        #expect(offering(accepted) == false)
        #expect(offering(deliver(accepted, from: bob, to: alice, &a, at: after(5))) == true)

        a.mediaConnected(now: after(6))
        b.mediaConnected(now: after(6))
        let ended = b.hangUp(now: after(66))
        #expect(outcome(ended) == .answered)
        #expect(record(ended) == nil)
        // 主叫写记录，带时长。
        let heard = deliver(ended, from: bob, to: alice, &a, at: after(66))
        #expect(record(heard) == CallRecord(isVideo: false, outcome: .answered, duration: 60))
        #expect(a.call == nil && b.call == nil)
    }

    @Test func invitesRepeatButRingOnce() {
        var a = machine(alice), b = machine(bob)
        let placed = a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: true, now: start)
        #expect(a.tick(now: after(1)).isEmpty)
        let again = a.tick(now: after(4))
        #expect(signals(again, to: bob) == signals(placed, to: bob))
        #expect(rings(deliver(placed, from: alice, to: bob, &b, at: start)))
        #expect(deliver(again, from: alice, to: bob, &b, at: after(4)).isEmpty)
        // 拒接以后，路上还没到的那条不再响。
        _ = b.hangUp(now: after(5))
        #expect(deliver(again, from: alice, to: bob, &b, at: after(6)).isEmpty)
    }

    @Test func nobodyAnswers() {
        var a = machine(alice), b = machine(bob)
        let placed = a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: false, now: start)
        _ = deliver(placed, from: alice, to: bob, &b, at: start)
        let timedOut = a.tick(now: after(30))
        #expect(record(timedOut)?.outcome == .missed)
        #expect(outcome(deliver(timedOut, from: alice, to: bob, &b, at: after(30))) == .missed)
    }

    @Test func calleeStopsRingingWhenTheCallerVanishes() {
        var a = machine(alice), b = machine(bob)
        _ = deliver(a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: false, now: start), from: alice, to: bob, &b, at: start)
        #expect(b.tick(now: after(31)).isEmpty)
        #expect(outcome(b.tick(now: after(36))) == .missed)
    }

    @Test func decliningAndCancelling() {
        var a = machine(alice), b = machine(bob)
        _ = deliver(a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: false, now: start), from: alice, to: bob, &b, at: start)
        let declined = b.hangUp(now: after(3))
        #expect(record(deliver(declined, from: bob, to: alice, &a, at: after(3)))?.outcome == .declined)

        _ = deliver(a.place(id: "c2", roomID: "!r", to: bob.userID, isVideo: false, now: after(10)), from: alice, to: bob, &b, at: after(10))
        let cancelled = a.hangUp(now: after(12))
        #expect(record(cancelled)?.outcome == .cancelled)
        #expect(outcome(deliver(cancelled, from: alice, to: bob, &b, at: after(12))) == .missed)
    }

    @Test func onlyOneDeviceGetsTheCall() {
        var a = machine(alice), phone = machine(bob), mac = machine(bobMac)
        let placed = a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: false, now: start)
        _ = deliver(placed, from: alice, to: bob, &phone, at: start)
        _ = deliver(placed, from: alice, to: bobMac, &mac, at: start)
        // 两台几乎同时点了接。
        let fromPhone = phone.accept(now: after(2)), fromMac = mac.accept(now: after(2))
        let first = deliver(fromPhone, from: bob, to: alice, &a, at: after(2))
        #expect(deliver(first, from: alice, to: bob, &phone, at: after(2)).isEmpty)
        #expect(outcome(deliver(first, from: alice, to: bobMac, &mac, at: after(2))) == .answered)
        #expect(mac.call == nil)
        let second = deliver(fromMac, from: bobMac, to: alice, &a, at: after(2))
        #expect(signals(second, to: bobMac).map(\.body) == [.answeredElsewhere(deviceID: "B1")])
        #expect(offering(second) == nil)
        #expect(a.call?.peerDeviceID == "B1")
        // 没选中的那台发来的不认。
        #expect(a.receive(CallSignal(callID: "c1", body: .answer(sdp: "x")), from: bobMac, now: after(3)).isEmpty)
        #expect(a.receive(CallSignal(callID: "c1", body: .hangup(.ended)), from: bobMac, now: after(3)).isEmpty)
        #expect(a.receive(CallSignal(callID: "c1", body: .answer(sdp: "x")), from: bob, now: after(3)) == [.media(.answer(sdp: "x"))])
    }

    @Test func busyWhileOnAnotherCall() {
        var a = machine(alice), b = machine(bob)
        let carol = CallPeer(userID: "@carol:x", deviceID: "C1")
        _ = b.receive(CallSignal(callID: "c0", body: .invite(roomID: "!c", isVideo: false, expiresAt: after(30))), from: carol, now: start)
        let placed = a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: false, now: start)
        let reply = deliver(placed, from: alice, to: bob, &b, at: start)
        #expect(b.call?.id == "c0")
        #expect(record(deliver(reply, from: bob, to: alice, &a, at: start))?.outcome == .busy)
    }

    /// 两边同时打：只剩 ID 小的那边打的，另一边自动接。
    @Test func callingEachOtherAtOnce() {
        var a = machine(alice), b = machine(bob)
        let fromA = a.place(id: "a1", roomID: "!r", to: bob.userID, isVideo: false, now: start)
        let fromB = b.place(id: "b1", roomID: "!r", to: alice.userID, isVideo: true, now: start)
        #expect(deliver(fromB, from: bob, to: alice, &a, at: after(1)).isEmpty)
        let merged = deliver(fromA, from: alice, to: bob, &b, at: after(1))
        #expect(offering(merged) == false)
        #expect(record(merged) == nil && outcome(merged) == nil)
        #expect(b.call?.id == "a1" && b.call?.isOutgoing == false)
        #expect(offering(deliver(merged, from: bob, to: alice, &a, at: after(1))) == true)
        #expect(a.call?.id == "a1" && a.call?.peerDeviceID == "B1")
    }

    @Test func expiredAndAbsurdInvitesAreIgnored() {
        var b = machine(bob)
        for expiry in [-10.0, 600] {
            let invite = CallSignal(callID: "c\(expiry)", body: .invite(roomID: "!r", isVideo: false, expiresAt: after(expiry)))
            #expect(!b.wants(invite, now: start))
            #expect(b.receive(invite, from: alice, now: start).isEmpty)
        }
        #expect(b.call == nil)
    }

    @Test func neverConnecting() {
        var a = machine(alice), b = machine(bob)
        _ = deliver(a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: false, now: start), from: alice, to: bob, &b, at: start)
        _ = deliver(b.accept(now: after(1)), from: bob, to: alice, &a, at: after(1))
        #expect(a.tick(now: after(20)).isEmpty)
        let failed = a.tick(now: after(26))
        #expect(record(failed)?.outcome == .failed)
        #expect(outcome(deliver(failed, from: alice, to: bob, &b, at: after(26))) == .failed)
    }

    /// 邀请还在核对，对方已经取消了：核对完不响。别人替他取消不算。
    @Test func cancelledBeforeTheInviteIsChecked() {
        let invite = CallSignal(callID: "c1", body: .invite(roomID: "!r", isVideo: false, expiresAt: after(30)))
        let hangUp = CallSignal(callID: "c1", body: .hangup(.cancelled))
        var b = machine(bob)
        #expect(b.receive(hangUp, from: alice, now: after(1)).isEmpty)
        #expect(b.receive(invite, from: alice, now: after(2)).isEmpty)
        #expect(b.call == nil)

        var other = machine(bob)
        _ = other.receive(hangUp, from: CallPeer(userID: "@mallory:x", deviceID: "M1"), now: after(1))
        _ = other.receive(invite, from: alice, now: after(2))
        #expect(other.call?.id == "c1")
    }

    /// 别人知道了通话编号也插不进来。
    @Test func strangersCannotInterfere() {
        var a = machine(alice)
        _ = a.place(id: "c1", roomID: "!r", to: bob.userID, isVideo: false, now: start)
        let mallory = CallPeer(userID: "@mallory:x", deviceID: "M1")
        #expect(a.receive(CallSignal(callID: "c1", body: .accept), from: mallory, now: start).isEmpty)
        #expect(a.receive(CallSignal(callID: "c1", body: .hangup(.declined)), from: mallory, now: start).isEmpty)
        #expect(a.call?.phase == .ringing)
    }
}
