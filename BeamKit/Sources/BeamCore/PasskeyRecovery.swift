import CryptoKit
import Foundation
import Security

/// 通行密钥保存和找回聊天恢复密码（docs/M4.md 四）。
///
/// 做法：只在本机用通行密钥的 PRF 扩展算出一把对称钥匙，经 HKDF-SHA256 派生 AES-256-GCM 密钥，
/// 把 48 位恢复密码加密包成 `sealed_box` 存进 Matrix 账号数据 `io.awe0.beam.passkey_recovery`。
/// 认证附加数据（AAD）绑定用途、版本、RP ID、Matrix 用户 ID、凭据 ID、当前 4S 密钥 ID；
/// PRF 输出、派生钥匙和明文恢复密码都不落盘、不进日志。
public enum PasskeyRecovery {
    /// RP ID 固定为 beam.awe0.com（`/.well-known/apple-app-site-association` 写在这里，自托管用户也共用）。
    public static let relyingPartyID = "beam.awe0.com" // l10n: 不翻
    /// Matrix 账号数据类型。
    public static let accountDataType = "io.awe0.beam.passkey_recovery" // l10n: 不翻
    /// Matrix Secret Storage 当前默认密钥 ID 所在的账号数据类型。
    public static let defaultSecretStorageKeyType = "m.secret_storage.default_key" // l10n: 不翻
    public static let version = 1
    public static let maxRecords = 5
    public static let saltByteCount = 32

    private static let hkdfInfo = Data("io.awe0.beam.passkey_recovery.v1".utf8) // l10n: 不翻
    private static let aadPurpose = Data("io.awe0.beam.passkey_recovery".utf8) // l10n: 不翻

    public static func randomBytes(count: Int = saltByteCount) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw PasskeyRecoveryError.randomFailed }
        return data
    }

    /// 用通行密钥 PRF 输出加密恢复密码，得到可写进账号数据的一条记录。
    public static func seal(
        recoveryKey: String,
        prfKey: SymmetricKey,
        salt: Data,
        userID: String,
        credentialID: Data,
        secretStorageKeyID: String,
        createdAt: Date = Date()
    ) throws -> PasskeyRecoveryRecord {
        let normalized = RecoveryKeyFormat.grouped(recoveryKey)
        guard !normalized.isEmpty, !secretStorageKeyID.isEmpty, !credentialID.isEmpty, salt.count >= 16 else {
            throw PasskeyRecoveryError.invalidInput
        }
        let key = deriveKey(prfKey: prfKey, salt: salt)
        let aad = authenticatedData(
            version: version,
            rpID: relyingPartyID,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: secretStorageKeyID
        )
        let sealed = try AES.GCM.seal(Data(normalized.utf8), using: key, authenticating: aad)
        guard let combined = sealed.combined else { throw PasskeyRecoveryError.sealFailed }
        return PasskeyRecoveryRecord(
            version: version,
            credentialID: credentialID,
            salt: salt,
            secretStorageKeyID: secretStorageKeyID,
            sealedBox: combined,
            createdAt: Int64((createdAt.timeIntervalSince1970 * 1000).rounded())
        )
    }

    /// 用通行密钥 PRF 输出解开账号数据里的记录，还原出聊天恢复密码。
    public static func open(
        record: PasskeyRecoveryRecord,
        prfKey: SymmetricKey,
        userID: String,
        expectedSecretStorageKeyID: String?
    ) throws -> String {
        guard record.version == version else { throw PasskeyRecoveryError.unsupportedVersion }
        if let expected = expectedSecretStorageKeyID, !expected.isEmpty, record.secretStorageKeyID != expected {
            throw PasskeyRecoveryError.recoveryKeyRotated
        }
        let key = deriveKey(prfKey: prfKey, salt: record.salt)
        let aad = authenticatedData(
            version: record.version,
            rpID: relyingPartyID,
            userID: userID,
            credentialID: record.credentialID,
            secretStorageKeyID: record.secretStorageKeyID
        )
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(combined: record.sealedBox)
        } catch {
            throw PasskeyRecoveryError.corruptedRecord
        }
        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw PasskeyRecoveryError.corruptedRecord
        }
        guard let recoveryKey = String(data: plaintext, encoding: .utf8), !recoveryKey.isEmpty else {
            throw PasskeyRecoveryError.corruptedRecord
        }
        return recoveryKey
    }

    private static func deriveKey(prfKey: SymmetricKey, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: prfKey,
            salt: salt,
            info: hkdfInfo,
            outputByteCount: 32
        )
    }

    /// 按“4 字节大端长度 + 内容”拼 AAD，各字段边界不会互相撞上。
    static func authenticatedData(
        version: Int,
        rpID: String,
        userID: String,
        credentialID: Data,
        secretStorageKeyID: String
    ) -> Data {
        let fields: [Data] = [
            aadPurpose,
            Data(String(version).utf8),
            Data(rpID.utf8),
            Data(userID.utf8),
            credentialID,
            Data(secretStorageKeyID.utf8),
        ]
        var out = Data()
        for field in fields {
            var length = UInt32(field.count).bigEndian
            withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
            out.append(field)
        }
        return out
    }
}

