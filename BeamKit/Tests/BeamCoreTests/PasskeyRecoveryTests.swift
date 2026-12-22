import CryptoKit
import Foundation
import Testing
@testable import BeamCore

struct PasskeyRecoveryTests {
    private let sampleKey = "EsTc LW2K PGiF 9h3Q mR7n Xb4K cV2p N8yJ wQ5t L1zH dF6s G3mB"
    private let userID = "@alice:beam.awe0.com"
    private let credentialID = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
    private let salt = Data(repeating: 0xAB, count: 32)
    private let keyID = "4s-key-v1"
    private let prfKey = SymmetricKey(data: Data(repeating: 0x42, count: 32))

    @Test func sealAndOpenRoundtrip() throws {
        let record = try PasskeyRecovery.seal(
            recoveryKey: sampleKey,
            prfKey: prfKey,
            salt: salt,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: keyID,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        #expect(record.version == PasskeyRecovery.version)
        #expect(record.credentialID == credentialID)
        #expect(record.salt == salt)
        #expect(record.secretStorageKeyID == keyID)
        #expect(record.createdAt == 1_700_000_000_000)

        let opened = try PasskeyRecovery.open(
            record: record,
            prfKey: prfKey,
            userID: userID,
            expectedSecretStorageKeyID: keyID
        )
        #expect(opened == sampleKey)
    }

    @Test func openRejectsWrongUserID() throws {
        let record = try PasskeyRecovery.seal(
            recoveryKey: sampleKey,
            prfKey: prfKey,
            salt: salt,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: keyID
        )
        #expect(throws: PasskeyRecoveryError.corruptedRecord) {
            _ = try PasskeyRecovery.open(
                record: record,
                prfKey: prfKey,
                userID: "@bob:beam.awe0.com",
                expectedSecretStorageKeyID: keyID
            )
        }
    }

