import AuthenticationServices
import BeamCore
import SwiftUI

/// 弹系统的苹果登录，拿身份令牌和授权码；核对、登录都是服务器的事（`AppModel.confirmWithApple`）。
@MainActor
final class AppleSignIn: NSObject {
    static let shared = AppleSignIn()

    struct Grant: Sendable {
        var identityToken: String
        var authorizationCode: String?
        /// 是哪个 Apple 账号（苹果给每个开发者的编号，不是邮箱）。
        var user: String
        /// 苹果只在第一次授权时给姓名。
        var name: String?
    }

    /// 只有签上了“通过 Apple 登录”的包能用：和 App Group 一起签，拿它判断。免签 IPA 和 Mac 版都没有。
    static var isSupported: Bool {
        #if os(iOS)
        #if DEBUG
        if UITestLaunch.showsApple { return true }
        #endif
        return SharedContainer.url != nil
        #else
        return false
        #endif
    }

    /// 要输登录密码的地方，关联了苹果的账号多一句：可能从来没设过密码。
    static var passwordHint: String {
        String(localized: "没设过或忘了登录密码：先到“我 → 登录密码”用 Apple 确认后设一个。")
    }

    private var continuation: CheckedContinuation<Grant, any Error>?
    private var controller: ASAuthorizationController?

    /// 用户取消抛 `CancellationError`。
    func authorize(nonce: String) async throws -> Grant {
        guard continuation == nil else { throw CancellationError() }
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = nonce
        return try await withCheckedThrowingContinuation { continuation in
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            self.continuation = continuation
            self.controller = controller
            controller.performRequests()
        }
    }

    private func finish(_ result: Result<Grant, any Error>) {
        let waiting = continuation
        continuation = nil
        controller = nil
        waiting?.resume(with: result)
    }

    private nonisolated static func grant(from authorization: ASAuthorization) -> Result<Grant, any Error> {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let token = credential.identityToken else { return .failure(MatrixAccountError.appleRejected) }
        return .success(Grant(
            identityToken: String(decoding: token, as: UTF8.self),
            authorizationCode: credential.authorizationCode.map { String(decoding: $0, as: UTF8.self) },
            user: credential.user,
            name: credential.fullName.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }))
    }

    private nonisolated static func map(_ error: any Error) -> any Error {
        (error as? ASAuthorizationError)?.code == .canceled ? CancellationError() : AppleSignInError.unavailable
    }
}

enum AppleSignInError: Error, Sendable, UserFacingError {
    case unavailable

    var errorDescription: String? {
        String(localized: "没打开 Apple 登录；看看这台设备的“设置”里有没有登录 Apple 账号")
    }
}

extension AppleSignIn: ASAuthorizationControllerDelegate {
    nonisolated func authorizationController(
        controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        let result = Self.grant(from: authorization)
        Task { @MainActor in self.finish(result) }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
        let mapped = Self.map(error)
        Task { @MainActor in self.finish(.failure(mapped)) }
    }
}

extension AppleSignIn: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        PasskeyService.shared.presentationAnchor(for: controller)
    }
}

#if os(iOS)
/// 系统画的“通过 Apple 继续”按钮（苹果要求用官方样式），默认 220×44，登录页首屏放大到和旁边的按钮一样。
struct AppleContinueButton: View {
    var size = CGSize(width: 220, height: 44)
    /// 上面还有一颗实心的主按钮时用描边的，轻一档：浅色白底黑边，深色黑底加一圈细边。
    var isSecondary = false
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        SystemButton(style: style, size: size, action: action)
            // 样式只能在建的时候定，换深浅色就重建。
            .id(colorScheme)
            .frame(width: size.width, height: size.height)
            .overlay {
                if isSecondary, colorScheme == .dark {
                    Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1).allowsHitTesting(false)
                }
            }
            .opacity(isEnabled ? 1 : 0.45)
            .accessibilityIdentifier("apple-continue")
    }

    private var style: ASAuthorizationAppleIDButton.Style {
        if isSecondary { return colorScheme == .dark ? .black : .whiteOutline }
        return colorScheme == .dark ? .white : .black
    }

    private struct SystemButton: UIViewRepresentable {
        let style: ASAuthorizationAppleIDButton.Style
        let size: CGSize
        let action: () -> Void

        func makeCoordinator() -> Target { Target(action) }

        func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
            let button = ASAuthorizationAppleIDButton(type: .continue, style: style)
            button.cornerRadius = size.height / 2
            button.addTarget(context.coordinator, action: #selector(Target.tapped), for: .touchUpInside)
            return button
        }

        func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
            context.coordinator.action = action
            button.isEnabled = context.environment.isEnabled
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ASAuthorizationAppleIDButton, context: Context) -> CGSize? {
            proposal.replacingUnspecifiedDimensions(by: size)
        }
    }

    @MainActor
    private final class Target: NSObject {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func tapped() { action() }
    }
}
#endif