/// 存进 Matrix 账号数据 `io.awe0.beam.passkey_recovery` 的单条记录。
public struct PasskeyRecoveryRecord: Sendable, Equatable, Codable, Identifiable {
    public var version: Int
    public var credentialID: Data
    public var salt: Data
    public var secretStorageKeyID: String
    public var sealedBox: Data
    public var createdAt: Int64

    public var id: Data { credentialID }

    enum CodingKeys: String, CodingKey {
        case version
        case credentialID = "credential_id"
        case salt
        case secretStorageKeyID = "secret_storage_key_id"
        case sealedBox = "sealed_box"
        case createdAt = "created_at"
    }

    public init(
        version: Int = PasskeyRecovery.version,
        credentialID: Data,
        salt: Data,
        secretStorageKeyID: String,
        sealedBox: Data,
        createdAt: Int64
    ) {
        self.version = version
        self.credentialID = credentialID
        self.salt = salt
        self.secretStorageKeyID = secretStorageKeyID
        self.sealedBox = sealedBox
        self.createdAt = createdAt
    }
}

/// `io.awe0.beam.passkey_recovery` 账号数据的顶层结构（最多保留 5 条）。
public struct PasskeyRecoveryStore: Sendable, Equatable, Codable {
    public var version: Int
    public var records: [PasskeyRecoveryRecord]

    public init(version: Int = PasskeyRecovery.version, records: [PasskeyRecoveryRecord] = []) {
        self.version = version
        self.records = records
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? PasskeyRecovery.version
        records = try container.decodeIfPresent([PasskeyRecoveryRecord].self, forKey: .records) ?? []
    }

    /// 合并一条新记录：丢掉已过期（对应旧 4S 密钥 ID）和同凭据 ID 的旧条目，按创建时间最多保留 5 条。
    /// 新的这条一定留着：这台设备的钟慢了，按时间排它可能是最老的，不能把刚存的挤掉。
    public func adding(_ record: PasskeyRecoveryRecord, currentKeyID: String? = nil) -> PasskeyRecoveryStore {
        let keyID = currentKeyID ?? record.secretStorageKeyID
        var kept = records.filter {
            $0.version == PasskeyRecovery.version
                && $0.secretStorageKeyID == keyID
                && $0.credentialID != record.credentialID
        }
        if kept.count >= PasskeyRecovery.maxRecords {
            kept.sort { $0.createdAt < $1.createdAt }
            kept = Array(kept.suffix(PasskeyRecovery.maxRecords - 1))
        }
        kept.append(record)
        return PasskeyRecoveryStore(version: PasskeyRecovery.version, records: kept)
    }

    /// 挑出和当前 4S 密钥 ID 对得上的可用记录。
    public func matching(keyID: String?) -> [PasskeyRecoveryRecord] {
        records.filter { record in
            guard record.version == PasskeyRecovery.version else { return false }
            if let keyID, !keyID.isEmpty { return record.secretStorageKeyID == keyID }
            return true
        }
    }
}

