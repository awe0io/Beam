import BeamCore
import BeamMatrix
import CoreImage
import CoreImage.CIFilterBuiltins
import Observation
import SwiftUI

/// 电脑上“用手机扫码登录”（docs/M2.md §1）：显示二维码 → 输入手机上的两位数 → 等手机上点允许 → 拿密钥 → 登录好。
@MainActor
@Observable
final class QRSignInModel {
    enum Phase: Equatable {
        case preparing
        case scan
        case checkCode
        case approval(userCode: String)
        case syncing
        case failed(String)
    }

    private(set) var phase: Phase = .preparing
    private(set) var qrImage: CGImage?
    var checkCode = ""
    private(set) var isSendingCode = false
    private(set) var codeError: String?
    /// 每次核对码格式不对加一，输入框晃一下。
    private(set) var rejections = 0

    @ObservationIgnored private var login: MatrixQRLogin?
    @ObservationIgnored private var runTask: Task<Void, Never>?

    var codeIsComplete: Bool {
        checkCode.count == 2 && checkCode.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// 开始（或重新开始）一次扫码登录。
    func start(homeserver: URL, app: AppModel) {
        cancel()
        phase = .preparing
        qrImage = nil
        checkCode = ""
        codeError = nil
        // 新一轮可能碰巧是同一个核对码：上一轮交过的不算数，不然输满两位不会自动交（#118）。
        submittedCode = nil
        let login = MatrixQRLogin(homeserver: homeserver, vault: app.matrix.vault)
        self.login = login
        runTask = Task { [weak self] in
            let steps = Task { [weak self] in
                for await step in login.steps { self?.apply(step, from: login) }
            }
            var failure: (any Error)?
            do {
                // 登录成功了就一定采用：这时服务器上已经有这台设备了，不采用就成了没人管的设备。
                // 采用不了（另一个窗口抢先登录了）时 adoptQRLogin 会作废令牌、删库。
                let result = try await login.run()
                try await app.adoptQRLogin(result)
            } catch {
                failure = error
            }
            await steps.value
            guard let self, self.login === login, let failure else { return }
            if (failure as? QRLoginError)?.isCancelled == true { return }
            self.phase = .failed(Self.message(failure))
        }
    }

    private func apply(_ step: QRLoginStep, from login: MatrixQRLogin) {
        guard self.login === login else { return }
        switch step {
        case .preparing:
            phase = .preparing
        case .showQRCode(let data):
            qrImage = Self.render(data)
            phase = .scan
        case .enterCheckCode:
            phase = .checkCode
        case .waitingForApproval(let userCode):
            phase = .approval(userCode: userCode)
        case .syncing:
            phase = .syncing
        }
    }

    /// 提交手机上显示的两位数。只能交一次，交错了这次登录作废（会提示重新开始）。
    /// - Parameter automatic: 输满两位自动交的（#39）。同一个码已经交过（手动按了回车）就不再交一次。
    func submitCheckCode(automatic: Bool = false) async {
        guard phase == .checkCode, let login, !isSendingCode else { return }
        if automatic, !codeIsComplete || submittedCode == checkCode { return }
        guard codeIsComplete else {
            codeError = String(localized: "输入手机上显示的两位数字")
            rejections += 1
            return
        }
        isSendingCode = true
        submittedCode = checkCode
        defer { isSendingCode = false }
        do {
            try await login.sendCheckCode(checkCode)
        } catch {
            codeError = Self.message(error)
        }
    }

    /// 最近一次交出去的核对码。
    @ObservationIgnored private var submittedCode: String?

    func checkCodeChanged() {
        codeError = nil
        // 只留数字，最多两位。
        let digits = String(checkCode.filter { $0.isASCII && $0.isNumber }.prefix(2))
        if digits != checkCode { checkCode = digits }
    }

    /// 关掉页面、重新开始：停掉进行中的登录。
    func cancel() {
        login?.cancel()
        login = nil
        runTask?.cancel()
        runTask = nil
    }

    private static func message(_ error: any Error) -> String {
        switch error {
        case let error as QRLoginError: error.message
        case let error as MatrixAccountError: error.message
        default: String(localized: "没登录成功，重新开始试一次")
        }
    }

    /// 二维码内容是二进制，原样喂给生成器；放大时不插值，边缘保持清楚。
    static func render(_ data: Data) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

struct QRSignInView: View {
    let homeserver: URL
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = QRSignInModel()
    @FocusState private var isCodeFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                content
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color.beamBackground)
            .navigationTitle("用手机扫码登录")
            .animation(Motion.standard(reduceMotion), value: model.phase)
            .toolbar {
                // Mac 的 Sheet 没法往下拉关掉，要一个取消。
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 520)
        #endif
        .onAppear { model.start(homeserver: homeserver, app: app) }
        .onDisappear { model.cancel() }
        .onChange(of: model.checkCode) { model.checkCodeChanged() }
        .onChange(of: model.phase) { _, phase in isCodeFocused = phase == .checkCode }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        // 还在生成时先放同样大小的白底占位，出来时原地换上，下面的步骤先看着。
        case .preparing, .scan:
            scan
        case .checkCode:
            checkCode
        case .approval(let userCode):
            approval(userCode)
        case .syncing:
            VStack(spacing: 12) {
                WaitingDots(size: 9)
                    .foregroundStyle(Color.accentColor)
                    .frame(height: 36)
                title(String(localized: "手机已同意"))
                detail(String(localized: "正在取回聊天记录的钥匙，马上就好…"))
            }
            .padding(.top, 100)
        case .failed(let message):
            ContentUnavailableView {
                Label("没登录成功", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重新开始") { model.start(homeserver: homeserver, app: app) }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
            .padding(.top, 40)
        }
    }

    private var scan: some View {
        VStack(spacing: 16) {
            if let image = model.qrImage {
                // 深色模式下也是白底黑码，四周留白（扫码要的静区）。
                Image(image, scale: 1, label: Text("登录二维码"))
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 220, height: 220)
                    .padding(14)
                    .background(.white, in: .beamMedium)
            } else {
                RoundedRectangle.beamMedium
                    .fill(.white)
                    .frame(width: 248, height: 248)
                    .overlay { WaitingDots(size: 9).foregroundStyle(.black.opacity(0.35)) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("正在生成二维码…")
            }
            VStack(alignment: .leading, spacing: 6) {
                step(1, String(localized: "在 iPhone 上打开 Beam"))
                step(2, String(localized: "点“我”→“扫一扫”"))
                step(3, String(localized: "对准这个二维码"))
            }
            .frame(maxWidth: 260, alignment: .leading)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 8) {
            Text("\(number)")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color.accentColor)
                .frame(width: 20, height: 20)
                .background(Color.accentColor.opacity(0.12), in: .circle)
            Text(text)
                .font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }

    private var checkCode: some View {
        VStack(spacing: 12) {
            title(String(localized: "输入手机上的两位数"))
            detail(String(localized: "手机扫到后会显示一个两位数，对上了说明连的是你自己的手机。"))
            // 绿勾叠在右边，不占位：数字始终居中，不会被挤偏。
            TextField("00", text: $model.checkCode)
                .textFieldStyle(.plain)
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .focused($isCodeFocused)
                .onSubmit(submit)
                .disabled(model.isSendingCode)
                .accessibilityLabel("核对码")
                .accessibilityIdentifier("qr-check-code")
                .overlay(alignment: .trailing) {
                    if model.codeIsComplete {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.beamSuccess)
                            .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                            .offset(x: 4)
                    }
                }
            .padding(.horizontal, 20)
            .frame(width: 180, height: 60)
            .background(Color.beamSurface, in: .beamCard)
            .overlay {
                RoundedRectangle.beamCard
                    .strokeBorder(Color.beamDanger.opacity(model.codeError == nil ? 0 : 1), lineWidth: 1)
            }
            .modifier(Shake(trigger: reduceMotion ? 0 : model.rejections))
            .animation(Motion.snappy(reduceMotion), value: model.codeIsComplete)
            // 输满两位停一下就自动交，不用再按“确认”（#39）；停的这一下给打错了马上改的机会（只能交一次）。
            .task(id: model.checkCode) {
                guard model.codeIsComplete else { return }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                await model.submitCheckCode(automatic: true)
            }
            if let error = model.codeError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Color.beamDanger)
            }
            Button(action: submit) {
                OnboardingButtonLabel(title: String(localized: "确认"), isWorking: model.isSendingCode)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(model.isSendingCode)
            .padding(.top, 8)
        }
        .padding(.top, 40)
    }

    private func approval(_ userCode: String) -> some View {
        VStack(spacing: 12) {
            WaitingDots(size: 9)
                .foregroundStyle(Color.accentColor)
                .frame(height: 36)
            title(String(localized: "在手机上点“允许”"))
            detail(String(localized: "手机会打开一个审批页，核对上面的设备码和这里一样："))
            Text(userCode)
                .font(.system(.title, design: .monospaced, weight: .bold))
                .textSelection(.enabled)
                .padding(.horizontal, 20)
                .frame(minHeight: 53)
                .background(Color.beamSurface, in: .beamCard)
                .accessibilityLabel("设备码 \(userCode.map(String.init).joined(separator: " "))")
        }
        .padding(.top, 60)
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.title2.bold())
            .multilineTextAlignment(.center)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.beamSecondary)
            .multilineTextAlignment(.center)
    }

    private func submit() {
        Task { await model.submitCheckCode() }
    }
}
