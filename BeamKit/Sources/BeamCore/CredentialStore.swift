import Foundation
import Security
import Synchronization

/// 存登录凭据（服务器、用户 ID、设备 ID、访问令牌）的地方。不存密码。
public protocol CredentialStore: Sendable {
    func load() throws -> MatrixCredentials?
    func save(_ credentials: MatrixCredentials) throws
    func clear() throws
}

/// 存在系统钥匙串里（通用密码项）。首次解锁之后就能读（`AfterFirstUnlock`），
/// 后台收消息也用得上；不跟 iCloud 同步，不随备份迁到别的设备。
public struct KeychainCredentialStore: CredentialStore {
    public let service: String
    public let account: String
    /// 写明的钥匙串访问组（共享的那个，见 `SharedContainer`）。nil：读的时候搜 App 能访问的所有组，
    /// 删的时候删所有组里的，新存的进 App 默认的组。
    public let accessGroup: String?

    public init(service: String = "io.awe0.beam", account: String = "matrix-session", accessGroup: String? = nil) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    public struct Failure: Error, Equatable {
        public let status: OSStatus
    }

    private func baseQuery(dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    /// 先用数据保护钥匙串（和 iOS 一样）。Mac 免签的包没有钥匙串权限，会报 -34018
    /// （errSecMissingEntitlement），这时退回传统的登录钥匙串。
    private func perform(_ operation: ([String: Any]) -> OSStatus) -> OSStatus {
        let status = operation(baseQuery(dataProtection: true))
        #if os(macOS)
        if status == errSecMissingEntitlement { return operation(baseQuery(dataProtection: false)) }
        #endif
        return status
    }

    public func load() throws -> MatrixCredentials? {
        var data: Data?
        let status = perform { base in
            var query = base
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            data = item as? Data
            return status
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw Failure(status: status) }
        return try JSONDecoder().decode(MatrixCredentials.self, from: data)
    }

    /// 连同它实际所在的访问组一起读（挪到共享访问组时要知道旧的在哪个组）。
    func loadWithAccessGroup() throws -> (credentials: MatrixCredentials, accessGroup: String?)? {
        var found: [String: Any]?
        let status = perform { base in
            var query = base
            query[kSecReturnData as String] = true
            query[kSecReturnAttributes as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            found = item as? [String: Any]
            return status
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let found, let data = found[kSecValueData as String] as? Data else {
            throw Failure(status: status)
        }
        let credentials = try JSONDecoder().decode(MatrixCredentials.self, from: data)
        return (credentials, found[kSecAttrAccessGroup as String] as? String)
    }

    public func save(_ credentials: MatrixCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = perform { base in
            let status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
            guard status == errSecItemNotFound else { return status }
            return SecItemAdd(base.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    public func clear() throws {
        let status = perform { SecItemDelete($0 as CFDictionary) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// 只存在内存里：单元测试和 UI 测试用。
public final class InMemoryCredentialStore: CredentialStore {
    private let stored: Mutex<MatrixCredentials?>

    public init(_ credentials: MatrixCredentials? = nil) {
        stored = Mutex(credentials)
    }

    public func load() throws -> MatrixCredentials? { stored.withLock { $0 } }
    public func save(_ credentials: MatrixCredentials) throws { stored.withLock { $0 = credentials } }
    public func clear() throws { stored.withLock { $0 = nil } }
}