/// 往服务器的通行密钥记录里加、删（#182）。
///
/// 所有设备共用一条账号数据，Matrix 又没有“没变过才写”的条件写：两台设备同时读、各自改、先后写回，后写的会盖掉先写的。
/// 所以每台设备负责自己那条：写完等一会儿再读一遍，不在了就在最新的上面重新合并再写。等的时间要比别的设备“读完到写回”
/// 长，那样盖掉它的那次写已经落地，看得到。别的设备慢过这段时间的极少数情况仍然挡不住（服务器没给办法）。
public enum PasskeyRecoverySync {
    /// 写完隔多久再核对。读完到写回只差一次请求，正常几十到几百毫秒。
    public static let settleTime = Duration.milliseconds(1500)
    static let maxSaves = 4

    /// 存一条新记录，确认它留在服务器上了才返回（返回服务器上最新的）。
    /// 期间恢复密码换了（4S 密钥 ID 变了）抛 `.recoveryKeyRotated`；反复被盖掉抛 `.saveConflict`。
    public static func add(
        _ record: PasskeyRecoveryRecord,
        isolation: isolated (any Actor)? = #isolation,
        currentKeyID: () async throws -> String?,
        load: () async throws -> PasskeyRecoveryStore?,
        save: (PasskeyRecoveryStore) async throws -> Void,
        settle: () async throws -> Void = { try await Task.sleep(for: PasskeyRecoverySync.settleTime) }
    ) async throws -> PasskeyRecoveryStore {
        var saved: PasskeyRecoveryStore?
        for attempt in 0...maxSaves {
            let latest: PasskeyRecoveryStore
            do {
                guard try await currentKeyID() == record.secretStorageKeyID else { throw PasskeyRecoveryError.recoveryKeyRotated }
                latest = try await load() ?? PasskeyRecoveryStore()
            } catch let error as PasskeyRecoveryError {
                throw error
            } catch let error as CancellationError {
                throw error
            } catch {
                // 已经写成功了，只是核对时断网：不能说没存上。
                guard let saved else { throw error }
                return saved
            }
            if saved != nil, latest.records.contains(record) { return latest }
            guard attempt < maxSaves else { break }
            let merged = latest.adding(record, currentKeyID: record.secretStorageKeyID)
            try await save(merged)
            saved = merged
            try await settle()
        }
        throw PasskeyRecoveryError.saveConflict
    }

    /// 清掉换恢复密码之前的旧记录。只删读到当前密钥 ID 之前就在、而且对不上的那几条，写回前再读一次最新的，
    /// 别的设备刚加的（包括刚换了恢复密码、用新密钥 ID 存的）都留着。
    public static func removeStale(
        isolation: isolated (any Actor)? = #isolation,
        currentKeyID: () async throws -> String?,
        load: () async throws -> PasskeyRecoveryStore?,
        save: (PasskeyRecoveryStore) async throws -> Void
    ) async throws {
        guard let seen = try await load(), !seen.records.isEmpty,
              let keyID = try await currentKeyID(), !keyID.isEmpty else { return }
        let stale = seen.records.filter { $0.secretStorageKeyID != keyID }
        guard !stale.isEmpty, let latest = try await load() else { return }
        let kept = latest.records.filter { !stale.contains($0) }
        guard kept.count != latest.records.count else { return }
        try await save(PasskeyRecoveryStore(version: latest.version, records: kept))
    }
}

public enum PasskeyRecoveryError: Error, Sendable, Equatable, UserFacingError {
    case invalidInput
    case randomFailed
    case sealFailed
    case unsupportedVersion
    case recoveryKeyRotated
    case corruptedRecord
    case missingSecretStorageKey
    /// 别的设备同时在改，反复被盖掉，没存上。
    case saveConflict

    public var errorDescription: String? {
        switch self {
        case .invalidInput, .randomFailed, .sealFailed:
            localized("没能用通行密钥加密聊天备份，请稍后再试。")
        case .unsupportedVersion:
            localized("这份通行密钥记录是更新版本的 Beam 保存的，请更新 App 后再试。")
        case .recoveryKeyRotated:
            localized("通行密钥已重置过，这把旧通行密钥不能再用了。请改用新的通行密钥或在已登录的其他设备上验证。")
        case .corruptedRecord:
            localized("解不开这份通行密钥记录，可能与当前账号不匹配，请用另一把通行密钥或在已登录的其他设备上验证。")
        case .missingSecretStorageKey:
            localized("还没读到聊天备份的加密标识，稍后再试。")
        case .saveConflict:
            localized("另一台设备也在改通行密钥记录，这次没存上，请稍后再试。")
        }
    }
}
