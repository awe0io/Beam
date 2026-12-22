import BeamCore
import Foundation
import MatrixRustSDK
import Synchronization

// 扫码登录电脑（MSC4108 + OAuth 设备授权），见 docs/M2.md §1。
// 电脑（新设备）显示二维码，已登录的手机扫码、核对两位数、在浏览器里点允许，电脑拿到令牌和密钥。

/// 扫码登录成功：凭据（还没存）和已经登录好的聊天服务（用登录时那个 Client，不再恢复一次）。
public struct QRLoginResult: Sendable {
    public let credentials: MatrixCredentials
    public let service: MatrixChatService
}

/// 电脑这边的一次扫码登录。`run()` 跑完整个过程，进度看 `steps`，中途在界面上输入核对码。
public final class MatrixQRLogin: Sendable {
    /// 进度，只能有一个人订阅；`run()` 结束时结束。
    public let steps: AsyncStream<QRLoginStep>

    private let homeserver: URL
    private let vault: CredentialVault?
    private let progress: LoginProgress
    private let task = Mutex<LoginWithQrCodeTask?>(nil)
    private let isCancelled = Mutex(false)

    /// 设备授权页上显示的应用名，也是服务器给这台设备起的名字（和密码登录的设备名一致）。
    /// 回调地址用回环地址：设备授权用不到它，回环地址也不要求和 clientUri 同主机。
    private static let oauth = OAuthConfiguration(
        clientName: "Beam Mac",
        redirectUri: "http://127.0.0.1/callback",
        clientUri: "https://beam.awe0.com",
        logoUri: nil,
        tosUri: nil,
        policyUri: nil,
        staticRegistrations: [:]
    )

    /// - Parameters:
    ///   - homeserver: 已经发现好的服务器客户端地址。
    ///   - vault: 登录好以后 SDK 刷新令牌经它写回（见 CredentialVault）。
    public init(homeserver: URL, vault: CredentialVault?) {
        self.homeserver = homeserver
        self.vault = vault
        let (steps, continuation) = AsyncStream.makeStream(of: QRLoginStep.self)
        self.steps = steps
        progress = LoginProgress(continuation)
    }

    /// 生成二维码、等手机扫码授权、拿到密钥。出错抛 `QRLoginError`。
    ///
    /// 登录前还不知道用户 ID 和设备 ID，数据库目录先用随机名字、数据库密钥先生成好，成功后随凭据一起存；
    /// 失败就把这个目录删掉，已经登录上的先退出（服务器删掉这台设备）。
    public func run() async throws -> QRLoginResult {
        let folder = UUID().uuidString
        let paths = StorePaths(folder: folder)
        let storeKey = MatrixCredentials.makeStoreKey()
        progress.continuation.yield(.preparing)
        defer { progress.continuation.finish() }
        var built: Client?
        do {
            try paths.create()
            let sessionDelegate = vault.map(VaultSessionDelegate.init)
            var builder = ClientBuilder().sqliteStore(config: SqliteStoreBuilder(
                dataPath: paths.data.path(percentEncoded: false),
                cachePath: paths.cache.path(percentEncoded: false)
            ).key(key: storeKey))
            builder = builder.beamSession(sessionDelegate)
            let client = try await builder
                .homeserverUrl(url: homeserver.absoluteString)
                .slidingSyncVersionBuilder(versionBuilder: .discover)
                // 和恢复登录时一样（见 MatrixChatService.buildClient）：恢复密码要求交叉签名已经建好。
                .autoEnableCrossSigning(autoEnableCrossSigning: true)
                .build()
            built = client
            try checkCancelled()
            // 登录时就记下签发方，以后退出只把令牌交给它（#180）。和扫码并着问，不耽误出二维码；问不到就没有。
            async let issuer = MatrixAccountClient().oauthIssuer(homeserver: homeserver)

            let task = try client.newLoginWithQrCodeHandler(oauthConfiguration: Self.oauth).generate(progressListener: progress)
            self.task.withLock { $0 = task }
            // 建 Client 的时候用户已经关了页面：上面检查过，这里再防一下刚好卡在中间的情况。
            if isCancelled.withLock({ $0 }) { task.cancel() }
            try await withTaskCancellationHandler {
                try await task.wait()
            } onCancel: {
                task.cancel()
            }

            let session = try client.session()
            let credentials = MatrixCredentials(
                userID: session.userId,
                deviceID: session.deviceId,
                homeserver: URL(string: session.homeserverUrl) ?? homeserver,
                accessToken: session.accessToken,
                storeKey: storeKey,
                refreshToken: session.refreshToken,
                oauthData: session.oauthData,
                storeFolder: folder,
                oauthIssuer: await issuer
            )
            let version = client.slidingSyncVersion()
            paths.saveSlidingSyncVersion(version)
            sessionDelegate?.slidingSyncVersion.withLock { $0 = version }
            let service = MatrixChatService(credentials: credentials, vault: vault, client: client)
            return QRLoginResult(credentials: credentials, service: service)
        } catch {
            // 授权已经拿到令牌、后面（比如接收密钥）才失败：服务器上已经多了这台设备，先让服务器删掉再清本机，
            // 不然账号的设备列表里留一台再也用不上的“Beam Mac”。
            if let built, (try? built.session()) != nil {
                try? await built.logout()
            }
            paths.remove()
            throw Self.loginError(error)
        }
    }

