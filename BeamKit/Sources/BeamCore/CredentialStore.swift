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

    public init(service: String = "io.awe0.beam", account: String = "matrix-session") {
        self.service = service
        self.account = account
    }

    public struct Failure: Error, Equatable {
        public let status: OSStatus
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func load() throws -> MatrixCredentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(MatrixCredentials.self, from: data)
    }

    public func save(_ credentials: MatrixCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let added = SecItemAdd(baseQuery.merging(attributes) { $1 } as CFDictionary, nil)
            guard added == errSecSuccess else { throw Failure(status: added) }
        } else if status != errSecSuccess {
            throw Failure(status: status)
        }
    }

    public func clear() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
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
