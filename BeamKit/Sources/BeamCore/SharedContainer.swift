import Foundation

/// 主程序和通知扩展共用的地方：App Group `group.io.awe0.beam`（docs/M4.md）。
///
/// 免签包（用第三方证书重签，没有这个 App Group）和 Mac 版拿不到：`url` 是 nil，聊天库、设置、
/// 钥匙串都照旧放在 App 自己那里，也不注册推送。
public enum SharedContainer {
    public static let groupID = "group.io.awe0.beam"

    /// 共享容器的根目录；没签上 App Group 是 nil。
    public static let url: URL? = {
        #if os(iOS)
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
        #else
        nil
        #endif
    }()

    /// 有共享容器就用共享的 UserDefaults（通知扩展也要读：登录状态的记号、应用锁开关、同步方式），
    /// 第一次用时把以前存在 App 自己那份里的这几项挪过来；没有就是 `.standard`。
    nonisolated(unsafe) public static let defaults: UserDefaults = {
        guard url != nil, let shared = UserDefaults(suiteName: groupID) else { return .standard }
        // 只由主程序挪：通知扩展自己那份是空的，它要是先挪了，会记下“挪过了”，主程序的旧设置就再也挪不过来。
        if Bundle.main.bundleURL.pathExtension != "appex" {
            moveSettings(from: .standard, to: shared)
        }
        return shared
    }()

    /// 挪进共享 UserDefaults 的键。
    static let movedKeys: Set<String> = [
        "credentials.unsavedTokens",
        "credentials.pendingClear",
        "credentials.abandonedStoreFolders",
        "appLockEnabled",
    ]
    static let movedPrefixes = ["slidingSyncVersion."]
    static let movedMarker = "sharedDefaults.moved"

    /// 只挪一次。新地方已经有的不覆盖（说明是挪过以后写的，更新）。
    static func moveSettings(from old: UserDefaults, to new: UserDefaults) {
        guard !new.bool(forKey: movedMarker) else { return }
        for (key, value) in old.dictionaryRepresentation()
        where movedKeys.contains(key) || movedPrefixes.contains(where: key.hasPrefix) {
            if new.object(forKey: key) == nil { new.set(value, forKey: key) }
            old.removeObject(forKey: key)
        }
        new.set(true, forKey: movedMarker)
    }

    /// 登录凭据存哪：有共享容器就存进共享的钥匙串访问组（通知扩展读得到），顺手把旧的挪过去。
    public static func credentialStore() -> any CredentialStore {
        guard url != nil else { return KeychainCredentialStore() }
        return SharedKeychainCredentialStore(
            shared: KeychainCredentialStore(accessGroup: groupID),
            anyGroup: KeychainCredentialStore()
        )
    }
}

/// 存在共享钥匙串访问组（App Group 名也是钥匙串访问组）里的凭据。
///
/// 以前的凭据存在 App 默认的访问组。挪的时候读、写、删都写明访问组：不写访问组的查询会搜 App 能访问的
/// 所有组，删旧的时候会连刚写进共享组的一起删掉（docs/M4.md，Codex 审查）。中途被杀了下次接着挪。
struct SharedKeychainCredentialStore: CredentialStore {
    /// 写明了共享访问组。
    let shared: KeychainCredentialStore
    /// 没写访问组：读的时候搜所有组（找旧的），删的时候删所有组（退出登录）。
    let anyGroup: KeychainCredentialStore

    func load() throws -> MatrixCredentials? {
        if let credentials = try shared.load() { return credentials }
        guard let found = try anyGroup.loadWithAccessGroup(), let group = found.accessGroup,
              group != shared.accessGroup else { return nil }
        let legacy = found.credentials
        // 写进共享组，读回来一样才删旧的（只删旧的那个组）；哪一步不成都先用旧的，下次再挪。
        guard (try? shared.save(legacy)) != nil, (try? shared.load()) == legacy else { return legacy }
        try? KeychainCredentialStore(service: anyGroup.service, account: anyGroup.account, accessGroup: group).clear()
        return legacy
    }

    func save(_ credentials: MatrixCredentials) throws {
        try shared.save(credentials)
    }

    /// 退出登录：所有组里的都删（共享组的、没挪成的旧的）。
    func clear() throws {
        try anyGroup.clear()
    }
}
