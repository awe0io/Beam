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
