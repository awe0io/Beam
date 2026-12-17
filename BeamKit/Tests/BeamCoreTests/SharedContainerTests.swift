import Foundation
import Testing
@testable import BeamCore

@Suite struct SharedContainerTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "beam-test-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func movesOnlyTheListedSettingsOnce() {
        let (old, oldName) = makeDefaults()
        let (new, newName) = makeDefaults()
        defer {
            old.removePersistentDomain(forName: oldName)
            new.removePersistentDomain(forName: newName)
        }
        old.set("@a:b|DEV|abcd", forKey: "credentials.unsavedTokens")
        old.set(["folder-1"], forKey: "credentials.abandonedStoreFolders")
        old.set(true, forKey: "appLockEnabled")
        old.set("stable", forKey: "slidingSyncVersion.@a:b-DEV")
        old.set("wifi", forKey: "autoDownload")
        // 新地方已经有的（挪过以后写的）不被旧值盖掉。
        new.set(["folder-2"], forKey: "credentials.abandonedStoreFolders")

        SharedContainer.moveSettings(from: old, to: new)

        #expect(new.string(forKey: "credentials.unsavedTokens") == "@a:b|DEV|abcd")
        #expect(new.stringArray(forKey: "credentials.abandonedStoreFolders") == ["folder-2"])
        #expect(new.bool(forKey: "appLockEnabled"))
        #expect(new.string(forKey: "slidingSyncVersion.@a:b-DEV") == "stable")
        #expect(new.object(forKey: "autoDownload") == nil)
        #expect(old.object(forKey: "credentials.unsavedTokens") == nil)
        #expect(old.object(forKey: "slidingSyncVersion.@a:b-DEV") == nil)
        #expect(old.string(forKey: "autoDownload") == "wifi")

        // 只挪一次：之后旧地方再写的不再搬过去。
        old.set(false, forKey: "appLockEnabled")
        SharedContainer.moveSettings(from: old, to: new)
        #expect(new.bool(forKey: "appLockEnabled"))
    }

    @Test func noSharedContainerOnTheMac() {
        #if os(macOS)
        #expect(SharedContainer.url == nil)
        #expect(SharedContainer.defaults === UserDefaults.standard)
        #expect(SharedContainer.credentialStore() is KeychainCredentialStore)
        #endif
    }
}
