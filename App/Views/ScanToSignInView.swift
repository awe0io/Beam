#if os(iOS)
import AuthenticationServices
import AVFoundation
import BeamCore
import LocalAuthentication
import Observation
import SwiftUI

/// 手机扫电脑上的二维码，让电脑登录这个账号（docs/M2.md §1）。
///
/// 先验证机主 → 扫码 → 显示两位数核对码 → 在浏览器里点“允许” → 把密钥交给电脑 → 完成。
@MainActor
@Observable
final class ScanToSignInModel {
    enum Phase: Equatable {
        case confirmingOwner
        case ownerNotConfirmed
        /// 手机没设锁屏密码：没法确认是机主，不让授权（不然捡到手机的人能把账号导到自己电脑上）。
        case passcodeNotSet
        case cameraDenied
        case scanning
        case connecting
        case checkCode(String)
        case approve
        case syncing
        case done
        case failed(String)
    }

    private(set) var phase: Phase = .confirmingOwner
    /// 扫到的不是电脑登录的二维码：相机下面说一句，接着扫。
    private(set) var scanHint: String?
    /// 现在该在浏览器里打开的审批页。用户关掉浏览器后是 nil，点“打开审批页”再打开。
    private(set) var browserURL: URL?
    /// 审批页地址（关掉浏览器后重新打开用）。
    private(set) var approvalURL: URL?
    /// 每成功一次加一，界面给成功触感。
    private(set) var successes = 0

    @ObservationIgnored private var grant: (any QRGrant)?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var rejectedCode: Data?
    @ObservationIgnored private var hasContinued = false

    /// 进页面：先确认是机主本人（手机解锁时被别人拿到，也不能顺手把整个账号导到别人电脑上），再要相机权限。
    func start() async {
        phase = .confirmingOwner
        switch await confirmOwner() {
        case .confirmed: break
        case .noPasscode:
            phase = .passcodeNotSet
            return
        case .failed:
            phase = .ownerNotConfirmed
            return
        }
        guard await cameraAllowed() else {
            phase = .cameraDenied
            return
        }
        phase = .scanning
    }

    private enum OwnerCheck { case confirmed, noPasscode, failed }

    private func confirmOwner() async -> OwnerCheck {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // 没设锁屏密码也拦下：没法确认是机主（docs/M2.md 要求先确认机主；原来放行，Codex 审查发现）。
            return (error as? LAError)?.code == .passcodeNotSet ? .noPasscode : .failed
        }
        let passed = (try? await context.evaluatePolicy(
            .deviceOwnerAuthentication, localizedReason: "确认是你本人，再让电脑登录你的账号")) ?? false
        return passed ? .confirmed : .failed
    }

    private func cameraAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }

    /// 相机扫到一个二维码。
    func scanned(_ code: Data, app: AppModel) {
        guard phase == .scanning, code != rejectedCode else { return }
        phase = .connecting
        scanHint = nil
        runTask = Task { [weak self] in
            await self?.run(code, app: app)
        }
    }

    private func run(_ code: Data, app: AppModel) async {
        let grant: any QRGrant
        do {
            grant = try await app.grantQRLogin(code)
        } catch let error as QRLoginError where error == .notLoginCode {
            // 扫到别的二维码：说一句，接着扫（同一个码不再反复提示）。
            rejectedCode = code
            scanHint = error.message
            phase = .scanning
            return
        } catch {
            phase = .failed(Self.message(error))
            return
        }
        guard !Task.isCancelled else {
            grant.cancel()
            return
        }
        self.grant = grant
        let steps = Task { [weak self] in
            for await step in grant.steps { self?.apply(step) }
        }
        var failure: (any Error)?
        do {
            try await grant.wait()
        } catch {
            failure = error
        }
        // 进度流在 wait 结束时就结束了：等它把剩下的步骤放完，再定最后的状态。
        await steps.value
        guard self.grant === grant else { return }
        browserURL = nil
        if let failure {
            if (failure as? QRLoginError)?.isCancelled == true { return }
            phase = .failed(Self.message(failure))
        } else {
            phase = .done
            successes += 1
        }
    }

    private func apply(_ step: QRGrantStep) {
        switch step {
        case .connecting:
            phase = .connecting
        case .showCheckCode(let code):
            phase = .checkCode(code)
        case .approveInBrowser(let url):
            phase = .approve
            approvalURL = url
            browserURL = url
            // 打开审批页的同时让手机这边接着走，不然会一直卡住（审批页没有回调，Element X 也是这么做的）。
            if !hasContinued, let grant {
                hasContinued = true
                Task { try? await grant.continueAfterOpeningBrowser() }
            }
        case .syncing:
            phase = .syncing
            browserURL = nil
        case .done:
            phase = .done
            browserURL = nil
        }
    }

    /// 浏览器关掉了（点了允许或没点）：留在这一步等电脑，可以再打开。
    func browserClosed() {
        browserURL = nil
    }

    func reopenBrowser() {
        guard phase == .approve else { return }
        browserURL = approvalURL
    }

    /// 出错后重新扫（机主已经确认过）。
    func scanAgain() {
        cancel()
        rejectedCode = nil
        scanHint = nil
        hasContinued = false
        approvalURL = nil
        phase = .scanning
    }

    /// 页面关了、重新扫：停掉进行中的授权，不让它在后台继续等。
    func cancel() {
        runTask?.cancel()
        runTask = nil
        grant?.cancel()
        grant = nil
        browserURL = nil
    }

    private static func message(_ error: any Error) -> String {
        switch error {
        case let error as QRLoginError: error.message
        case ChatServiceError.failed(let message): message
        default: "没成功，在电脑上重新生成二维码再扫一次"
        }
    }
}

