import BeamCore
import Foundation
import MatrixRustSDK

/// 会话里除自己以外的人：给没起名字的会话（私聊、建群时没填群名）拼名字，找私聊的对方。
struct ChatPeople: Equatable {
    struct Person: Equatable {
        let id: String
        let name: String
        let avatarURL: String?

        init(id: String, displayName: String?, avatarURL: String? = nil) {
            let trimmed = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.id = id
            self.name = trimmed.isEmpty ? MatrixUserID(id)?.localpart ?? id : trimmed
            self.avatarURL = avatarURL
        }
    }

    /// 除自己以外还在的一共几个人（已加入和被邀请的，服务器给的人数）。
    let count: Int
    private let me: String
    /// 还在的人里知道是谁的，可能比 `count` 少：本机的成员列表不一定全。
    private(set) var present: [Person] = []
    /// 走了的人：删了聊天、拒绝了邀请、退了群。
    private(set) var gone: [Person] = []

    init(count: Int, me: String) {
        self.count = max(0, count)
        self.me = me
    }

    /// 先用服务器给的 heroes（只有已加入的，最多几个），不够再翻本机记着的成员列表。不联网。
    init(of room: Room, info: RoomInfo, me: String) async {
        self.init(count: Int(clamping: info.activeMembersCount) - 1, me: me)
        for hero in info.heroes {
            add(Person(id: hero.userId, displayName: hero.displayName, avatarURL: hero.avatarUrl), isPresent: true)
        }
        guard isIncomplete, let members = try? await room.membersNoSync() else { return }
        while let chunk = members.nextChunk(chunkSize: 100) {
            for member in chunk {
                let person = Person(id: member.userId, displayName: member.displayName, avatarURL: member.avatarUrl)
                switch member.membership {
                case .join, .invite: add(person, isPresent: true)
                case .leave, .ban: add(person, isPresent: false)
                default: break
                }
            }
        }
    }

    mutating func add(_ person: Person, isPresent: Bool) {
        guard person.id != me, !present.contains(where: { $0.id == person.id }) else { return }
        if isPresent { present.append(person) } else { gone.append(person) }
    }

    /// 还不知道里面都有谁，名字拼不全：要问服务器。
    var isIncomplete: Bool { present.count < count || (present.isEmpty && gone.isEmpty) }

    /// 私聊的对方：还在的那个；走了就是走了的那个。
    var peer: Person? { present.first ?? (count == 0 ? gone.first : nil) }

    /// 没起名字时显示的名字，都走了就写走了的那些人。一个人都不知道是 nil。
    var title: String? {
        let everyoneLeft = present.isEmpty && count == 0
        let names = (everyoneLeft ? gone : present).map(\.name)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return UnnamedChat.title(names: names, others: everyoneLeft ? gone.count : count)
    }
}

extension RoomInfo {
    /// 没有自己的名字（私聊、建群时没填群名）：显示的名字由 `ChatPeople` 拼。
    var isUnnamed: Bool { rawName == nil && canonicalAlias == nil }

    /// 本机没有未读，服务器还算着（表情回应这类它分不出来的）。自己标成“未读”的不算。
    var isUnreadOnServerOnly: Bool {
        membership == .joined && numUnreadMessages == 0 && notificationCount > 0 && !isMarkedUnread
    }
}
