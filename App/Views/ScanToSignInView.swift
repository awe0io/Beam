#if os(iOS)
import AuthenticationServices
import AVFoundation
import BeamCore
import LocalAuthentication
import Observation
import SwiftUI

/// “扫一扫”（用户 2026-12-18 把“扫码登录电脑”合并成这个）：扫好友的“我的二维码”直接开私聊；
/// 扫电脑上的二维码，让电脑登录这个账号（docs/M2.md §1）。
///
/// 登录电脑：扫码 → 验证机主 → 显示两位数核对码 → 在浏览器里点“允许” → 把密钥交给电脑 → 完成。
/// 机主验证挪到扫到登录码以后：只是加好友不用验证面容。
@MainActor
@Observable
final class ScanToSignInModel {
    enum Phase: Equatable {
        case confirmingOwner
        case ownerNotConfirmed
        /// 手机没设锁屏密码：没法确认是机主，不让授权（不然捡到手机的人能把账号导到自己电脑上）。
        case passcodeNotSet
        case cameraDenied
        /// 相机开不起来（被别的 App 占用、出错）。
        case cameraFailed
        case scanning
        /// 扫到好友的二维码，正在开私聊。
        case addingFriend
        /// 手机自己还没恢复聊天记录（缺少交叉签名私钥），不能直接授权电脑扫码登录（Codex 审查）。
        case needsRecovery
        case connecting
        case checkCode(String)
        case approve
        case syncing
        case done
        case failed(String)
        /// 扫了好友的二维码，没能打开聊天。
        case friendFailed(String)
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
    /// 扫好友二维码开好的私聊：界面看到就关掉“扫一扫”、进这个聊天。
    private(set) var openedChat: (roomID: String, name: String)?
    /// 这次打开“扫一扫”已经验证过机主（重新扫不再问）。
    @ObservationIgnored private var ownerConfirmed = false

    @ObservationIgnored let scanner = QRScannerEngine()
    @ObservationIgnored private var grant: (any QRGrant)?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var rejectedCode: Data?
    @ObservationIgnored private var hasContinued = false

    init() {
        scanner.onCameraFailed = { [weak self] in self?.cameraFailed() }
    }

