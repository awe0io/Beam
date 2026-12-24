import BeamCore
import SwiftUI

/// 新设备恢复聊天记录页（纯通行密钥 + 手机同步，不展示、不手输 48 位恢复密码，docs/PASSKEY_AND_PRIVACY.md）。
/// - iPhone（支持通行密钥）：直接用已保存的通行密钥恢复；失败或通行密钥丢了可改用其他已登录设备验证或重置加密身份。
/// - Mac / Windows / 免签包：引导用已恢复的 iPhone 验证设备或扫一扫登录同步全部历史消息。
struct RecoveryKeyEntry: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var succeeded: Bool
    /// 嵌在 `VerifyDeviceSheet` 里时由外层接管设备验证；独立打开时直接弹出 `VerifyDeviceSheet`。
    var onStartDeviceVerification: (() -> Void)? = nil
    @State private var isUsingPasskey = false
    @State private var isVerifyingDevice = false
    @State private var passkeyState: PasskeyRecoveryAvailability = PasskeyService.isSupported ? .checking : .unsupported
    @State private var passkeyError: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if succeeded {
                    recoveredCard
                } else if PasskeyService.isSupported {
                    passkeyBlock
                } else {
                    deviceSyncCard
                }

                if !succeeded {
                    IdentityResetButton(question: String(localized: "通行密钥丢了或用不了？"))
                        .disabled(isUsingPasskey)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
            }
            .padding(16)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color.beamBackground)
        .animation(Motion.standard(reduceMotion), value: passkeyState)
        .animation(Motion.standard(reduceMotion), value: succeeded)
        .animation(Motion.snappy(reduceMotion), value: passkeyError)
        .sensoryFeedback(.success, trigger: succeeded) { _, new in new }
        .task { await checkPasskey() }
        .sheet(isPresented: $isVerifyingDevice) {
            VerifyDeviceSheet(startImmediately: true)
        }
    }

    private var recoveredCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(StatusTone.success.color)
                .accessibilityHidden(true)
            Text("聊天记录已恢复")
                .font(.title3.weight(.semibold))
            Text("这台设备现在能看到以前的加密消息了。")
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(Color.beamSurface, in: .beamCard)
    }

    @ViewBuilder private var passkeyBlock: some View {
        switch passkeyState {
        case .checking:
            HStack(spacing: 8) {
                WaitingDots()
                    .foregroundStyle(.beamSecondary)
                Text("正在检查通行密钥…")
                    .foregroundStyle(.beamSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .background(Color.beamSurface, in: .beamCard)

        case .available(let records):
            VStack(spacing: 14) {
                Image(systemName: "person.badge.key.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("用通行密钥恢复聊天记录")
                    .font(.title3.weight(.semibold))
                Text("验证已保存的通行密钥后，这台设备就能解开以前的加密消息。")
                    .font(.subheadline)
                    .foregroundStyle(.beamSecondary)
                    .multilineTextAlignment(.center)
                Button {
                    recoverWithPasskey(records)
                } label: {
                    OnboardingButtonLabel(title: String(localized: "开始恢复"), isWorking: isUsingPasskey)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(isUsingPasskey || app.chat == nil || app.isResettingIdentity || app.isChangingRecovery)
                .padding(.top, 4)
                .accessibilityIdentifier("recovery-key-passkey")
                if let passkeyError {
                    Label(passkeyError, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(Color.beamDanger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
            }
            .padding(.vertical, 24)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
            .background(Color.beamSurface, in: .beamCard)

        case .none:
            statusCard(
                symbol: "key.slash.fill",
                tint: Color.accentColor,
                title: String(localized: "还没有保存通行密钥"),
                detail: String(localized: "这个账号还没保存通行密钥。如果还有其他已登录设备，先在那边验证或开启通行密钥；否则只能重置加密备份。"),
                primaryTitle: String(localized: "开始验证"),
                primaryAction: triggerDeviceVerification,
                secondaryTitle: String(localized: "重新检查"),
                secondaryAction: { Task { await checkPasskey() } }
            )

        case .outdated:
            statusCard(
                symbol: "key.slash.fill",
                tint: Color.beamDanger,
                title: String(localized: "通行密钥已过期"),
                detail: String(localized: "这个账号的备份钥匙已经更换，旧通行密钥不能再用了。请在已登录的其他设备上重新保存通行密钥或验证这台设备。"),
                primaryTitle: String(localized: "开始验证"),
                primaryAction: triggerDeviceVerification,
                secondaryTitle: String(localized: "重新检查"),
                secondaryAction: { Task { await checkPasskey() } }
            )

        case .newerVersion:
            statusCard(
                symbol: "arrow.down.circle.fill",
                tint: Color.accentColor,
                title: String(localized: "需要更新 Beam"),
                detail: String(localized: "这份通行密钥记录来自更新版本的 Beam，更新 App 后即可恢复。"),
                primaryTitle: nil,
                primaryAction: {},
                secondaryTitle: nil,
                secondaryAction: {}
            )

        case .unreachable:
            statusCard(
                symbol: "wifi.exclamationmark",
                tint: Color.accentColor,
                title: String(localized: "暂时查不到通行密钥"),
                detail: String(localized: "没连上服务器，检查网络后再试一次。"),
                primaryTitle: String(localized: "重试"),
                primaryNeedsChat: false,
                primaryAction: { Task { await checkPasskey() } },
                secondaryTitle: nil,
                secondaryAction: {}
            )

        case .unsupported:
            deviceSyncCard
        }
    }

    private var deviceSyncCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "iphone.and.arrow.right.inward")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("用已登录的手机恢复")
                .font(.title3.weight(.semibold))
            Text("当前设备不支持直接调用通行密钥。请先在 iPhone 上用通行密钥恢复聊天记录，然后通过设备验证或在登录时用手机“扫一扫”同步历史消息。")
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
                .multilineTextAlignment(.center)
            Button(action: triggerDeviceVerification) {
                OnboardingButtonLabel(title: String(localized: "发送请求"))
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(app.chat == nil)
            .padding(.top, 4)
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(Color.beamSurface, in: .beamCard)
    }

    private func triggerDeviceVerification() {
        if let onStartDeviceVerification {
            onStartDeviceVerification()
        } else {
            isVerifyingDevice = true
        }
    }

    private func statusCard(
        symbol: String,
        tint: Color,
        title: String,
        detail: String,
        primaryTitle: String?,
        primaryNeedsChat: Bool = true,
        primaryAction: @escaping () -> Void,
        secondaryTitle: String?,
        secondaryAction: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 36))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
                .multilineTextAlignment(.center)
            if let primaryTitle {
                Button(action: primaryAction) {
                    OnboardingButtonLabel(title: primaryTitle)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(primaryNeedsChat && app.chat == nil)
                .padding(.top, 4)
            }
            if let secondaryTitle {
                Button(action: secondaryAction) {
                    OnboardingButtonLabel(title: secondaryTitle)
                }
                .secondaryCapsule()
            }
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(Color.beamSurface, in: .beamCard)
    }

    private func checkPasskey() async {
        guard PasskeyService.isSupported else {
            passkeyState = .unsupported
            return
        }
        passkeyState = .checking
        passkeyError = nil
        passkeyState = await app.passkeyRecoveryAvailability()
    }

    private func recoverWithPasskey(_ records: [PasskeyRecoveryRecord]) {
        guard !isUsingPasskey, !app.isResettingIdentity, !app.isChangingRecovery else { return }
        isUsingPasskey = true
        passkeyError = nil
        Task {
            defer { isUsingPasskey = false }
            do {
                try await app.recoverWithPasskey(records: records)
                succeeded = true
            } catch PasskeyServiceError.cancelled {
                // 用户取消系统弹窗：静默留在当前页。
            } catch {
                passkeyError = error.userMessage
            }
        }
    }
}

/// “通行密钥丢了或用不了？”：确认 → 输登录密码或去浏览器批准 → 重置加密身份，
/// 随后直接由通行密钥重新封存保护（不展示 48 位恢复密码）。
struct IdentityResetButton: View {
    var title = String(localized: "重置备份")
    /// 按钮上面的一句话（长的字不塞进玻璃按钮，硬规则 29）。
    var question: String? = nil
    /// 页面上唯一的出路时用蓝色主按钮，否则是浅色的次按钮。
    var prominent = false
    var message = String(localized: "以前的加密消息在这台设备上就再也看不到了（还登录着的其他设备上能看的不受影响），联系人会看到你的安全身份变了。重置后可以重新保存通行密钥，以后的新消息照常。")

    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var isConfirming = false
    @State private var isEnteringPassword = false
    @State private var approvalURL: URL?
    @State private var isWorking = false
    @State private var error: String?
    /// 出错时重置已经开始了（可能已经做完、只差建新密钥）：给“重试”，不从头再重置一遍。
    @State private var retryable = false

    var body: some View {
        VStack(spacing: 8) {
            if let question {
                Text(question)
                    .font(.footnote)
                    .foregroundStyle(.beamSecondary)
            }
            styled(Button { isConfirming = true } label: {
                ButtonLabel(title: title, isWorking: isWorking)
            })
            .buttonBorderShape(.capsule)
            .disabled(isWorking || app.chat == nil || app.isChangingRecovery)
            .accessibilityIdentifier("recovery-key-forgot")
            .confirmationDialog(question ?? String(localized: "重置加密备份"), isPresented: $isConfirming, titleVisibility: .visible) {
                Button("重置加密备份", role: .destructive, action: start)
            } message: {
                Text(message)
            }
        }
        .sheet(isPresented: $isEnteringPassword) {
            IdentityResetPasswordSheet { password in
                try await app.finishIdentityReset(password: password)
            } onCancel: {
                Task { await app.cancelIdentityReset() }
            }
        }
        .alert("在浏览器里批准", isPresented: approvalBinding) {
            Button("已经批准了", action: finishAfterApproval)
            Button("取消", role: .cancel) { Task { await app.cancelIdentityReset() } }
        } message: {
            Text("服务器要你在浏览器里确认是本人。批准后回到这里继续。")
        }
        .alert("没重置成", isPresented: errorBinding) {
            if retryable {
                Button("重试", action: finishAfterApproval)
                Button("取消", role: .cancel) { Task { await app.cancelIdentityReset() } }
            } else {
                Button("好") {}
            }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder private func styled(_ button: some View) -> some View {
        if prominent {
            button.buttonStyle(.glassProminent)
        } else {
            button.secondaryCapsule()
        }
    }

    private var approvalBinding: Binding<Bool> {
        Binding(get: { approvalURL != nil }, set: { if !$0 { approvalURL = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { error != nil }, set: { if !$0 { error = nil } })
    }

    private func start() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            let auth: IdentityResetAuth
            do {
                auth = try await app.startIdentityReset()
            } catch {
                await app.cancelIdentityReset()
                retryable = false
                self.error = error.userMessage
                return
            }
            switch auth {
            case .none:
                await submit()
            case .password:
                isEnteringPassword = true
            case .browser(let url):
                openURL(url)
                approvalURL = url
            }
        }
    }

    private func finishAfterApproval() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            await submit()
        }
    }

    private func submit() async {
        do {
            try await app.finishIdentityReset(password: nil)
        } catch {
            retryable = true
            self.error = error.userMessage
        }
    }
}

/// 重置加密身份前输登录密码（服务器要确认是本人）。
private struct IdentityResetPasswordSheet: View {
    let onSubmit: (String) async throws -> Void
    let onCancel: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                SecureField("登录密码", text: $password)
                    .textFieldStyle(.plain)
                    .textContentType(.password)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(submit)
                    .onChange(of: password) { error = nil }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 52)
                    .background(Color.beamSurface, in: .beamCard)
                    .accessibilityIdentifier("identity-reset-password")
                Group {
                    if let error {
                        Text(error).foregroundStyle(Color.beamDanger)
                    } else {
                        Text("服务器要确认是你本人在重置。")
                            .foregroundStyle(.beamSecondary)
                        if app.appleLinked == true {
                            Text(AppleSignIn.passwordHint).foregroundStyle(.beamSecondary)
                        }
                    }
                }
                .font(.footnote)
                .padding(.horizontal, 20)
                Button(action: submit) {
                    OnboardingButtonLabel(title: String(localized: "重置"), isWorking: isWorking)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .tint(Color.beamDanger)
                .disabled(isWorking || password.isEmpty)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(Color.beamBackground)
            .navigationTitle("输入登录密码")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isWorking)
                }
            }
            #endif
        }
        .onAppear { focused = true }
        .interactiveDismissDisabled(isWorking)
        .onDisappear { if !finished { onCancel() } }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 400, minHeight: 260)
        #endif
    }

    private func submit() {
        guard !isWorking, !password.isEmpty else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await onSubmit(password)
                finished = true
                dismiss()
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
