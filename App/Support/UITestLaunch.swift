#if DEBUG
import BeamCore
import Foundation
import SwiftUI

/// UI 测试（CI 截图，BeamUITests）启动 App 时带的环境变量。只在 Debug 里，发布版不带。
///
/// - `BEAM_UITEST_APPEARANCE`：`light` / `dark`
/// - `BEAM_UITEST_SIGNED_IN`：有就直接以演示账号进主界面，跳过登录
enum UITestLaunch {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static var colorScheme: ColorScheme? {
        switch environment["BEAM_UITEST_APPEARANCE"] {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    static var signedInSession: SessionInfo? {
        guard environment["BEAM_UITEST_SIGNED_IN"] != nil else { return nil }
        return SessionInfo(
            userID: MatrixUserID(localpart: "lin", server: "beam.test"),
            homeserver: URL(string: "https://beam.test")!
        )
    }
}
#endif