    /// 进页面：要相机权限、开镜头。确认机主本人（手机解锁时被别人拿到，也不能顺手把整个账号导到别人电脑上）
    /// 等扫到电脑登录码再做，只加好友不用验证。
    func start() async {
        phase = .confirmingOwner
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
            scanner.prepare()
        }
        guard await cameraAllowed() else {
            phase = .cameraDenied
            return
        }
        scanner.setScanning(true)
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
            .deviceOwnerAuthentication, localizedReason: String(localized: "确认是你本人，再让电脑登录你的账号"))) ?? false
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

    /// 相机扫到一个二维码：好友的二维码开私聊，别的当电脑登录码。
    func scanned(_ code: Data, app: AppModel) {
        guard phase == .scanning, code != rejectedCode else { return }
        if let text = String(data: code, encoding: .utf8), let address = MatrixUserID.fromQRCode(text) {
            phase = .addingFriend
            scanHint = nil
            runTask = Task { [weak self] in
                await self?.addFriend(address, code: code, app: app)
            }
            return
        }
        // 电脑登录码（MSC4108）以 ASCII “MATRIX” 开头：不是的直接说认不出，不为乱扫的码弹面容验证。
        guard code.starts(with: Data("MATRIX".utf8)) else {
            rejectNotRecognized(code)
            return
        }
        guard app.supportsQRLogin else {
            rejectedCode = code
            scanHint = String(localized: "你的服务器不支持扫码登录电脑")
            return
        }
        // MSC4108 扫码授权依赖手机已持有交叉签名私钥；手机未恢复时直接拦截并引导先用通行密钥恢复（Codex 审查）。
        if app.deviceVerification == .unverified || app.recovery == .needsRecoveryKey {
            scanner.setScanning(false)
            phase = .needsRecovery
            return
        }
        phase = .connecting
        scanHint = nil
        runTask = Task { [weak self] in
            await self?.run(code, app: app)
        }
    }

    private func rejectNotRecognized(_ code: Data) {
        rejectedCode = code
        scanHint = String(localized: "认不出这个二维码。能扫好友的“我的二维码”，或电脑上 Beam 的登录二维码。")
        phase = .scanning
    }

    private func addFriend(_ address: ContactAddress, code: Data, app: AppModel) async {
        guard let chat = app.chat else {
            phase = .friendFailed(String(localized: "还没连上服务器，稍后再扫。"))
            return
        }
        do {
            let user = try await app.accountIDs.find(address)
            guard !Task.isCancelled else { return }
            guard user != app.session?.userID else {
                rejectedCode = code
                scanHint = String(localized: "这是你自己的二维码")
                phase = .scanning
                return
            }
            let roomID = try await chat.directChat(with: user)
            guard !Task.isCancelled else { return }
            scanner.setScanning(false)
            successes += 1
            openedChat = (roomID, app.name(of: user, in: roomID))
        } catch {
            guard !Task.isCancelled else { return }
            phase = .friendFailed(error.userMessage)
        }
    }

    private func run(_ code: Data, app: AppModel) async {
        // 要让电脑登录：先确认是机主本人（这次打开验证过就不再问）。
        if !ownerConfirmed {
            switch await confirmOwner() {
            case .confirmed:
                ownerConfirmed = true
            case .noPasscode:
                phase = .passcodeNotSet
                return
            case .failed:
                phase = .ownerNotConfirmed
                return
            }
            guard !Task.isCancelled else { return }
        }
        let grant: any QRGrant
        do {
            grant = try await app.grantQRLogin(code)
        } catch let error as QRLoginError where error == .notLoginCode {
            // 扫到别的二维码：说一句，接着扫（同一个码不再反复提示）。
            rejectNotRecognized(code)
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
                Task { [weak self] in
                    do {
                        try await grant.continueAfterOpeningBrowser()
                    } catch {
                        // 没接上（断网等）：不能一直停在“去浏览器批准”，说清楚、给重新扫的出路。
                        guard let self, self.grant === grant, (error as? QRLoginError)?.isCancelled != true else { return }
                        grant.cancel()
                        self.browserURL = nil
                        self.phase = .failed(Self.message(error))
                    }
                }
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
    /// 只认这一轮的审批页：浏览器开着时重新扫了、换了一轮，旧浏览器晚关回来不能把新一轮的审批页清掉（Codex 待核实项）。
    func browserClosed(_ url: URL) {
        guard browserURL == url else { return }
        browserURL = nil
    }

    func reopenBrowser() {
        guard phase == .approve else { return }
        browserURL = approvalURL
    }

    /// 相机开不起来：换成错误页（只在扫码时算数，已经扫到、在走后面的步骤时不打断）。
    func cameraFailed() {
        guard phase == .scanning else { return }
        phase = .cameraFailed
    }

    /// 出错后重新扫（机主已经确认过）。
    func scanAgain() {
        cancel()
        rejectedCode = nil
        scanHint = nil
        hasContinued = false
        approvalURL = nil
        scanner.setScanning(true)
        phase = .scanning
    }

    /// 页面关了、重新扫：停掉进行中的授权，不让它在后台继续等。
    func cancel() {
        scanner.setScanning(false)
        scanner.clearViewCallbacks()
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
        default: String(localized: "没成功，在电脑上重新生成二维码再扫一次")
        }
    }
}

struct ScanToSignInView: View {
    /// 扫好友二维码开好了私聊：关掉“扫一扫”后进这个聊天。
    var onOpenChat: (_ roomID: String, _ name: String) -> Void = { _, _ in }

    @Environment(AppModel.self) private var app
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 核对码跟着系统字号放大（有上限）。
    @ScaledMetric(relativeTo: .largeTitle) private var codeSize: CGFloat = 64
    @State private var model = ScanToSignInModel()
    @State private var torchOn = false
    @State private var isShowingRecovery = false
    @State private var isVerifyingDevice = false

    /// 扫码这一步：相机铺满整个 Sheet，导航栏藏起来，按钮和说明浮在相机上（照用户的 Tempo“扫码配对”）。
    private var showsCamera: Bool { model.phase == .scanning || model.phase == .connecting || model.phase == .addingFriend }

