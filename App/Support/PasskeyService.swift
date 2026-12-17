import AuthenticationServices
import BeamCore
import CryptoKit
import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 调用系统通行密钥（WebAuthn PRF 扩展）算出对称钥匙，只用来在本机加密 / 解密聊天恢复密码（docs/M4.md 四）。
/// 不做 WebAuthn 账号登录；challenge 每次本机随机生成；PRF 钥匙用完即弃、不落盘不进日志。
@MainActor
final class PasskeyService: NSObject {
    static let shared = PasskeyService()

    /// 只有签上了 `webcredentials:beam.awe0.com` 的包才能调通行密钥。
    /// iPhone 免签预览包和暂未签名的 Mac 包没有这项能力，界面不展示通行密钥入口。
    static var isSupported: Bool {
        #if os(iOS)
        SharedContainer.url != nil
        #else
        false
        #endif
    }

    private enum Outcome: Sendable {
        case registration(credentialID: Data, prfSupported: Bool, prfFirst: SymmetricKey?)
        case assertion(credentialID: Data, prfFirst: SymmetricKey?)
        case unexpected
    }

    private var activeContinuation: CheckedContinuation<Outcome, any Error>?
    private var activeController: ASAuthorizationController?

    /// 建一把新通行密钥并取回它的 PRF 钥匙。
    /// 注册请求直接带 `salt`；每次用独立的随机 WebAuthn user handle，免得“再添一个通行密钥”时把同一密码管理器里
    /// 之前的凭据覆盖掉（Codex 审查）。如果系统返回支持 PRF 但没当场算出 `first`，马上再做一次断言取回（docs/M4.md）。
    func createAndDerive(userID: String, salt: Data) async throws -> (credentialID: Data, prfKey: SymmetricKey) {
        guard Self.isSupported else { throw PasskeyServiceError.unavailable }
        let challenge = try PasskeyRecovery.randomBytes(count: 32)
        // 账号展示名仍用 Matrix userID，userHandle 每次随机 32 字节，确保多把恢复通行密钥互不覆盖。
        let userHandle = try PasskeyRecovery.randomBytes(count: 32)
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: PasskeyRecovery.relyingPartyID)
        let request = provider.createCredentialRegistrationRequest(
            challenge: challenge,
            name: userID,
            userID: userHandle
        )
        request.prf = .inputValues(.init(saltInput1: salt, saltInput2: nil))

