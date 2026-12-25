import BeamCore
import Testing
@testable import BeamMatrix

/// 没起名字的会话拼名字、找私聊的对方：都在、还没接受邀请、走了、本机名单不全。
struct ChatPeopleTests {
    private let me = "@me:example.com"

    private func person(_ name: String) -> ChatPeople.Person {
        ChatPeople.Person(id: "@\(name.lowercased()):example.com", displayName: name)
    }

    @Test func aDirectChatIsNamedAfterThePeer() {
        var people = ChatPeople(count: 1, me: me)
        #expect(people.isIncomplete)
        people.add(ChatPeople.Person(id: me, displayName: "Me"), isPresent: true)
        people.add(person("Bob"), isPresent: true)
        #expect(!people.isIncomplete)
        #expect(people.peer == person("Bob"))
        #expect(people.title == "Bob")
    }

    /// 对方删了聊天、拒绝了邀请：名字还是对方的（SDK 给的是“Empty Room (was Bob)”），但不算还在。
    @Test func theNameStaysAfterThePeerLeft() {
        var people = ChatPeople(count: 0, me: me)
        people.add(person("Bob"), isPresent: false)
        #expect(!people.isIncomplete)
        #expect(people.present.isEmpty)
        #expect(people.peer == person("Bob"))
        #expect(people.title == "Bob")
    }

    @Test func anUnnamedGroupListsWhoIsStillThere() {
        var people = ChatPeople(count: 2, me: me)
        people.add(person("Carl"), isPresent: true)
        people.add(person("Amy"), isPresent: true)
        people.add(person("Dan"), isPresent: false)
        #expect(!people.isIncomplete)
        #expect(people.title == UnnamedChat.title(names: ["Amy", "Carl"], others: 2))
    }

    /// 新登录的设备上，还没接受邀请的人服务器不说是谁：先写“Amy 等 3 人”，再去问服务器。
    @Test func aShortListIsIncomplete() {
        var people = ChatPeople(count: 2, me: me)
        people.add(person("Amy"), isPresent: true)
        people.add(person("Amy"), isPresent: true)
        #expect(people.present.count == 1)
        #expect(people.isIncomplete)
        #expect(people.title == UnnamedChat.title(names: ["Amy"], others: 2))
    }

    /// 还有人在、只是不知道是谁：不拿走了的人顶上。
    @Test func someoneWhoLeftNeverStandsInForWhoRemains() {
        var people = ChatPeople(count: 1, me: me)
        people.add(person("Bob"), isPresent: false)
        #expect(people.isIncomplete)
        #expect(people.peer == nil)
        #expect(people.title == nil)
    }

    @Test func someoneWithoutANameShowsTheirID() {
        #expect(ChatPeople.Person(id: "@b3948271:example.com", displayName: "  ").name == "b3948271")
        #expect(ChatPeople.Person(id: "@b3948271:example.com", displayName: nil).name == "b3948271")
    }
}
