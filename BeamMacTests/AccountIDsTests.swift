import BeamCore
import Foundation
import Synchronization
import Testing
@testable import Beam

extension AppTests {
    /// 账户 ID：显示成什么、填的是谁。
    @Suite @MainActor struct AccountID {
        private func signedIn(usernames: Bool = true) async throws -> (AccountIDs, Counter) {
            let counter = Counter()
            let client = StubServer.client { route, body in
                counter.routes.withLock { $0.append(route) }
                switch route {
                case "GET /_beam/email":
                    return (200, #"{"code_length":6,"login":true,"usernames":\#(usernames)}"#)
                case "POST /_beam/email/login":
                    return (200, #"{"user_id":"@b0000001:beam.awe0.com","access_token":"t","device_id":"D"}"#)
                case "GET /_beam/username": return (200, #"{"username":"linlin","next_change":null}"#)
                case "POST /_beam/username/names":
                    return (200, #"{"names":{"@b0000002:beam.awe0.com":"amyamy","@old:beam.awe0.com":null}}"#)
                case "POST /_beam/username/find":
                    if body.contains("nobody") { return (404, #"{"errcode":"M_NOT_FOUND"}"#) }
                    return body.contains("amyamy") ? (200, #"{"user_id":"@b0000002:beam.awe0.com"}"#) : (502, "{}")
                default: return (404, #"{"errcode":"M_UNRECOGNIZED"}"#)
                }
            }
            nonisolated(unsafe) let defaults = try #require(UserDefaults(suiteName: "BeamMacTests-\(UUID().uuidString)"))
            let matrix = RESTMatrixSession(
                store: InMemoryCredentialStore(), deviceName: "Beam Mac", client: client, defaults: defaults)
            let server = try #require(SignInModel.defaultServerURL)
            let info = try await matrix.signIn(SignInRequest(
                homeserver: server, account: .email("lin@example.com"), password: "password123"))
            let ids = AccountIDs(matrix: matrix, defaults: defaults)
            ids.use(info)
            return (ids, counter)
        }

        private final class Counter: Sendable {
            let routes = Mutex<[String]>([])
            func count(_ route: String) -> Int { routes.withLock { $0.count { $0 == route } } }
        }

        @Test func showsWhatTheServerSays() async throws {
            let (ids, counter) = try await signedIn()
            // 还没问到：先写 Matrix ID 里那一段。
            #expect(ids.handle("@b0000002:beam.awe0.com") == "@b0000002")
            try await ids.refreshOwn()
            #expect(ids.handle("@b0000001:beam.awe0.com") == "@linlin")
            #expect(ids.ownForLink == "linlin")
            let people = ["@b0000002:beam.awe0.com", "@old:beam.awe0.com", "@same:beam.awe0.com", "@amy:example.com"]
            await ids.load(people)
            #expect(ids.handle(people[0]) == "@amyamy")
            #expect(ids.address(people[0]) == "@amyamy")
            #expect(ids.address(people[3]) == people[3])
            // 那一段现在是别人的账户 ID：写完整 ID，不冒充。
            #expect(ids.handle(people[1]) == people[1])
            #expect(ids.handle(people[2]) == "@same")
            #expect(ids.handle(people[3]) == people[3])
            // 刚问过的不再问。
            await ids.load(people)
            #expect(counter.count("POST /_beam/username/names") == 1)
            // 退出登录就都忘掉。
            ids.use(nil)
            #expect(ids.own == nil)
        }

        /// Matrix ID 里那一段是别人的账户 ID：重开 App、断着网也记得，不写成别人的。
        @Test func rememberingThereIsNone() throws {
            nonisolated(unsafe) let defaults = try #require(UserDefaults(suiteName: "BeamMacTests-\(UUID().uuidString)"))
            defaults.set("", forKey: "accountID.@old:beam.awe0.com")
            let ids = AccountIDs(matrix: PlaceholderMatrixSession(), defaults: defaults)
            ids.use(SessionInfo(userID: try #require(MatrixUserID("@old:beam.awe0.com")),
                                homeserver: try #require(SignInModel.defaultServerURL)))
            #expect(ids.handle("@old:beam.awe0.com") == "@old:beam.awe0.com")
            #expect(ids.ownForLink == nil)
            // 样子不合规矩，但是自己原来的：可以换回去。
            #expect(ids.isWellFormed("old"))
            #expect(!ids.isWellFormed("lin"))
        }

        /// 只有服务器说是谁才算；没有、没问成都不能自己拼一个。
        @Test func findsPeopleThroughTheServer() async throws {
            let (ids, _) = try await signedIn()
            #expect(try await ids.find(.username("amyamy", server: "beam.awe0.com")).localpart == "b0000002")
            #expect(ids.handle("@b0000002:beam.awe0.com") == "@amyamy")
            await #expect(throws: MatrixAccountError.userNotFound) { try await ids.find(.username("nobody", server: "beam.awe0.com")) }
            await #expect(throws: (any Error).self) { try await ids.find(.username("down", server: "beam.awe0.com")) }
            await #expect(throws: MatrixAccountError.userOnBeamServer) { try await ids.find(.username("amy", server: "example.com")) }
        }

        /// 没有登记的服务器：账户 ID 就是 Matrix ID 里那一段。
        @Test func plainServersUseTheLocalpart() async throws {
            let (ids, _) = try await signedIn(usernames: false)
            #expect(try await ids.refreshOwn() == nil)
            #expect(ids.ownForLink == "b0000001")
            #expect(try await ids.find(.username("amy", server: "beam.awe0.com")).localpart == "amy")
        }
    }
}