    @Test func openRejectsTamperedCredentialID() throws {
        var record = try PasskeyRecovery.seal(
            recoveryKey: sampleKey,
            prfKey: prfKey,
            salt: salt,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: keyID
        )
        record.credentialID = Data([0xFF, 0xFE, 0xFD, 0xFC])
        #expect(throws: PasskeyRecoveryError.corruptedRecord) {
            _ = try PasskeyRecovery.open(
                record: record,
                prfKey: prfKey,
                userID: userID,
                expectedSecretStorageKeyID: keyID
            )
        }
    }

    @Test func openRejectsTamperedSecretStorageKeyID() throws {
        var record = try PasskeyRecovery.seal(
            recoveryKey: sampleKey,
            prfKey: prfKey,
            salt: salt,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: keyID
        )
        record.secretStorageKeyID = "4s-key-v2"
        #expect(throws: PasskeyRecoveryError.corruptedRecord) {
            _ = try PasskeyRecovery.open(
                record: record,
                prfKey: prfKey,
                userID: userID,
                expectedSecretStorageKeyID: "4s-key-v2"
            )
        }
    }

    @Test func openRejectsWrongPRFKey() throws {
        let record = try PasskeyRecovery.seal(
            recoveryKey: sampleKey,
            prfKey: prfKey,
            salt: salt,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: keyID
        )
        let otherKey = SymmetricKey(data: Data(repeating: 0x99, count: 32))
        #expect(throws: PasskeyRecoveryError.corruptedRecord) {
            _ = try PasskeyRecovery.open(
                record: record,
                prfKey: otherKey,
                userID: userID,
                expectedSecretStorageKeyID: keyID
            )
        }
    }

    @Test func openRejectsTamperedCiphertext() throws {
        var record = try PasskeyRecovery.seal(
            recoveryKey: sampleKey,
            prfKey: prfKey,
            salt: salt,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: keyID
        )
        record.sealedBox[record.sealedBox.count - 1] ^= 0x01
        #expect(throws: PasskeyRecoveryError.corruptedRecord) {
            _ = try PasskeyRecovery.open(
                record: record,
                prfKey: prfKey,
                userID: userID,
                expectedSecretStorageKeyID: keyID
            )
        }
    }

    @Test func openDetectsRotatedRecoveryKey() throws {
        let record = try PasskeyRecovery.seal(
            recoveryKey: sampleKey,
            prfKey: prfKey,
            salt: salt,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: keyID
        )
        #expect(throws: PasskeyRecoveryError.recoveryKeyRotated) {
            _ = try PasskeyRecovery.open(
                record: record,
                prfKey: prfKey,
                userID: userID,
                expectedSecretStorageKeyID: "4s-key-v2"
            )
        }
    }

    @Test func openRejectsUnsupportedVersion() throws {
        var record = try PasskeyRecovery.seal(
            recoveryKey: sampleKey,
            prfKey: prfKey,
            salt: salt,
            userID: userID,
            credentialID: credentialID,
            secretStorageKeyID: keyID
        )
        record.version = 99
        #expect(throws: PasskeyRecoveryError.unsupportedVersion) {
            _ = try PasskeyRecovery.open(
                record: record,
                prfKey: prfKey,
                userID: userID,
                expectedSecretStorageKeyID: keyID
            )
        }
    }

    @Test func storeAddingPrunesStaleDedupesAndCapsAtFive() throws {
        func makeRecord(id: UInt8, keyID: String, createdAt: Int64) -> PasskeyRecoveryRecord {
            PasskeyRecoveryRecord(
                credentialID: Data([id]),
                salt: Data(repeating: id, count: 32),
                secretStorageKeyID: keyID,
                sealedBox: Data([0x01, 0x02]),
                createdAt: createdAt
            )
        }

        var store = PasskeyRecoveryStore(records: [
            makeRecord(id: 90, keyID: "old-key", createdAt: 100),
            makeRecord(id: 1, keyID: "k1", createdAt: 10),
            makeRecord(id: 2, keyID: "k1", createdAt: 20),
            makeRecord(id: 3, keyID: "k1", createdAt: 30),
            makeRecord(id: 4, keyID: "k1", createdAt: 40),
            makeRecord(id: 5, keyID: "k1", createdAt: 50),
        ])

        // 更新已有凭据 2：丢掉旧 keyID 的 90，凭据 2 替换成新的，总数仍为 5。
        store = store.adding(makeRecord(id: 2, keyID: "k1", createdAt: 60), currentKeyID: "k1")
        #expect(store.records.count == 5)
        #expect(!store.records.contains { $0.credentialID == Data([90]) })
        #expect(store.records.first { $0.credentialID == Data([2]) }?.createdAt == 60)

        // 再加第 6 条：最老的 1 被挤掉，留 5 条最新的。
        store = store.adding(makeRecord(id: 6, keyID: "k1", createdAt: 70), currentKeyID: "k1")
        #expect(store.records.count == 5)
        #expect(!store.records.contains { $0.credentialID == Data([1]) })
        #expect(store.records.map(\.createdAt) == [30, 40, 50, 60, 70])
    }

    @Test func storeDecodesEmptyObjectAndFiltersByKeyID() throws {
        let empty = try JSONDecoder().decode(PasskeyRecoveryStore.self, from: Data("{}".utf8))
        #expect(empty.version == PasskeyRecovery.version)
        #expect(empty.records.isEmpty)

        let r1 = PasskeyRecoveryRecord(
            credentialID: Data([1]),
            salt: Data(repeating: 1, count: 32),
            secretStorageKeyID: "k1",
            sealedBox: Data([1]),
            createdAt: 1
        )
        let r2 = PasskeyRecoveryRecord(
            credentialID: Data([2]),
            salt: Data(repeating: 2, count: 32),
            secretStorageKeyID: "k2",
            sealedBox: Data([2]),
            createdAt: 2
        )
        let store = PasskeyRecoveryStore(records: [r1, r2])
        #expect(store.matching(keyID: "k1") == [r1])
        #expect(store.matching(keyID: "k3").isEmpty)
        #expect(store.matching(keyID: nil) == [r1, r2])
    }

    @Test func errorConformsToUserFacingError() {
        let rotated = PasskeyRecoveryError.recoveryKeyRotated
        let error: any Error = rotated
        #expect(error.userMessage == rotated.errorDescription)
    }
}

/// 几台设备同时改服务器上的通行密钥记录（#182）。服务器只有整条读、整条写。
@MainActor
@Suite struct PasskeyRecoverySyncTests {
    @MainActor private final class Server {
        var store: PasskeyRecoveryStore?
        var keyID: String? = "k1"
        var saves = 0
        var loads = 0
        init(_ records: [PasskeyRecoveryRecord] = []) { store = PasskeyRecoveryStore(records: records) }

        func load() -> PasskeyRecoveryStore? {
            loads += 1
            return store
        }

        func save(_ new: PasskeyRecoveryStore) {
            saves += 1
            store = new
        }

        var ids: Set<UInt8> { Set((store?.records ?? []).compactMap(\.credentialID.first)) }
    }

    private func record(_ id: UInt8, key: String = "k1", createdAt: Int64? = nil) -> PasskeyRecoveryRecord {
        PasskeyRecoveryRecord(
            credentialID: Data([id]), salt: Data(repeating: id, count: 32), secretStorageKeyID: key,
            sealedBox: Data([id]), createdAt: createdAt ?? Int64(id))
    }

    private func add(
        _ record: PasskeyRecoveryRecord, to server: Server, settle: () async throws -> Void = {}
    ) async throws -> PasskeyRecoveryStore {
        try await PasskeyRecoverySync.add(
            record, currentKeyID: { server.keyID }, load: { server.load() }, save: { server.save($0) }, settle: settle)
    }

    @Test func savesOnceWhenNobodyElseWrites() async throws {
        let server = Server([record(1)])
        let stored = try await add(record(2), to: server)
        #expect(stored.records.count == 2)
        #expect(server.ids == [1, 2])
        #expect(server.saves == 1)
    }

