import BeamCore
import SwiftUI

// 设备验证的界面（docs/M2.md §2.1）：聊天页顶部提醒 → “验证这台设备” → 在另一台设备上接受 → 比对 7 个表情。
// 另一台设备发来的请求：主界面弹窗问是不是本人，接受后弹出同一个比对页。

/// 聊天页顶部：这台设备还没验证。
struct VerifyDeviceReminder: View {
    let action: () -> Void

    var body: some View {
        DisclosureButtonRow(action: action) {
            IconRow(systemImage: "checkmark.shield.fill", title: "验证这台设备", subtitle: "验证后才能看到以前的消息")
        }
        .accessibilityIdentifier("verify-device-reminder")
    }
}

/// “验证这台设备”：选用另一台设备，还是输入恢复密码。选了另一台设备就在这里接着走比对。
struct VerifyDeviceSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var hasOtherDevice: Bool?
    /// 只能输恢复密码：打开时定下来就不变（找回成功后恢复密码状态会变，不能半路换回选择页）。
    @State private var keyOnly: Bool?

    /// - Parameter otherDevice: 聊天页提前查好的“有没有别的设备在线”，打开时不用先转圈。
    init(otherDevice: Bool? = nil) {
        _hasOtherDevice = State(initialValue: otherDevice)
    }

    private var showsKeyEntry: Bool {
        keyOnly ?? (hasOtherDevice == false && app.recovery == .needsRecoveryKey)
    }

    var body: some View {
        NavigationStack {
            Group {
                if app.verification != nil, !app.verificationIsIncoming {
                    VerificationFlowView(onFinish: { dismiss() })
                } else if showsKeyEntry {
                    // 只能输恢复密码：不让用户先选一遍，直接到输入。
                    RecoveryKeyView(title: "验证这台设备")
                } else if hasOtherDevice == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.beamBackground)
                } else {
                    choices
                }
            }
            .navigationTitle("验证这台设备")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationDestination(for: VerifyRoute.self) { _ in
                RecoveryKeyView()
            }
            #if os(macOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 460)
        #endif
        .task {
            if keyOnly == nil, hasOtherDevice != nil { keyOnly = showsKeyEntry }
            let found = await app.canVerifyWithOtherDevice()
            hasOtherDevice = found
            if keyOnly == nil { keyOnly = showsKeyEntry }
        }
        // 下拉关掉（或 Mac 上点取消）时还在验证：告诉另一台设备取消。
        .onDisappear {
            if !app.verificationIsIncoming { app.closeVerification() }
        }
        // 验证好了（比如在另一台设备上输了恢复密码，或别的途径）：这页没用了。
        // 输恢复密码找回的：输入页亮着绿勾，停一会儿再关。
        // 忘了恢复密码重置的：新的恢复密码正在生成或亮着让用户存，存好（“我已经存好了”）才关。
        .onChange(of: app.deviceVerification) { _, status in
            guard status == .verified, app.verification == nil else { return }
            Task {
                try? await Task.sleep(for: .seconds(0.8))
                if app.unsavedRecoveryKey == nil, !app.isChangingRecovery { dismiss() }
            }
        }
        .onChange(of: app.unsavedRecoveryKey) { _, key in
            if key == nil, app.deviceVerification == .verified, app.verification == nil { dismiss() }
        }
        .interactiveDismissDisabled(app.unsavedRecoveryKey != nil)
    }

    @ViewBuilder private var choices: some View {
        if hasOtherDevice == false, app.recovery != .needsRecoveryKey {
            // 没路可走：照系统空状态说清楚，不留一个空分组。
            ContentUnavailableView(
                "暂时没法验证",
                systemImage: "lock.shield",
                description: Text("这个账号没有别的设备在线，也没开聊天恢复密码。以前的消息看不到，新消息不受影响。")
            )
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 40)
            .background(Color.beamBackground)
        } else {
            List {
                Section {
                    if hasOtherDevice == true {
                        DisclosureButtonRow {
                            Task { await app.startVerification() }
                        } label: {
                            choiceRow("用另一台设备验证", detail: "在已经登录的手机或电脑上点接受，两边比对表情", systemImage: "laptopcomputer.and.iphone")
                        }
                        .accessibilityIdentifier("verify-with-device")
                    }
                    if app.recovery == .needsRecoveryKey {
                        NavigationLink(value: VerifyRoute.recoveryKey) {
                            choiceRow("输入恢复密码", detail: "开启聊天恢复密码时保存的那一串字符", systemImage: "key.fill")
                        }
                    }
                } footer: {
                    Text("验证后能看到以前的消息，你的其他设备也会信任它。")
                }
            }
            .beamGroupedList()
        }
    }

    private func choiceRow(_ title: String, detail: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}