        let outcome = try await perform([request])
        guard case .registration(let credentialID, let prfSupported, let prfFirst) = outcome else {
            throw PasskeyServiceError.failed(String(localized: "系统没返回通行密钥凭据，请改用拷贝或存成文件。"))
        }
        guard prfSupported else {
            throw PasskeyServiceError.prfUnsupported
        }
        if let prfFirst {
            return (credentialID, prfFirst)
        }
        // 支持 PRF 但注册响应里没带结果：拿刚建好的 credentialID 再断言一次。
        let key = try await assertSingle(credentialID: credentialID, salt: salt)
        return (credentialID, key)
    }

    /// 用已保存记录里的通行密钥做一次断言，取回选中的凭据 ID 和对应的 PRF 钥匙。
    func assertAndDerive(records: [PasskeyRecoveryRecord]) async throws -> (credentialID: Data, prfKey: SymmetricKey) {
        guard Self.isSupported else { throw PasskeyServiceError.unavailable }
        guard !records.isEmpty else { throw PasskeyServiceError.noMatchingCredential }
        let challenge = try PasskeyRecovery.randomBytes(count: 32)
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: PasskeyRecovery.relyingPartyID)
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        request.allowedCredentials = records.map {
            ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0.credentialID)
        }
        var perCredential: [Data: ASAuthorizationPublicKeyCredentialPRFAssertionInput.InputValues] = [:]
        for record in records {
            perCredential[record.credentialID] = .init(saltInput1: record.salt, saltInput2: nil)
        }
        let defaultValues = records.count == 1 ? perCredential[records[0].credentialID] : nil
        request.prf = ASAuthorizationPublicKeyCredentialPRFAssertionInput(
            inputValues: defaultValues,
            perCredentialInputValues: perCredential
        )

        let outcome = try await perform([request])
        guard case .assertion(let credentialID, let prfFirst) = outcome else {
            throw PasskeyServiceError.failed(String(localized: "没拿到通行密钥验证结果，请手动输入恢复密码。"))
        }
        guard records.contains(where: { $0.credentialID == credentialID }) else {
            throw PasskeyServiceError.noMatchingCredential
        }
        guard let prfFirst else {
            throw PasskeyServiceError.prfUnsupported
        }
        return (credentialID, prfFirst)
    }

    private func assertSingle(credentialID: Data, salt: Data) async throws -> SymmetricKey {
        let challenge = try PasskeyRecovery.randomBytes(count: 32)
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: PasskeyRecovery.relyingPartyID)
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        request.allowedCredentials = [ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: credentialID)]
        let values = ASAuthorizationPublicKeyCredentialPRFAssertionInput.InputValues(saltInput1: salt, saltInput2: nil)
        request.prf = ASAuthorizationPublicKeyCredentialPRFAssertionInput(
            inputValues: values,
            perCredentialInputValues: [credentialID: values]
        )
        let outcome = try await perform([request])
        guard case .assertion(let returnedID, let prfFirst) = outcome, returnedID == credentialID else {
            throw PasskeyServiceError.noMatchingCredential
        }
        guard let prfFirst else {
            throw PasskeyServiceError.prfUnsupported
        }
        return prfFirst
    }

    private func perform(_ requests: [ASAuthorizationRequest]) async throws -> Outcome {
        guard activeContinuation == nil else {
            throw PasskeyServiceError.failed(String(localized: "上一次通行密钥操作还没结束，请稍等。"))
        }
        return try await withCheckedThrowingContinuation { continuation in
            let controller = ASAuthorizationController(authorizationRequests: requests)
            controller.delegate = self
            controller.presentationContextProvider = self
            activeContinuation = continuation
            activeController = controller
            controller.performRequests()
        }
    }

    private func finish(_ result: Result<Outcome, any Error>) {
        let continuation = activeContinuation
        activeContinuation = nil
        activeController = nil
        continuation?.resume(with: result)
    }

    private nonisolated static func extractOutcome(from authorization: ASAuthorization) -> Outcome {
        if let registration = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration {
            return .registration(
                credentialID: registration.credentialID,
                prfSupported: registration.prf?.isSupported ?? false,
                prfFirst: registration.prf?.first
            )
        }
        if let assertion = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion {
            return .assertion(
                credentialID: assertion.credentialID,
                prfFirst: assertion.prf?.first
            )
        }
        return .unexpected
    }

    private nonisolated static func map(_ error: any Error) -> PasskeyServiceError {
        if let authError = error as? ASAuthorizationError {
            switch authError.code {
            case .canceled:
                return .cancelled
            case .notHandled, .notInteractive:
                return .unavailable
            default:
                return .failed(String(localized: "通行密钥没验证成，可以再试一次或手动输入恢复密码。"))
            }
        }
        return .failed(String(localized: "通行密钥没验证成，可以再试一次或手动输入恢复密码。"))
    }
}

extension PasskeyService: ASAuthorizationControllerDelegate {
    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        let outcome = Self.extractOutcome(from: authorization)
        Task { @MainActor in self.finish(.success(outcome)) }
    }

    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: any Error
    ) {
        let mapped = Self.map(error)
        Task { @MainActor in self.finish(.failure(mapped)) }
    }
}

extension PasskeyService: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }),
           let key = active.windows.first(where: \.isKeyWindow) ?? active.windows.first {
            return key
        }
        if let any = scenes.first?.windows.first {
            return any
        }
        return ASPresentationAnchor()
        #else
        return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #endif
    }
}

enum PasskeyServiceError: Error, Sendable, Equatable, UserFacingError {
    case cancelled
    case unavailable
    case prfUnsupported
    case noMatchingCredential
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            nil
        case .unavailable:
            String(localized: "这台设备现在用不了通行密钥，请改用恢复密码文字或文件。")
        case .prfUnsupported:
            String(localized: "这台设备或所选的密码管理器不支持通行密钥加密，请改用拷贝或存成文件。")
        case .noMatchingCredential:
            String(localized: "这台设备上找不到和当前账号匹配的通行密钥，请手动输入恢复密码或用另一台设备验证。")
        case .failed(let message):
            message
        }
    }
}
