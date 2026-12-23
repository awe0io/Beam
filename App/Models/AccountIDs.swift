import BeamCore
import Foundation
import Observation

/// 账户 ID（找人用的，像微信号，docs/ACCOUNT_ID.md）：自己的、别人的显示成什么，填的、扫到的是谁。
/// 自己搭的、没有这套的服务器上，账户 ID 就是 Matrix ID 里那一段，不能改。
@MainActor
@Observable
final class AccountIDs {
    /// 自己现在的；没问到、服务器没有这套是 nil。上次问到的存在本机，断网时二维码也是对的。
    private(set) var own: OwnUsername?
    /// 改过的人：Matrix ID → 账户 ID。值是 nil 的：他 Matrix ID 里那一段是别人的账户 ID，要显示完整 ID。
    private var names: [String: String?] = [:]

    @ObservationIgnored private let matrix: any MatrixSession
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var session: SessionInfo?
    @ObservationIgnored private var support: (isOn: Bool, at: ContinuousClock.Instant)?
    /// 什么时候问过谁：10 分钟里不重复问。
    @ObservationIgnored private var askedAt: [String: ContinuousClock.Instant] = [:]

    private static let freshness = Duration.seconds(600)
    /// 服务器一次最多收这么多。
    private static let batch = 50

    init(matrix: any MatrixSession, defaults: UserDefaults = .standard) {
        self.matrix = matrix
        self.defaults = defaults
    }

    private static func key(_ session: SessionInfo) -> String { "accountID.\(session.userID)" }

    /// 换了账号就从头来；退出登录传 nil，本机存的也删掉。
    func use(_ new: SessionInfo?) {
        guard new?.userID != session?.userID || new?.homeserver != session?.homeserver else { return }
        if new == nil, let session { defaults.removeObject(forKey: Self.key(session)) }
        session = new
        names = [:]
        askedAt = [:]
        support = nil
        own = new.flatMap { defaults.string(forKey: Self.key($0)) }.map { OwnUsername(name: $0.isEmpty ? nil : $0) }
    }

    // MARK: 显示

    /// 给人看的写法（拷贝、分享用 `address`）：同一台服务器的写 `@账户 ID`，别的服务器上的写完整 ID。
    func handle(_ userID: String) -> String {
        guard let id = MatrixUserID(userID), id.server == session?.userID.server else { return userID }
        if id == session?.userID, let own { return own.name.map { "@\($0)" } ?? userID }
        if let known = names[userID] { return known.map { "@\($0)" } ?? userID }
        return "@\(id.localpart)"
    }

    /// 拷贝、分享出去的写法。自己搭的服务器上的写完整 ID：别的服务器上的人只拿到 `@amy`，会按他自己的服务器去找。
    func address(_ userID: String) -> String {
        MatrixUserID(userID)?.isBeamServer == true ? handle(userID) : userID
    }

    /// 二维码里放的：没有账户 ID（只有完整 ID）时是 nil。
    var ownForLink: String? {
        guard let session else { return nil }
        guard let own else { return session.userID.localpart }
        return own.name
    }

    /// 还是注册时随机给的那个：该提一句能改。
    var isOwnRandom: Bool {
        guard let session, let own else { return false }
        return own.name == session.userID.localpart && own.name?.wholeMatch(of: /b[0-9]{7}/) != nil
    }

    // MARK: 问服务器

    func isSupported() async throws -> Bool {
        if let support, support.isOn || ContinuousClock.now - support.at < Self.freshness { return support.isOn }
        guard let asking = session else { throw MatrixAccountError.invalidToken }
        let isOn = try await matrix.emailSupport(on: asking.homeserver).usernames
        guard session == asking else { throw CancellationError() }
        support = (isOn, .now)
        return isOn
    }

    /// 自己的问一遍。没有这套的服务器返回 nil。
    @discardableResult
    func refreshOwn() async throws -> OwnUsername? {
        guard let asking = session, try await isSupported() else { return nil }
        let found = try await matrix.ownUsername()
        guard session == asking else { throw CancellationError() }
        keep(found, for: asking)
        return found
    }

    private func keep(_ found: OwnUsername, for session: SessionInfo) {
        own = found
        // 没有账户 ID（那一段是别人的）存空字串：不存的话下次断网打开，会退回去写那一段，二维码就指到别人了。
        defaults.set(found.name ?? "", forKey: Self.key(session))
    }

    /// 列表、详情里要显示的人。没问到就先显示原来的，下次再问。
    func load(_ userIDs: some Sequence<String>) async {
        guard let asking = session else { return }
        let now = ContinuousClock.now
        var wanted: [String] = []
        for id in Set(userIDs) where id != asking.userID.description && MatrixUserID(id)?.server == asking.userID.server {
            if let last = askedAt[id], now - last < Self.freshness { continue }
            wanted.append(id)
        }
        guard !wanted.isEmpty else { return }
        for id in wanted { askedAt[id] = now }
        do {
            guard try await isSupported() else { return }
            for start in stride(from: 0, to: wanted.count, by: Self.batch) {
                let part = Array(wanted[start..<min(start + Self.batch, wanted.count)])
                let found = try await matrix.usernames(of: part)
                guard session == asking else { return }
                for id in part {
                    // 值可能是“有，但是 nil”，不能用下标赋值（那是删掉）。
                    if let name = found[id] { names.updateValue(name, forKey: id) } else { names.removeValue(forKey: id) }
                }
            }
        } catch {
            guard session == asking else { return }
            for id in wanted { askedAt[id] = nil }
        }
    }

    /// 填的、扫到的是谁。没有这个人、没问成都抛错：不能自己拼一个 Matrix ID，那可能是另一个人。
    func find(_ address: ContactAddress) async throws -> MatrixUserID {
        guard case .username(let name, let server) = address else {
            if case .account(let user) = address { return user }
            throw MatrixAccountError.userNotFound
        }
        guard let asking = session else { throw MatrixAccountError.invalidToken }
        // 账号在自己搭的服务器上，扫了 Beam 的二维码：没有那边的令牌，问不了是谁。
        guard server == asking.userID.server else { throw MatrixAccountError.userOnBeamServer }
        guard try await isSupported() else { return MatrixUserID(localpart: name, server: server) }
        let user = try await matrix.findUser(username: name)
        guard session == asking else { throw CancellationError() }
        if user != asking.userID {
            names.updateValue(name, forKey: user.description)
            askedAt[user.description] = .now
        }
        return user
    }

    /// 样子对不对。换回自己 Matrix ID 里那一段（随机给的、老用户的 lin）不看规矩，和服务器一样。
    func isWellFormed(_ name: String) -> Bool {
        name == session?.userID.localpart || Username.isWellFormed(name)
    }

    /// 改之前先问行不行：被人用了、是保留的、没到时间都抛错。
    func check(_ name: String) async throws {
        _ = try await matrix.changeUsername(to: name, onlyChecking: true)
    }

    func change(to name: String) async throws {
        guard let asking = session else { throw MatrixAccountError.invalidToken }
        let changed = try await matrix.changeUsername(to: name, onlyChecking: false)
        guard session == asking else { return }
        keep(changed, for: asking)
    }
}