    /// 把手机上显示的两位数核对码交给 SDK。只能交一次：不对的话这次登录作废，要重新开始。
    public func sendCheckCode(_ text: String) async throws {
        guard text.count == 2, text.allSatisfy(\.isASCII), let code = UInt8(text) else {
            throw QRLoginError(localized("核对码是手机上显示的两位数字"))
        }
        guard let sender = progress.checkCodeSender.withLock({ $0 }) else {
            throw QRLoginError(localized("手机还没扫码"))
        }
        do {
            try await sender.send(code: code)
        } catch {
            throw Self.loginError(error)
        }
    }

    /// 放弃这次登录（关掉页面、重新开始）。可以重复调。
    public func cancel() {
        isCancelled.withLock { $0 = true }
        task.withLock { $0 }?.cancel()
    }

    private func checkCancelled() throws {
        if isCancelled.withLock({ $0 }) || Task.isCancelled { throw QRLoginError.cancelled }
    }

    static func loginError(_ error: any Error) -> QRLoginError {
        if let error = error as? QRLoginError { return error }
        if error is CancellationError { return .cancelled }
        guard let error = error as? HumanQrLoginError else {
            return QRLoginError(localized("连不上服务器，检查网络后重新开始"))
        }
        return switch error {
        case .Cancelled: .cancelled
        case .Expired, .NotFound: QRLoginError(localized("二维码过期了，重新生成一个"))
        case .ConnectionInsecure: QRLoginError(localized("核对码不对，这次登录已作废。重新开始，照手机上显示的两位数输入"))
        case .Declined: QRLoginError(localized("手机上拒绝了这次登录"))
        case .OtherDeviceNotSignedIn: QRLoginError(localized("手机上的 Beam 还没登录，先在手机上登录"))
        case .LinkingNotSupported, .OAuthMetadataInvalid: QRLoginError(localized("这个服务器不支持扫码登录，用账号密码登录"))
        case .SlidingSyncNotAvailable: QRLoginError(localized("这个服务器版本太旧，Beam 用不了"))
        case .UnsupportedQrCodeType: QRLoginError(localized("手机上的 Beam 版本太旧，先更新"))
        case .CheckCodeAlreadySent, .CheckCodeCannotBeSent: QRLoginError(localized("核对码已经提交过了，重新开始"))
        case .Unknown, .ContinuationAlreadySent, .ContinuationCannotBeSent: QRLoginError(localized("没登录成功，重新开始试一次"))
        }
    }
}

/// SDK 推来的电脑端进度 → `QRLoginStep`；扫到后记下交核对码用的 sender。
private final class LoginProgress: GeneratedQrLoginProgressListener {
    let continuation: AsyncStream<QRLoginStep>.Continuation
    let checkCodeSender = Mutex<CheckCodeSender?>(nil)

    init(_ continuation: AsyncStream<QRLoginStep>.Continuation) {
        self.continuation = continuation
    }

    func onUpdate(state: GeneratedQrLoginProgress) {
        switch state {
        case .starting:
            continuation.yield(.preparing)
        case .qrReady(let qrCode):
            continuation.yield(.showQRCode(qrCode.toBytes()))
        case .qrScanned(let sender):
            checkCodeSender.withLock { $0 = sender }
            continuation.yield(.enterCheckCode)
        case .waitingForToken(let userCode):
            continuation.yield(.waitingForApproval(userCode: userCode))
        case .syncingSecrets:
            continuation.yield(.syncing)
        case .done:
            break
        }
    }
}

// MARK: - 手机给电脑授权

/// 手机这边的一次授权：扫到二维码就开始，进度看 `steps`。
final class MatrixQRGrant: QRGrant {
    let steps: AsyncStream<QRGrantStep>
    private let progress: GrantProgress
    private let task: GrantLoginWithQrCodeTask