private enum VerifyRoute: Hashable {
    case recoveryKey
}

/// 比对的每一步：等对方接受 → 准备 → 比对表情 → 等对方确认 → 完成；失败时说一句为什么。
struct VerificationFlowView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 点“完成”或关掉之后：收起所在的 Sheet。
    let onFinish: () -> Void

    var body: some View {
        ScrollView {
            content
                .padding(16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
        }
        .background(Color.beamBackground)
        .animation(Motion.standard(reduceMotion), value: app.verification)
        .sensoryFeedback(.success, trigger: app.verification) { _, new in new == .done }
    }

    @ViewBuilder private var content: some View {
        switch app.verification {
        case .waitingForOtherDevice:
            progress("在另一台设备上点“接受”", detail: "打开 Beam 的那台手机或电脑会弹出验证请求。")
        case .preparing, nil:
            progress("正在准备比对…", detail: "两台设备正在交换钥匙。")
        case .comparing(let codes):
            comparing(codes)
        case .confirming:
            progress("等另一台设备确认…", detail: "在另一台设备上也点“一样”。")
        case .done:
            done
        case .failed(let message):
            ContentUnavailableView {
                Label("验证没成功", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("关闭") {
                    app.closeVerification()
                    onFinish()
                }
                .buttonStyle(.glass)
            }
            .padding(.top, 40)
        }
    }

    private func progress(_ title: String, detail: String) -> some View {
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

    private func comparing(_ codes: VerificationCodes) -> some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Text("两边的表情一样吗？")
                    .font(.system(size: 22, weight: .bold))
                Text("看另一台设备上显示的，顺序也要一样。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            switch codes {
            case .emojis(let emojis):
                // 7 个排成上 4 下 3，两行都居中（4 列网格会让第二行挤在左边）。
                VStack(spacing: 16) {
                    ForEach([Array(emojis.indices.prefix(4)), Array(emojis.indices.dropFirst(4))], id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(row, id: \.self) { index in
                                VStack(spacing: 4) {
                                    Text(emojis[index].symbol)
                                        .font(.system(size: 40))
                                    Text(emojis[index].name)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(width: 72)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(emojis[index].name)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .padding(.horizontal, 8)
                .background(Color.beamSurface, in: .rect(cornerRadius: 26, style: .continuous))
            case .decimals(let values):
                Text(values.map { String(format: "%04d", Int($0)) }.joined(separator: "  "))
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 20)
                    .frame(minHeight: 64)
                    .background(Color.beamSurface, in: .rect(cornerRadius: 26, style: .continuous))
            }
            VStack(spacing: 12) {
                Button {
                    Task { await app.answerVerification(matches: true) }
                } label: {
                    OnboardingButtonLabel(title: "一样")
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("verification-match")
                Button("不一样", role: .destructive) {
                    Task { await app.answerVerification(matches: false) }
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("verification-mismatch")
            }
        }
        .padding(.top, 24)
    }

    private var done: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(StatusTone.success.color)
                .accessibilityHidden(true)
            Text("验证好了")
                .font(.system(size: 22, weight: .bold))
            Text("两台设备互相信任了，以前的消息会陆续出现。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                app.closeVerification()
                onFinish()
            } label: {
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
}

/// 主界面上：另一台设备发来验证请求时问一句是不是本人；接受了弹出比对页。
struct IncomingVerificationPrompt: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .alert(
                title,
                isPresented: Binding(
                    get: { app.incomingVerification != nil },
                    // 点按钮时按钮自己处理；这里只防系统把弹窗收了却没回答（按钮先于还是后于这里不一定，放到下一轮）。
                    set: { presented in
                        guard !presented, let id = app.incomingVerification?.id else { return }
                        Task { @MainActor in
                            if app.incomingVerification?.id == id { app.declineIncomingVerification() }
                        }
                    }
                )
            ) {
                Button("是我，接受") { app.acceptIncomingVerification() }
                Button("不是我", role: .cancel) { app.declineIncomingVerification() }
            } message: {
                Text("接受后两边会显示 7 个表情，比对一样就验证好了。不是你本人的设备就点“不是我”。")
            }
            .sheet(isPresented: Binding(
                get: { app.verification != nil && app.verificationIsIncoming },
                set: { presented in if !presented { app.closeVerification() } }
            )) {
                NavigationStack {
                    VerificationFlowView(onFinish: {})
                        .navigationTitle("验证设备")
                        #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #else
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("取消") { app.closeVerification() }
                            }
                        }
                        #endif
                }
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 460)
                #endif
            }
    }

    private var title: String {
        let name = app.incomingVerification?.deviceName ?? "你的另一台设备"
        return "“\(name)”想验证身份"
    }
}