    var body: some View {
        NavigationStack {
            ZStack {
                if showsCamera {
                    camera
                        .transition(.opacity)
                } else {
                    ScrollView {
                        content
                            .padding(16)
                            .frame(maxWidth: 520)
                            .frame(maxWidth: .infinity)
                    }
                    .background(Color.beamBackground)
                }
            }
            .navigationTitle("扫一扫")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .toolbar(showsCamera ? .hidden : .visible, for: .navigationBar)
            .animation(Motion.snappy(reduceMotion), value: model.phase)
        }
        .presentationDragIndicator(showsCamera ? .visible : .automatic)
        .onChange(of: model.phase) { _, phase in
            if phase != .scanning { torchOn = false }
        }
        .onChange(of: model.openedChat?.roomID) { _, roomID in
            guard let roomID, let name = model.openedChat?.name else { return }
            dismiss()
            onOpenChat(roomID, name)
        }
        .task { await model.start() }
        .task(id: model.browserURL) { await openBrowser() }
        .onDisappear { model.cancel() }
        .sensoryFeedback(.success, trigger: model.successes)
        .sheet(isPresented: $isShowingRecovery) {
            RecoveryKeySheet(isPresented: $isShowingRecovery)
        }
        .sheet(isPresented: $isVerifyingDevice) {
            VerifyDeviceSheet()
        }
        .onChange(of: isShowingRecovery) { _, showing in
            if !showing, model.phase == .needsRecovery,
               app.deviceVerification != .unverified, app.recovery != .needsRecoveryKey {
                model.scanAgain()
            }
        }
        .onChange(of: isVerifyingDevice) { _, showing in
            if !showing, model.phase == .needsRecovery,
               app.deviceVerification != .unverified, app.recovery != .needsRecoveryKey {
                model.scanAgain()
            }
        }
    }