    /// - Parameter issuer: 自己服务器的 OAuth 签发方。审批页只认和它同源的 HTTPS 地址。
    init(client: Client, qrCode: QrCodeData, issuer: String) throws {
        let (steps, continuation) = AsyncStream.makeStream(of: QRGrantStep.self)
        let progress = GrantProgress(continuation, issuer: issuer)
        self.steps = steps
        self.progress = progress
        do {
            task = try client.newGrantLoginWithQrCodeHandler().scan(qrCodeData: qrCode, progressListener: progress)
        } catch {
            continuation.finish()
            throw Self.grantError(error)
        }
        progress.onUntrustedPage { [task] in task.cancel() }
    }

    func wait() async throws {
        defer { progress.continuation.finish() }
        let task = task
        do {
            try await withTaskCancellationHandler {
                try await task.wait()
            } onCancel: {
                task.cancel()
            }
        } catch {
            // 审批页地址不对时是这边自己取消的：说清楚，不当成用户取消。
            if progress.hasUntrustedPage {
                throw QRLoginError(localized("审批页的地址不是你的服务器，为了安全这次登录已经停下。确认电脑上的 Beam 是你自己打开的，再重新扫码"))
            }
            throw Self.grantError(error)
        }
    }

    func continueAfterOpeningBrowser() async throws {
        guard let sender = progress.continuationSender.withLock({ $0 }) else { return }
        do {
            try await sender.confirm()
        } catch {
            throw Self.grantError(error)
        }
    }

    func cancel() {
        task.cancel()
    }

    static func grantError(_ error: any Error) -> QRLoginError {
        if let error = error as? QRLoginError { return error }
        if error is CancellationError { return .cancelled }
        guard let error = error as? HumanQrGrantLoginError else {
            return QRLoginError(localized("连不上服务器，检查网络后再扫一次"))
        }
        return switch error {
        case .Cancelled: .cancelled
        case .InvalidCheckCode, .ConnectionInsecure:
            QRLoginError(localized("核对码没对上，这次登录已作废。在电脑上重新生成二维码再扫"))
        case .Expired, .NotFound: QRLoginError(localized("二维码过期了，在电脑上重新生成一个再扫"))
        case .MissingSecretsBackup:
            QRLoginError(localized("这台手机还没拿到聊天记录的钥匙，不能给电脑授权。先在“我 → 聊天恢复密码”里输入恢复密码"))
        case .UnsupportedProtocol: QRLoginError(localized("电脑上的 Beam 版本太旧，先更新"))
        case .DeviceIdAlreadyInUse, .DeviceNotFound: QRLoginError(localized("电脑没登录成功，在电脑上重新开始"))
        case .OtherDeviceAlreadySignedIn, .UnsupportedQrCodeType: QRLoginError(localized("这个二维码不是电脑登录用的"))
        case .Unknown: QRLoginError(localized("没成功，在电脑上重新生成二维码再试一次"))
        }
    }
}

/// SDK 推来的手机端进度 → `QRGrantStep`；到审批那步记下继续用的 sender。
private final class GrantProgress: GrantQrLoginProgressListener {
    let continuation: AsyncStream<QRGrantStep>.Continuation
    let continuationSender = Mutex<ContinuationMessageSender?>(nil)
    private let issuer: String
    private struct Untrusted {
        var seen = false
        var cancel: (@Sendable () -> Void)?
    }
    private let untrusted = Mutex(Untrusted())

    init(_ continuation: AsyncStream<QRGrantStep>.Continuation, issuer: String) {
        self.continuation = continuation
        self.issuer = issuer
    }

    var hasUntrustedPage: Bool { untrusted.withLock { $0.seen } }

    /// 审批页地址不可信时怎么停下。进度可能比这里先到，已经发现了就马上停。
    func onUntrustedPage(_ cancel: @escaping @Sendable () -> Void) {
        let seen = untrusted.withLock { state in
            state.cancel = cancel
            return state.seen
        }
        if seen { cancel() }
    }

    func onUpdate(state: GrantQrLoginProgress) {
        switch state {
        case .starting:
            continuation.yield(.connecting)
        case .establishingSecureChannel(_, let checkCodeString):
            continuation.yield(.showCheckCode(checkCodeString))
        case .waitingForAuth(let verificationUri, let sender):
            // 这个地址是对面那台电脑传过来的：不是自己服务器的（或不是 HTTPS）就停下，不打开、不留 sender，
            // 也就没法继续到传密钥那一步（#181）。
            guard let url = MatrixAccountClient.trustedOAuthURL(verificationUri, issuer: issuer) else {
                let cancel = untrusted.withLock { state in
                    state.seen = true
                    return state.cancel
                }
                cancel?()
                return
            }
            continuationSender.withLock { $0 = sender }
            continuation.yield(.approveInBrowser(url))
        case .syncingSecrets:
            continuation.yield(.syncing)
        case .done:
            continuation.yield(.done)
        }
    }
}