    /// A、B 读到同一份：A 写完，B 拿旧的那份加上自己的盖过去。A 核对时发现没了，补回来，两条都在。
    @Test func keepsBothWhenAnotherDeviceOverwritesFromTheSameSnapshot() async throws {
        let server = Server([record(9)])
        let snapshot = try #require(server.store)
        var overwritten = false
        let stored = try await add(record(1), to: server) {
            guard !overwritten else { return }
            overwritten = true
            server.save(snapshot.adding(record(2), currentKeyID: "k1"))
        }
        #expect(server.ids == [1, 2, 9])
        #expect(stored == server.store)
    }

    /// 一直被盖掉：不说存好了。
    @Test func reportsConflictWhenAlwaysOverwritten() async throws {
        let server = Server()
        await #expect(throws: PasskeyRecoveryError.saveConflict) {
            _ = try await add(record(1), to: server) { server.store = PasskeyRecoveryStore(records: [record(2)]) }
        }
        #expect(server.saves == PasskeyRecoverySync.maxSaves)
    }

    /// 存的时候别的设备换了恢复密码：不去碰它用新密钥 ID 存的记录。
    @Test func stopsWhenRecoveryKeyRotates() async throws {
        let server = Server()
        await #expect(throws: PasskeyRecoveryError.recoveryKeyRotated) {
            _ = try await add(record(1), to: server) {
                server.keyID = "k2"
                server.store = PasskeyRecoveryStore(records: [record(2, key: "k2")])
            }
        }
        #expect(server.ids == [2])
        #expect(server.saves == 1)
    }

    /// 写成功了、核对时断网：算存上了。写之前就断网：照原错误报。
    @Test func offlineWhileVerifyingStillCountsAsSaved() async throws {
        let server = Server()
        let stored = try await PasskeyRecoverySync.add(
            record(1), currentKeyID: { server.keyID },
            load: {
                if server.saves > 0 { throw MatrixAccountError.cannotConnect }
                return server.load()
            },
            save: { server.save($0) }, settle: {})
        #expect(stored.records == [record(1)])
        await #expect(throws: MatrixAccountError.cannotConnect) {
            _ = try await PasskeyRecoverySync.add(
                record(3), currentKeyID: { server.keyID }, load: { throw MatrixAccountError.cannotConnect },
                save: { server.save($0) }, settle: {})
        }
    }

    /// 这台设备的钟慢了，又已经有 5 条：挤掉别的里最老的，不是刚存的这条。
    @Test func newRecordSurvivesTheCapEvenWithASlowClock() async throws {
        let server = Server((1...5).map { record($0, createdAt: 1000 + Int64($0)) })
        _ = try await add(record(6, createdAt: 1), to: server)
        #expect(server.ids == [2, 3, 4, 5, 6])
    }

    /// 清旧记录时别的设备刚加了一条（在第一次读之后）：只删旧的。
    @Test func cleanupKeepsRecordsAddedAfterItsSnapshot() async throws {
        let server = Server([record(1, key: "old"), record(2)])
        try await PasskeyRecoverySync.removeStale(
            currentKeyID: {
                server.store?.records.append(record(3))
                return server.keyID
            },
            load: { server.load() }, save: { server.save($0) })
        #expect(server.ids == [2, 3])
    }

    /// 清理读完密钥 ID 以后，别的设备又换了恢复密码、用新密钥 ID 存了一条：不能当成旧的删掉。
    @Test func cleanupKeepsRecordsForAKeyNewerThanItKnows() async throws {
        let server = Server([record(1, key: "old")])
        try await PasskeyRecoverySync.removeStale(
            currentKeyID: { "k1" },
            load: {
                if server.loads == 1 { server.store?.records.append(record(2, key: "k2")) }
                return server.load()
            },
            save: { server.save($0) })
        #expect(server.ids == [2])
    }

    /// 清理读完最新的、写回之前，别的设备存好了一条：被盖掉以后那台设备核对时补回来，旧的照样清掉。
    @Test func recordOverwrittenByCleanupComesBack() async throws {
        let server = Server([record(1, key: "old")])
        try await PasskeyRecoverySync.removeStale(
            currentKeyID: { server.keyID }, load: { server.load() },
            save: { cleaned in
                _ = try await add(record(2), to: server) { if server.saves == 1 { server.save(cleaned) } }
            })
        #expect(server.ids == [2])
    }

    @Test func cleanupDoesNotWriteWhenNothingIsStale() async throws {
        let server = Server([record(1)])
        try await PasskeyRecoverySync.removeStale(
            currentKeyID: { server.keyID }, load: { server.load() }, save: { server.save($0) })
        server.store = nil
        try await PasskeyRecoverySync.removeStale(
            currentKeyID: { server.keyID }, load: { server.load() }, save: { server.save($0) })
        #expect(server.saves == 0)
    }
}
