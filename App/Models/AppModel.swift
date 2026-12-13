import BeamCore
import Foundation
import Observation

/// 整个 App 的状态：当前账号和聊天记录备份状态。界面只通过它碰 Matrix。
@MainActor
@Observable
final class AppModel {
    private(set) var session: SessionInfo?
    private(set) var keyBackup: KeyBackupState = .unknown

    @ObservationIgnored private let matrix: any MatrixSession

    init(matrix: any MatrixSession = PlaceholderMatrixSession(), session: SessionInfo? = nil) {
        self.matrix = matrix
        self.session = session
    }

    /// 启动时用的那一个。UI 测试（截图）可以让它直接以演示账号登录。
    static func launch() -> AppModel {
        #if DEBUG
        if let session = UITestLaunch.signedInSession {
            return AppModel(matrix: PlaceholderMatrixSession(signedIn: session), session: session)
        }
        if UITestLaunch.isActive { return AppModel() }
        #endif
        // 上次登录过就直接进主界面，装新版本、重开 App 都不用再登录。
        if let saved = SavedSession.load() {
            return AppModel(matrix: PlaceholderMatrixSession(signedIn: saved), session: saved)
        }
        return AppModel()
    }

    func signIn(_ request: SignInRequest) async throws {
        let info = try await matrix.signIn(request)
        keyBackup = await matrix.keyBackupState()
        session = info
        SavedSession.save(info)
    }

    func signOut() async {
        await matrix.signOut()
        keyBackup = .unknown
        session = nil
        SavedSession.clear()
    }
}

/// 记住登录的账号。现在登录还是占位（不连服务器、没有令牌），只存账号和服务器地址，放 UserDefaults；
/// M1 接上真实登录后，访问令牌和 Matrix 的会话交给 SDK 存进钥匙串，这里换成恢复那份会话。
private enum SavedSession {
    private static let key = "savedSession"

    static func load() -> SessionInfo? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SessionInfo.self, from: data)
    }

    static func save(_ session: SessionInfo) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
