import BeamCore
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
        #endif
        return AppModel()
    }

    func signIn(_ request: SignInRequest) async throws {
        let info = try await matrix.signIn(request)
        keyBackup = await matrix.keyBackupState()
        session = info
    }

    func signOut() async {
        await matrix.signOut()
        keyBackup = .unknown
        session = nil
    }
}