    private var isFriendFailure: Bool {
        if case .friendFailed = model.phase { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .confirmingOwner:
            Delayed { WaitingDots(size: 9) }
                .foregroundStyle(.beamSecondary)
                .padding(.top, 120)
        case .ownerNotConfirmed:
            ContentUnavailableView {
                Label("先确认是你本人", systemImage: "faceid")
            } description: {
                Text("电脑登录后能看到你全部的聊天记录，所以要先验证面容或锁屏密码。")
            } actions: {
                Button("再试一次") { model.scanAgain() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
            .padding(.top, 40)
        case .passcodeNotSet:
            ContentUnavailableView {
                Label("先给手机设置锁屏密码", systemImage: "lock.iphone")
            } description: {
                Text("电脑登录后能看到你全部的聊天记录，要先用面容或锁屏密码确认是你本人。在“设置 → 面容 ID 与密码”里设置后再来。")
            } actions: {
                Button("再试一次") { model.scanAgain() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
            .padding(.top, 40)
        case .cameraDenied:
            ContentUnavailableView {
                Label("没有相机权限", systemImage: "camera")
            } description: {
                Text("在设置里允许 Beam 使用相机，才能扫二维码。")
            } actions: {
                Button("去设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
            }
            .padding(.top, 40)
        case .cameraFailed:
            ContentUnavailableView {
                Label("相机打不开", systemImage: "camera.badge.ellipsis")
            } description: {
                Text("可能正被别的 App 用着。关掉用相机的 App 后再试一次。")
            } actions: {
                Button("再试一次") { model.scanAgain() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
            .padding(.top, 40)
        case .scanning, .connecting, .addingFriend:
            // 相机另外铺满整个 Sheet（见 body）。
            EmptyView()
        case .needsRecovery:
            ContentUnavailableView {
                Label("先恢复这台手机的聊天记录", systemImage: "person.badge.key.fill")
            } description: {
                Text("这台手机还没拿到加密钥匙，先用通行密钥恢复后，再扫电脑的二维码，电脑就能同步全部历史聊天。")
            } actions: {
                VStack(spacing: 12) {
                    Button {
                        if app.deviceVerification == .unverified {
                            isVerifyingDevice = true
                        } else {
                            isShowingRecovery = true
                        }
                    } label: {
                        ButtonLabel(title: String(localized: "去恢复"))
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    Button { model.scanAgain() } label: {
                        ButtonLabel(title: String(localized: "重新扫码"))
                    }
                    .secondaryCapsule()
                }
            }
            .padding(.top, 40)
        case .checkCode(let code):
            checkCode(code)
        case .approve:
            approval
        case .syncing:
            progress(title: String(localized: "电脑已获准登录"), detail: String(localized: "正在把聊天记录的钥匙交给电脑…"))
        case .done:
            done
        case .failed(let message), .friendFailed(let message):
            ContentUnavailableView {
                Label(isFriendFailure ? String(localized: "没能打开聊天") : String(localized: "没登录成功"),
                      systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重新扫码") { model.scanAgain() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
            .padding(.top, 40)
        }
    }

    // MARK: 各步

    private var camera: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            QRScannerView(
                engine: model.scanner,
                isScanning: model.phase == .scanning,
                isConfirmed: model.phase == .connecting || model.phase == .addingFriend,
                torchOn: torchOn,
                onTorchFailed: { torchOn = false }
            ) { code in
                model.scanned(code, app: app)
            }
            .ignoresSafeArea()
            .accessibilityLabel("相机取景框")
            cameraChrome
        }
        .environment(\.colorScheme, .dark)
    }

    /// 相机上面：左边关闭、右边手电筒、中间标题；下面一张玻璃卡片说要扫什么。
    private var cameraChrome: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("扫一扫")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 6)
                    .accessibilityAddTraits(.isHeader)
                HStack {
                    // 是 Sheet，往下拉就关：不再放 ×（界面规范第 14 条）。
                    Spacer()
                    if QRScannerEngine.hasTorch {
                        cameraButton(
                            symbol: torchOn ? "flashlight.on.fill" : "flashlight.off.fill",
                            label: torchOn ? String(localized: "关闭手电筒") : String(localized: "打开手电筒"),
                            highlighted: torchOn
                        ) { torchOn.toggle() }
                        .disabled(model.phase != .scanning)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)

            Spacer()

            hintCard
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
        }
    }

    private var hintCard: some View {
        let connecting = model.phase == .connecting || model.phase == .addingFriend
        let hint = connecting ? nil : model.scanHint
        return HStack(alignment: .top, spacing: 12) {
            Group {
                if connecting {
                    WaitingDots()
                        .foregroundStyle(.white)
                } else {
                    Image(systemName: hint == nil ? "qrcode" : "exclamationmark.triangle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(hint == nil ? Color.white : Color.beamDanger)
                }
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.phase == .addingFriend ? String(localized: "正在打开聊天…")
                     : connecting ? String(localized: "正在连接电脑…") : hint ?? String(localized: "将二维码放入框内"))
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("扫好友的“我的二维码”加好友；扫电脑上 Beam 的二维码登录电脑")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        // 长说明不用玻璃（硬规则 29）：相机画面上压一块深色，白字才看得清。
        .background(Color.black.opacity(0.62), in: .beamCard)
        .accessibilityElement(children: .combine)
        .animation(.easeInOut(duration: 0.2), value: hint)
        .animation(.easeInOut(duration: 0.2), value: connecting)
    }

    /// 相机上的圆形液态玻璃按钮，像系统相机的。手电筒开着时玻璃和图标带蓝（选中用蓝色，硬规则 21）。
    private func cameraButton(symbol: String, label: String, highlighted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(highlighted ? Color.accentColor : Color.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
                .glassEffect(highlighted ? .regular.tint(Color.accentColor.opacity(0.28)).interactive() : .regular.interactive(), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    private func checkCode(_ code: String) -> some View {
        VStack(spacing: 12) {
            Text("在电脑上输入这两位数")
                .font(.title2.bold())
            Text(code)
                .font(.system(size: min(codeSize, 96), weight: .bold, design: .rounded))
                .monospacedDigit()
                .tracking(12)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("核对码 \(code.map(String.init).joined(separator: " "))")
            Text("两边对上了，说明连的是你自己的电脑。")
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private var approval: some View {
        VStack(spacing: 12) {
            Text("在浏览器里点“允许”")
                .font(.title2.bold())
            Text("先核对页面上的账号是你的、设备码和电脑上显示的一样，再点允许。")
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
            if app.appleLinked == true {
                Text(AppleSignIn.passwordHint)
                    .font(.footnote)
                    .foregroundStyle(.beamSecondary)
            }
            if model.browserURL == nil {
                // 浏览器关掉了：还没点允许的话可以再打开；点过了就等电脑。
                HStack(spacing: 8) {
                    WaitingDots()
                        .foregroundStyle(.beamSecondary)
                    Text("等电脑登录…")
                        .font(.subheadline)
                        .foregroundStyle(.beamSecondary)
                }
                .padding(.top, 8)
                Button("重新打开") { model.reopenBrowser() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private func progress(title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            WaitingDots(size: 9)
                .foregroundStyle(Color.accentColor)
                .frame(height: 36)
            Text(title)
                .font(.title2.bold())
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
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
                .font(.title2.bold())
            Text("电脑上能看到全部聊天记录了。")
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
            Button { dismiss() } label: {
                OnboardingButtonLabel(title: String(localized: "完成"))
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
        model.browserClosed(url)
    }
}
#endif
