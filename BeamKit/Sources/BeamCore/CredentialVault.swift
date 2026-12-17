import CryptoKit
import Foundation
import Synchronization

/// 本机凭据唯一的读写口：内存里最新的一份 + 钥匙串。
///
/// 账号层（`RESTMatrixSession`）和 SDK 刷新令牌的回调（BeamMatrix 里的 session delegate）都经过它，
/// 保证任何时候读到的都是最新的令牌：
/// - 扫码登录（OAuth）的 refresh token 用一次就作废，旧的再拿去刷新，服务器会把整台设备删掉
///   （tuwunel 默认 `refresh_token_reuse_revoke = true`）。所以 SDK 换了新令牌，先改内存再写钥匙串；
///   钥匙串写失败也照样用内存里的新令牌，绝不退回旧的。
/// - SDK 回调里只有令牌，没有数据库密钥和目录名：合并时保留这两项，不然下次就打不开本机的库。
/// - 新令牌没存进钥匙串：在钥匙串之外（UserDefaults）记一笔“哪台设备的令牌没存上”，回到前台时重试；
///   一直没存上、App 被关掉，下次启动看到这笔记录就不拿钥匙串里的旧令牌恢复（见 `RESTMatrixSession.init`）。
public final class CredentialVault: Sendable {
    private let store: any CredentialStore
    private let state: Mutex<MatrixCredentials?>
    private let marker: UnsavedTokensMarker

    public init(store: any CredentialStore, current: MatrixCredentials?, defaults: UserDefaults = SharedContainer.defaults) {
        self.store = store
        state = Mutex(current)
        marker = UnsavedTokensMarker(defaults: defaults)
    }

    /// 有没有没存进钥匙串的新令牌。
    public var hasUnsavedTokens: Bool {
        state.withLock { current in current.map(marker.matches) ?? false }
    }

    /// 回到前台等时机：把没存上的新令牌再存一次。
    /// - Returns: 现在钥匙串里是不是最新的。
    @discardableResult
    public func retryPendingSave() -> Bool {
        state.withLock { current in
            guard let current, marker.matches(current) else { return true }
            guard (try? store.save(current)) != nil else { return false }
            marker.clear()
            return true
        }
    }

    public var current: MatrixCredentials? {
        state.withLock { $0 }
    }

    /// 新登录的凭据：先存进钥匙串，存不进去抛错、不生效。
    public func replace(with credentials: MatrixCredentials) throws {
        try state.withLock { current in
            try store.save(credentials)
            current = credentials
        }
    }

    /// 换了令牌、但设备没变（重新输入密码）：存不进钥匙串也要用新的（旧令牌已经作废）。
    /// 存不进去和刷新令牌一样记一笔，回到前台重试；一直没存上就被关掉，下次启动钥匙串里是作废的旧令牌，
    /// 服务器说它失效时按软退出处理（再输一次密码），不当成彻底失效删库（#69）。
    /// - Returns: 钥匙串有没有存成功。
    @discardableResult
    public func renew(_ credentials: MatrixCredentials) -> Bool {
        state.withLock { current in
            current = credentials
            if (try? store.save(credentials)) != nil {
                marker.clear()
                return true
            }
            marker.set(credentials)
            return false
        }
    }

    /// SDK 刷新了令牌。只认同一个账号、同一台设备；数据库密钥、目录名沿用。
    /// - Returns: 是否认了这次更新（已经退出或换了账号时不认）。
    @discardableResult
    public func refreshTokens(
        userID: String, deviceID: String, accessToken: String, refreshToken: String?, oauthData: String?
    ) -> Bool {
        state.withLock { current in
            guard var updated = current, updated.userID == userID, updated.deviceID == deviceID else { return false }
            updated.accessToken = accessToken
            updated.refreshToken = refreshToken
            if let oauthData { updated.oauthData = oauthData }
            // 没变（SDK 启动时把现有会话原样过一遍）：已经存过了，不重写，也不因为重写失败把好好的凭据标成没存上。
            // 之前有没存上的记录时照样再存一次，存上了就清掉记录。
            if updated == current, !marker.matches(updated) { return true }
            current = updated
            // 锁里写：两次刷新挨得很近时，钥匙串里留下的一定是后一次的。
            // 存不进去：记一笔（钥匙串里那份已经作废），之后重试；重启时看到记录不拿旧的恢复。
            if (try? store.save(updated)) != nil {
                marker.clear()
            } else {
                marker.set(updated)
            }
            return true
        }
    }

    /// 清掉内存和钥匙串。钥匙串删不掉时抛错（内存里已经清了）。
    public func clear() throws {
        try state.withLock { current in
            current = nil
            marker.clear()
            try store.clear()
        }
    }

    /// 钥匙串上次读不出来、这次读出来了：接着用。
    func restore(_ credentials: MatrixCredentials) {
        state.withLock { $0 = credentials }
    }
}

/// “这台设备的新令牌没存进钥匙串”的记录，存在钥匙串之外。记账号、设备和新访问令牌的指纹（SHA-256 前 8 字节），
/// 不记令牌本身。UserDefaults 本身线程安全。
///
/// 两种比法（#69 Codex 审查）：
/// - `matches`：手上的就是没存上的那份新令牌（回到前台重试存它）。重启后手上是钥匙串里的旧令牌，不算，
///   不然会把旧令牌“重试存进去”再清掉记录，失效时就认不出来、走删库。
/// - `matchesDevice`：同一个账号的同一台设备有新令牌没存上（重启后判断钥匙串里的是不是作废的旧令牌）。
struct UnsavedTokensMarker: @unchecked Sendable {
    let defaults: UserDefaults
    static let key = "credentials.unsavedTokens"

    func matches(_ credentials: MatrixCredentials) -> Bool {
        defaults.string(forKey: Self.key) == Self.value(credentials)
    }

    func matchesDevice(_ credentials: MatrixCredentials) -> Bool {
        guard let saved = defaults.string(forKey: Self.key) else { return false }
        let device = Self.device(credentials)
        // 旧版本只记了账号和设备。
        return saved == device || saved.hasPrefix(device + "|")
    }

    func set(_ credentials: MatrixCredentials) {
        defaults.set(Self.value(credentials), forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }

    private static func device(_ credentials: MatrixCredentials) -> String {
        "\(credentials.userID)|\(credentials.deviceID)"
    }

    private static func value(_ credentials: MatrixCredentials) -> String {
        let digest = SHA256.hash(data: Data(credentials.accessToken.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return device(credentials) + "|" + digest
    }
}