struct ScanToSignInView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = ScanToSignInModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(16)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
            }
            .background(Color.beamBackground)
            .navigationTitle("扫码登录电脑")
            .navigationBarTitleDisplayMode(.inline)
            .animation(Motion.standard(reduceMotion), value: model.phase)
        }
        .task { await model.start() }
        .task(id: model.browserURL) { await openBrowser() }
        .onDisappear { model.cancel() }
        .sensoryFeedback(.success, trigger: model.successes)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .confirmingOwner:
            ProgressView()
                .padding(.top, 120)
        case .ownerNotConfirmed:
            ContentUnavailableView {
                Label("先确认是你本人", systemImage: "faceid")
            } description: {
                Text("电脑登录后能看到你全部的聊天记录，所以要先验证面容或锁屏密码。")
            } actions: {
                Button("再试一次") { Task { await model.start() } }
                    .buttonStyle(.glass)
            }
            .padding(.top, 40)
        case .passcodeNotSet:
            ContentUnavailableView {
                Label("先给手机设置锁屏密码", systemImage: "lock.iphone")
            } description: {
                Text("电脑登录后能看到你全部的聊天记录，要先用面容或锁屏密码确认是你本人。在“设置 → 面容 ID 与密码”里设置后再来。")
            } actions: {
                Button("再试一次") { Task { await model.start() } }
                    .buttonStyle(.glass)
            }
            .padding(.top, 40)
        case .cameraDenied:
            ContentUnavailableView {
                Label("没有相机权限", systemImage: "camera")
            } description: {
                Text("在设置里允许 Beam 使用相机，才能扫电脑上的二维码。")
            } actions: {
                Button("去设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.glass)
            }
            .padding(.top, 40)
        case .scanning, .connecting:
            scanner
        case .checkCode(let code):
            checkCode(code)
        case .approve:
            approval
        case .syncing:
            progress(title: "电脑已获准登录", detail: "正在把聊天记录的钥匙交给电脑…")
        case .done:
            done
        case .failed(let message):
            ContentUnavailableView {
                Label("没登录成功", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重新扫码") { model.scanAgain() }
                    .buttonStyle(.glass)
            }
            .padding(.top, 40)
        }
    }

    // MARK: 各步

    private var scanner: some View {
        VStack(alignment: .leading, spacing: 12) {
            QRScannerView(isScanning: model.phase == .scanning) { code in
                model.scanned(code, app: app)
            }
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if model.phase == .connecting {
                    ZStack {
                        Color.black.opacity(0.45)
                        ProgressView()
                            .tint(.white)
                            .controlSize(.large)
                    }
                    .transition(.opacity)
                }
            }
            .clipShape(.rect(cornerRadius: 26, style: .continuous))
            .accessibilityLabel("相机取景框")
            Text("在电脑上打开 Beam，选“用手机扫码登录”，再扫屏幕上的二维码。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let hint = model.scanHint {
                Label(hint, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
    }

    private func checkCode(_ code: String) -> some View {
        VStack(spacing: 12) {
            Text("在电脑上输入这两位数")
                .font(.system(size: 22, weight: .bold))
            Text(code)
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .monospacedDigit()
                .tracking(12)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("核对码 \(code.map(String.init).joined(separator: " "))")
            Text("两边对上了，说明连的是你自己的电脑。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private var approval: some View {
        VStack(spacing: 12) {
            Text("在浏览器里点“允许”")
                .font(.system(size: 22, weight: .bold))
            Text("先核对页面上的账号是你的、设备码和电脑上显示的一样，再点允许。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if model.browserURL == nil {
                // 浏览器关掉了：还没点允许的话可以再打开；点过了就等电脑。
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("等电脑登录…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 8)
                Button("再打开审批页") { model.reopenBrowser() }
                    .buttonStyle(.glass)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private func progress(title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text(title)
                .font(.system(size: 22, weight: .bold))
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private var done: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(StatusTone.success.color)
                .accessibilityHidden(true)
            Text("电脑已登录")
                .font(.system(size: 22, weight: .bold))
            Text("电脑上能看到全部聊天记录了。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button { dismiss() } label: {
                OnboardingButtonLabel(title: "完成")
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .padding(.top, 12)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    // MARK: 浏览器

    /// 用系统浏览器会话打开审批页：和 Safari 共用登录状态（服务器的登录记 30 天），不用每次输密码。
    /// 审批页没有回调地址，只有用户关掉浏览器时才返回。
    private func openBrowser() async {
        guard let url = model.browserURL else { return }
        _ = try? await webAuthenticationSession.authenticate(
            using: url, callbackURLScheme: "beam", preferredBrowserSession: .shared)
        guard !Task.isCancelled else { return }
        model.browserClosed()
    }
}
#endif
