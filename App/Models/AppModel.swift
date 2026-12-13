import BeamCore
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// 整个 App 的状态：当前账号和聊天记录备份状态。界面只通过它碰 Matrix。
@MainActor
@Observable
final class AppModel {
    private(set) var session: SessionInfo?
    private(set) var keyBackup: KeyBackupState = .unknown
    /// 登录页顶部的一句提醒，比如服务器说令牌失效、被退出了。
    private(set) var signInNotice: String?
    private(set) var isSigningOut = false

    @ObservationIgnored let matrix: any MatrixSession
    @ObservationIgnored private var isValidating = false

    /// 钥匙串里有上次登录的令牌就直接进主界面，不等联网（后台再核对）。
    init(matrix: any MatrixSession) {
        self.matrix = matrix
        session = matrix.restoredSession
    }

    /// 启动时用的那一个：凭据存钥匙串。UI 测试（截图）可以让它直接以演示账号登录，
    /// 或用只在内存里的凭据（每次从干净的登录页开始）。
    static func launch() -> AppModel {
        #if DEBUG
        if let session = UITestLaunch.signedInSession {
            return AppModel(matrix: PlaceholderMatrixSession(signedIn: session))
        }
        if UITestLaunch.isActive {
            return AppModel(matrix: RESTMatrixSession(store: InMemoryCredentialStore(), deviceName: deviceName))
        }
        #endif
        return AppModel(matrix: RESTMatrixSession(store: KeychainCredentialStore(), deviceName: deviceName))
    }

    /// 在“已登录的设备”里显示的名字。
    private static var deviceName: String {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "Beam iPad" : "Beam iPhone"
        #else
        "Beam Mac"
        #endif
    }

    func signIn(_ request: SignInRequest) async throws {
        adopt(try await matrix.signIn(request))
    }

    func register(_ request: RegisterRequest) async throws {
        adopt(try await matrix.register(request))
    }

    private func adopt(_ info: SessionInfo) {
        signInNotice = nil
        session = info
        Task { keyBackup = await matrix.keyBackupState() }
    }

    /// 启动、回到前台时在后台核对令牌。服务器明确说失效才退回登录页；连不上就保持登录，下次再验。
    func validateSession() async {
        guard let checking = session, !isValidating, !isSigningOut else { return }
        isValidating = true
        defer { isValidating = false }
        let result = await matrix.validate()
        guard result == .invalid, session == checking else { return }
        session = nil
        keyBackup = .unknown
        signInNotice = "登录已失效，请重新登录"
    }

    /// 先让服务器作废令牌，再清钥匙串；服务器连不上也照样退出。
    func signOut() async {
        guard session != nil, !isSigningOut else { return }
        isSigningOut = true
        await matrix.signOut()
        isSigningOut = false
        keyBackup = .unknown
        signInNotice = nil
        session = nil
    }

    func dismissSignInNotice() {
        signInNotice = nil
    }
}
