import BeamCore
import Foundation
import Synchronization
import Testing
@testable import BeamMatrix

/// 通知扩展解到一半，主程序退出登录、删了库（#188、#190）。
/// 这里只核对扩展这边的约定；两个进程真的同时碰 SQLite 要在真机上看。
@Suite struct NotificationRaceTests {
    private struct KeychainFailure: Error {}

    /// 第二次开始读不出来（钥匙串一时出错）。
    private final class FlakyStore: CredentialStore {
        private let reads = Mutex(0)
        private let credentials: MatrixCredentials
        init(_ credentials: MatrixCredentials) { self.credentials = credentials }

        func load() throws -> MatrixCredentials? {
            let read = reads.withLock { reads in
                reads += 1
                return reads
            }
            guard read == 1 else { throw KeychainFailure() }
            return credentials
        }
        func save(_ credentials: MatrixCredentials) throws {}
        func clear() throws {}
    }

    private let secret = NotificationText(title: "小林", body: "晚上见")

    private func credentials(device: String = "DEV1", token: String = "token-1") throws -> MatrixCredentials {
        MatrixCredentials(
            userID: "@lin:beam.example.com", deviceID: device,
            homeserver: try #require(URL(string: "https://beam.example.com")), accessToken: token)
    }

    /// - Parameter during: 解密的半路上主程序做了什么。
    private func run(
        _ store: any CredentialStore, during: () throws -> Void = {}
    ) async -> (text: NotificationText?, removed: [String]) {
        var removed: [String] = []
        let text = await NotificationDecryptor.guarded(store: store, removeStore: { removed.append($0) }) { _ in
            await Task.yield()
            try? during()
            return secret
        }
        return (text, removed)
    }

    @Test func stillSignedInShowsTheMessage() async throws {
        let result = await run(InMemoryCredentialStore(try credentials()))
        #expect(result.text == secret)
        #expect(result.removed.isEmpty)
    }

    /// 主程序刷新了令牌：还是同一个库，照常显示。
    @Test func refreshedTokenIsTheSameSession() async throws {
        let store = InMemoryCredentialStore(try credentials())
        let renewed = try credentials(token: "token-2")
        let result = await run(store) { try store.save(renewed) }
        #expect(result.text == secret)
        #expect(result.removed.isEmpty)
    }

    @Test func signedOutDropsTheTextAndTheRecreatedStore() async throws {
        let old = try credentials()
        let store = InMemoryCredentialStore(old)
        let result = await run(store) { try store.clear() }
        #expect(result.text == nil)
        #expect(result.removed == [old.localStoreFolder])
    }

    /// 退出后马上登录了别的：只删旧的那个库，新的不碰。
    @Test func anotherSessionKeepsItsStore() async throws {
        let old = try credentials()
        let new = try credentials(device: "DEV2")
        let store = InMemoryCredentialStore(old)
        let result = await run(store) { try store.save(new) }
        #expect(result.text == nil)
        #expect(result.removed == [old.localStoreFolder])
        #expect(old.localStoreFolder != new.localStoreFolder)
    }

    /// 钥匙串一时读不出来不等于退出了：不显示内容，但不能删库。
    @Test func unreadableKeychainNeverDeletes() async throws {
        let result = await run(FlakyStore(try credentials()))
        #expect(result.text == nil)
        #expect(result.removed.isEmpty)
    }

    @Test func signedOutFromTheStartDoesNothing() async throws {
        var decrypted = false
        let text = await NotificationDecryptor.guarded(store: InMemoryCredentialStore(), removeStore: { _ in }) { _ in
            decrypted = true
            return secret
        }
        #expect(text == nil)
        #expect(!decrypted)
    }

    /// 头像慢了不等：到时间就不带头像，晚到的结果丢掉。
    @Test func slowAvatarIsDropped() async {
        let late = await NotificationDecryptor.limited(to: .milliseconds(20)) { () async -> Int? in
            try? await Task.sleep(for: .milliseconds(400))
            return 1
        }
        #expect(late == nil)
        let ready = await NotificationDecryptor.limited(to: .seconds(20)) { () async -> Int? in 2 }
        #expect(ready == 2)
    }
}
