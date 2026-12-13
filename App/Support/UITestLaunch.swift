#if DEBUG
import BeamCore
import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// UI 测试（CI 截图，BeamUITests）启动 App 时带的环境变量。只在 Debug 里，发布版不带。
///
/// - `BEAM_UITEST_APPEARANCE`：`light` / `dark`
/// - `BEAM_UITEST_SIGNED_IN`：有就直接以演示账号进主界面，跳过登录
/// - `BEAM_UITEST_ANIMATION_SPEED`：动画放慢到几分之一（比如 `0.3`）。CI 模拟器录屏一秒只录几帧，
///   放慢了转场才能多录几帧，看得出底栏是不是逐渐变化（TabBarTransitionTests）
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

    #if os(iOS)
    /// 按 `BEAM_UITEST_ANIMATION_SPEED` 放慢整个窗口的动画（窗口图层的 speed）。
    @MainActor static func applyAnimationSpeed() {
        guard let raw = environment["BEAM_UITEST_ANIMATION_SPEED"], let speed = Float(raw), speed > 0 else { return }
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene else { continue }
            for window in scene.windows {
                window.layer.speed = speed
            }
        }
    }
    #endif
}
#endif
