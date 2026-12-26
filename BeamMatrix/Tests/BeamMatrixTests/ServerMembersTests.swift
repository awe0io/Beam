import Foundation
import Testing
@testable import BeamMatrix

/// 问服务器“这个会话里有谁”：分得出自己已经不在里面和没问到。回应照本机 tuwunel 实际返回的抄。
struct ServerMembersTests {
    private static let me = "@alice:beam.test"

    private func members(_ status: Int, _ body: String) -> ServerMembers {
        ServerMembers(status: status, body: Data(body.utf8), me: Self.me)
    }

    private func chunk(_ people: [(String, String)]) -> String {
        let events = people.map { #"{"type":"m.room.member","state_key":"\#($0.0)","content":{"membership":"\#($0.1)"}}"# }
        return #"{"chunk":[\#(events.joined(separator: ","))]}"#
    }

    @Test func listsEveryoneElse() {
        #expect(members(200, chunk([(Self.me, "join"), ("@bob:beam.test", "invite")])) == .others(["@bob:beam.test"]))
        #expect(members(200, chunk([(Self.me, "join")])) == .others([]))
    }

    /// 在别的设备上退出了：列表里没有自己；退出又忘掉了：403。
    @Test func deletedOnAnotherDevice() {
        #expect(members(200, chunk([("@bob:beam.test", "join")])) == .notMember)
        #expect(members(200, chunk([("@bob:beam.test", "join"), (Self.me, "leave")])) == .notMember)
        #expect(members(403, #"{"errcode":"M_FORBIDDEN","error":"M_FORBIDDEN: You aren't a member of the room and weren't previously a member of the room."}"#) == .notMember)
    }

    @Test func troubleIsNotLeaving() {
        #expect(members(403, "<html>403 Forbidden</html>") == .unknown)
        #expect(members(401, #"{"errcode":"M_UNKNOWN_TOKEN","error":""}"#) == .unknown)
        #expect(members(502, "") == .unknown)
        #expect(members(200, "{}") == .unknown)
    }
}
