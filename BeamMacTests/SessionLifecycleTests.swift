import BeamCore
import Foundation
import Synchronization
import Testing
@testable import Beam

extension AppTests {
    /// 认证误报后重建聊天服务（#184），退出、失效、注销时的先后（#188）。
    @Suite @MainActor struct SessionLifecycle {
        nonisolated private static let uia = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1"}"#
        nonisolated private static let whoami = "GET /_matrix/client/v3/account/whoami"
        nonisolated private static let tokenOK: StubServer.Handler = { route, _ in
            route == whoami ? (200, #"{"user_id":"@lin:beam.example.com"}"#) : (404, #"{"errcode":"M_NOT_FOUND"}"#)
        }

        /// 一个登录着的 App：凭据在内存里，网络走桩，聊天服务是假的。
        @MainActor private final class Harness {
            struct Snapshot: Equatable {
                let event: FakeChatService.Event
                /// 那一刻推送记号还在不在、凭据还在不在。
                let hasPushSession: Bool
                let hasCredentials: Bool
            }

            /// 从聊天服务的回调里记，不在主线程。
            final class Log: Sendable {
                private let entries = Mutex<[Snapshot]>([])
                var all: [Snapshot] { entries.withLock { $0 } }
                func add(_ snapshot: Snapshot) { entries.withLock { $0.append(snapshot) } }
            }

            let log = Log()
            let store: InMemoryCredentialStore
            private(set) var services: [FakeChatService] = []
            private(set) var app: AppModel!

            init(pinGate: TestGate = TestGate(isOpen: true), failsPinning: Bool = false, _ handler: @escaping StubServer.Handler) throws {
                let name = "BeamMacTests-\(UUID().uuidString)"
                // UserDefaults 本身线程安全，只是没标 Sendable。
                nonisolated(unsafe) let defaults = try #require(UserDefaults(suiteName: name))
                defaults.removePersistentDomain(forName: name)
                let store = InMemoryCredentialStore(MatrixCredentials(
                    userID: "@lin:beam.example.com", deviceID: "DEV1",
                    homeserver: try #require(URL(string: "https://beam.example.com")), accessToken: "token-1",
                    storeKey: Data(repeating: 1, count: 32)))
                self.store = store
                let session = RESTMatrixSession(
                    store: store, deviceName: "Beam Mac", client: StubServer.client(handler), defaults: defaults)
                app = AppModel(matrix: session) { [weak self, log] _, _ in
                    let service = FakeChatService(pinGate: pinGate, failsPinning: failsPinning) { event in
                        log.add(Snapshot(
                            event: event, hasPushSession: PushSession.current() != nil,
                            hasCredentials: (try? store.load()) != nil))
                    }
                    self?.services.append(service)
                    return service
                }
            }

            /// 等到第 `count` 个聊天服务建好、开始同步。没有任何前台窗口。
            func started(_ count: Int) async -> Bool {
                await eventually { self.services.count == count && self.services[count - 1].events.contains(.start) }
            }
        }

        // MARK: 认证误报（#184）

        /// 窗口全关了（没有前台窗口）时 SDK 误报令牌失效：服务器说令牌有效，要重建、接着同步。
        @Test func falseAuthErrorWithoutWindowsRebuildsTheService() async throws {
            let harness = try Harness(Self.tokenOK)
            #expect(await harness.started(1))
            let first = harness.services[0]
            first.failAuth()
            #expect(await harness.started(2))
            #expect(first.events.contains(.close))
            #expect(harness.app.chat === harness.services[1])
            // 本地通知靠聊天列表的订阅。
            #expect(await eventually { harness.services[1].roomSubscriptions == 1 })
            #expect(!harness.app.needsPassword)
            #expect(harness.app.session != nil)
        }

        /// 休眠时误报：不提前开同步，网络变化也不开，醒来才重建。
        @Test func falseAuthErrorWhileAsleepWaitsForWake() async throws {
            let harness = try Harness(Self.tokenOK)
            #expect(await harness.started(1))
            await harness.app.macWillSleep()
            harness.services[0].failAuth()
            #expect(await eventually { harness.app.chat == nil })
            NotificationCenter.default.post(name: NetworkStatus.didReconnect, object: nil)
            await settle()
            #expect(harness.services.count == 1)
            #expect(harness.app.chat == nil)

            await harness.app.macDidWake()
            #expect(await harness.started(2))
            #expect(harness.app.chat === harness.services[1])
        }

        /// 窗口全关着时网络恢复：接着同步，用原来的服务，不另建。
        @Test func reconnectingNetworkKeepsSyncingWithoutWindows() async throws {
            let harness = try Harness(Self.tokenOK)
            #expect(await harness.started(1))
            NotificationCenter.default.post(name: NetworkStatus.didReconnect, object: nil)
            #expect(await eventually { harness.services[0].events.filter { $0 == .start }.count >= 2 })
            #expect(harness.services.count == 1)
        }

        // MARK: 退出、失效、注销（#188）

        /// 停聊天之前推送记号就没了，删库之前凭据也没了：通知扩展靠这个先后认出“已经退出了”。
        private func expectCleanedUpInOrder(_ harness: Harness, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let stop = try #require(harness.log.all.last { $0.event == .stop }, sourceLocation: sourceLocation)
            let wipe = try #require(harness.log.all.last { $0.event == .wipe }, sourceLocation: sourceLocation)
            #expect(!stop.hasPushSession, sourceLocation: sourceLocation)
            #expect(!wipe.hasPushSession, sourceLocation: sourceLocation)
            #expect(!wipe.hasCredentials, sourceLocation: sourceLocation)
            #expect(harness.services[0].events.suffix(2) == [.stop, .wipe], sourceLocation: sourceLocation)
            #expect(PushSession.current() == nil, sourceLocation: sourceLocation)
            #expect(harness.app.session == nil, sourceLocation: sourceLocation)
            #expect(harness.app.chat == nil, sourceLocation: sourceLocation)
        }

        @Test func signingOutInvalidatesNotificationsFirst() async throws {
            let harness = try Harness { route, body in
                route == "POST /_matrix/client/v3/logout" ? (200, "{}") : Self.tokenOK(route, body)
            }
            #expect(await harness.started(1))
            #expect(PushSession.current() != nil)
            await harness.app.signOut()
            try expectCleanedUpInOrder(harness)
            #expect(harness.app.signInNotice == nil)
        }

        /// 令牌真的失效了：SDK 报错 → 服务器确认 → 清干净、退回登录页，不重建。
        @Test func expiredTokenCleansUpInTheSameOrder() async throws {
            let harness = try Harness { route, _ in
                route == Self.whoami ? (401, #"{"errcode":"M_UNKNOWN_TOKEN","error":"Unknown access token."}"#) : (404, "{}")
            }
            #expect(await harness.started(1))
            harness.services[0].failAuth()
            #expect(await eventually { harness.app.session == nil })
            try expectCleanedUpInOrder(harness)
            #expect(harness.services.count == 1)
            #expect(harness.app.signInNotice != nil)
        }

        @Test func deactivatingCleansUpInTheSameOrder() async throws {
            let harness = try Harness { route, body in
                switch route {
                case "POST /_matrix/client/v3/delete_devices", "POST /_matrix/client/v3/account/deactivate":
                    body.contains(#""auth""#) ? (200, "{}") : (401, Self.uia)
                default: Self.tokenOK(route, body)
                }
            }
            #expect(await harness.started(1))
            try await harness.app.deactivateAccount(password: "pw-1")
            try expectCleanedUpInOrder(harness)
        }

        /// 密码不对，没注销成：什么都不能动，通知照常认得出。
        @Test func refusedDeactivationChangesNothing() async throws {
            let refused = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-1","errcode":"M_FORBIDDEN","error":"Invalid username or password."}"#
            let harness = try Harness { route, body in
                route == "POST /_matrix/client/v3/delete_devices"
                    ? (401, body.contains(#""auth""#) ? refused : Self.uia)
                    : Self.tokenOK(route, body)
            }
            #expect(await harness.started(1))
            let session = PushSession.current()
            await #expect(throws: (any Error).self) { try await harness.app.deactivateAccount(password: "nope") }
            #expect(session != nil)
            #expect(PushSession.current() == session)
            #expect(harness.app.session != nil)
            #expect(harness.app.chat === harness.services[0])
            #expect(!harness.services[0].events.contains(.stop))
            #expect(!harness.services[0].events.contains(.wipe))
        }

        // MARK: 通行密钥退出风险核对

        /// SDK 说已开备份，但服务器上没有匹配的通行密钥记录：按未开启提醒（不能静默放行）。
        @Test func signOutRiskWarnsWhenPasskeyRecordMissing() async throws {
            let harness = try Harness(Self.tokenOK)
            #expect(await harness.started(1))
            let risk = await harness.app.signOutRisk()
            #expect(risk == .noRecovery)
        }

        /// 服务器有匹配当前 4S 密钥 ID 的通行密钥记录：允许放心退出。
        @Test func signOutRiskPassesWhenMatchingPasskeyExists() async throws {
            let record = PasskeyRecoveryRecord(
                credentialID: Data([1, 2, 3]),
                salt: Data(repeating: 7, count: 32),
                secretStorageKeyID: "key-1",
                sealedBox: Data([4, 5, 6]),
                createdAt: 1_700_000_000_000
            )
            let storeJSON = String(decoding: try JSONEncoder().encode(PasskeyRecoveryStore(records: [record])), as: UTF8.self)
            let harness = try Harness { route, body in
                if route.hasSuffix("/account_data/\(PasskeyRecovery.accountDataType)") {
                    return (200, storeJSON)
                }
                if route.hasSuffix("/account_data/\(PasskeyRecovery.defaultSecretStorageKeyType)") {
                    return (200, #"{"key":"key-1"}"#)
                }
                return Self.tokenOK(route, body)
            }
            #expect(await harness.started(1))
            let risk = await harness.app.signOutRisk()
            #expect(risk == .none)
        }

        /// 服务器查通行密钥接口报错：按不确定提醒，不误放行。
        @Test func signOutRiskReturnsUnknownWhenPasskeyCheckFails() async throws {
            let harness = try Harness { route, body in
                if route.hasSuffix("/account_data/\(PasskeyRecovery.accountDataType)") {
                    return (503, #"{"errcode":"M_UNKNOWN","error":"down"}"#)
                }
                return Self.tokenOK(route, body)
            }
            #expect(await harness.started(1))
            let risk = await harness.app.signOutRisk()
            #expect(risk == .unknown)
        }

        /// 服务器有通行密钥记录但读不到默认 4S 密钥 ID：不能把记录全当匹配放行，应返回 `.unknown`（Codex 审查）。
        @Test func signOutRiskReturnsUnknownWhenDefaultKeyIDMissing() async throws {
            let record = PasskeyRecoveryRecord(
                credentialID: Data([1, 2, 3]),
                salt: Data(repeating: 7, count: 32),
                secretStorageKeyID: "key-1",
                sealedBox: Data([4, 5, 6]),
                createdAt: 1_700_000_000_000
            )
            let storeJSON = String(decoding: try JSONEncoder().encode(PasskeyRecoveryStore(records: [record])), as: UTF8.self)
            let harness = try Harness { route, body in
                if route.hasSuffix("/account_data/\(PasskeyRecovery.accountDataType)") {
                    return (200, storeJSON)
                }
                if route.hasSuffix("/account_data/\(PasskeyRecovery.defaultSecretStorageKeyType)") {
                    return (404, #"{"errcode":"M_NOT_FOUND","error":"missing"}"#)
                }
                return Self.tokenOK(route, body)
            }
            #expect(await harness.started(1))
            let risk = await harness.app.signOutRisk()
            #expect(risk == .unknown)
        }

        /// 服务器上只有更新版本的通行密钥记录：当前版本解不开，应返回 `.unknown` 而非 `.none`（Codex 审查）。
        @Test func signOutRiskReturnsUnknownWhenPasskeyRecordIsNewerVersion() async throws {
            let newerJSON = #"{"version":99,"records":[{"version":99,"credential_id":"AQID","salt":"BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=","secret_storage_key_id":"key-1","sealed_box":"BAUG","created_at":1700000000000}]}"#
            let harness = try Harness { route, body in
                if route.hasSuffix("/account_data/\(PasskeyRecovery.accountDataType)") {
                    return (200, newerJSON)
                }
                if route.hasSuffix("/account_data/\(PasskeyRecovery.defaultSecretStorageKeyType)") {
                    return (200, #"{"key":"key-1"}"#)
                }
                return Self.tokenOK(route, body)
            }
            #expect(await harness.started(1))
            let risk = await harness.app.signOutRisk()
            #expect(risk == .unknown)
        }

        /// 不支持通行密钥的平台（Mac / 免签包）重置加密身份时，不应开启新 4S 密钥把界面卡在无法保存的待存状态（Codex 审查）。
        @Test func identityResetOnUnsupportedPlatformLeavesNoUnsavedKey() async throws {
            let harness = try Harness(Self.tokenOK)
            #expect(await harness.started(1))
            _ = try await harness.app.startIdentityReset()
            try await harness.app.finishIdentityReset(password: nil)
            #expect(harness.services[0].lastIdentityResetEnableRecovery == false)
            #expect(harness.app.unsavedRecoveryKey == nil)
            #expect(!harness.app.isResettingIdentity)
        }

        // MARK: 先生效再告诉服务器

        /// 置顶：点了马上变，服务器还没回话时推来的旧列表也盖不掉；成了就留着。
        @Test func pinningShowsImmediately() async throws {
            let gate = TestGate()
            let harness = try Harness(pinGate: gate, Self.tokenOK)
            #expect(await harness.started(1))
            let app = harness.app!, service = harness.services[0]
            service.pushRooms([RoomSummary(id: "!a:x", name: "甲"), RoomSummary(id: "!b:x", name: "乙")])
            #expect(await eventually { app.rooms.count == 2 })
            let pinning = Task {
                try await app.changeRoom("!a:x") { $0.isPinned = true } send: { try await $0.setPinned(roomID: "!a:x", true) }
            }
            #expect(await eventually { app.rooms.first?.isPinned == true })
            service.pushRooms([RoomSummary(id: "!a:x", name: "甲改名"), RoomSummary(id: "!b:x", name: "乙")])
            #expect(await eventually { app.rooms.first?.name == "甲改名" })
            #expect(app.rooms.map(\.isPinned) == [true, false])
            gate.open()
            try await pinning.value
            #expect(app.rooms.map(\.isPinned) == [true, false])
        }

        /// 没成：退回去，错误抛给界面说。
        @Test func failedPinningIsUndone() async throws {
            let gate = TestGate()
            let harness = try Harness(pinGate: gate, failsPinning: true, Self.tokenOK)
            #expect(await harness.started(1))
            let app = harness.app!
            harness.services[0].pushRooms([RoomSummary(id: "!a:x", name: "甲")])
            #expect(await eventually { app.rooms.count == 1 })
            let pinning = Task {
                try await app.changeRoom("!a:x") { $0.isPinned = true } send: { try await $0.setPinned(roomID: "!a:x", true) }
            }
            #expect(await eventually { app.rooms.first?.isPinned == true })
            gate.open()
            await #expect(throws: ChatServiceError.self) { try await pinning.value }
            #expect(app.rooms.first?.isPinned == false)
        }

        /// 连着点开再点关：按先后一个个发，最后停在后一次的样子。
        @Test func quickTogglesKeepTheirOrder() async throws {
            let gate = TestGate()
            let harness = try Harness(pinGate: gate, Self.tokenOK)
            #expect(await harness.started(1))
            let app = harness.app!, service = harness.services[0]
            service.pushRooms([RoomSummary(id: "!a:x", name: "甲")])
            #expect(await eventually { app.rooms.count == 1 })
            let on = Task {
                try await app.changeRoom("!a:x") { $0.isPinned = true } send: { try await $0.setPinned(roomID: "!a:x", true) }
            }
            #expect(await eventually { service.pins == [true] })
            let off = Task {
                try await app.changeRoom("!a:x") { $0.isPinned = false } send: { try await $0.setPinned(roomID: "!a:x", false) }
            }
            #expect(await eventually { app.rooms.first?.isPinned == false })
            await settle()
            // 前一次还没回话，后一次不先发出去。
            #expect(service.pins == [true])
            gate.open()
            try await on.value
            try await off.value
            #expect(service.pins == [true, false])
            #expect(app.rooms.first?.isPinned == false)
        }
    }
}
