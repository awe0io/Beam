#if DEBUG
import BeamCore
import Foundation
import SwiftUI

/// UI 测试（CI 截图，BeamUITests）启动 App 时带的环境变量。只在 Debug 里，发布版不带。
///
/// - `BEAM_UITEST_APPEARANCE`：`light` / `dark`
/// - `BEAM_UITEST_SIGNED_IN`：有就直接以演示账号进主界面，跳过登录
/// - `BEAM_UITEST_APPLE`：有就在登录页显示“通过 Apple 继续”（看排版用，点了也登不了）
enum UITestLaunch {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// 是不是 UI 测试启动的：这时不读钥匙串里的登录、重新显示欢迎页，每次从干净的状态开始。
    static var isActive: Bool { environment.keys.contains { $0.hasPrefix("BEAM_UITEST_") } }

    /// 单元测试的宿主（`BeamMac` 方案的 test，见 project.yml）。
    static var isUnitTest: Bool { environment["BEAM_UITEST_UNIT"] != nil }

    static var showsApple: Bool { environment["BEAM_UITEST_APPLE"] != nil }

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
