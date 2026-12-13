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
public final class CredentialVault: Sendable {
    private let store: any CredentialStore
    private let state: Mutex<MatrixCredentials?>

    public init(store: any CredentialStore, current: MatrixCredentials?) {
        self.store = store
        state = Mutex(current)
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
    /// - Returns: 钥匙串有没有存成功。
    @discardableResult
    public func renew(_ credentials: MatrixCredentials) -> Bool {
        state.withLock { current in
            current = credentials
            return (try? store.save(credentials)) != nil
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
            current = updated
            // 锁里写：两次刷新挨得很近时，钥匙串里留下的一定是后一次的。
            try? store.save(updated)
            return true
        }
    }

    /// 清掉内存和钥匙串。钥匙串删不掉时抛错（内存里已经清了）。
    public func clear() throws {
        try state.withLock { current in
            current = nil
            try store.clear()
        }
    }
}
