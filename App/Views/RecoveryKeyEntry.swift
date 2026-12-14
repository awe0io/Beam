import BeamCore
import SwiftUI

/// 输入聊天恢复密码，找回以前的消息（验证这台设备时、“我 → 聊天恢复密码”里都用它）。
///
/// 不用一格一格的表单：一句说明、一个输入框、键盘上方一颗玻璃胶囊提交（照登录页）。
/// 进来就弹键盘；输入或粘贴时自动每 4 个一组，下面数着位数，输到恢复密码里没有的字符当场说；
/// 粘贴一整串对的就直接提交。没找回来输入框晃一下、震一下，内容不清空；
/// 找回来了亮绿勾、震一下，停一会儿再让外面换页（`succeeded`），不是“啪”一下没了。
struct RecoveryKeyEntry: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Binding var succeeded: Bool
    @State private var isConfirmingReset = false
    @State private var isEnteringResetPassword = false
    @State private var resetApprovalURL: URL?
    @State private var isResetting = false
    @State private var input = ""
    @State private var error: String?
    @State private var isWorking = false
    @State private var rejections = 0
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("输入开启聊天恢复密码时保存的那串字符（不是登录密码），这台设备就能看到以前的消息。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                field
                status
            }
            .padding(16)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.beamBackground)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                submit
                if !succeeded {
                    // 和上面的提交一样大，次要的用普通玻璃。
                    Button { isConfirmingReset = true } label: {
                        ButtonLabel(title: "忘了恢复密码？")
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                        .disabled(isWorking || isResetting || app.chat == nil)
                        .accessibilityIdentifier("recovery-key-forgot")
                }
            }
            .padding(.vertical, 12)
        }
        .confirmationDialog("忘了恢复密码？", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("重置，生成新的恢复密码", role: .destructive, action: startReset)
        } message: {
            Text("以前的加密消息在这台设备上就再也看不到了（还登录着的其他设备上能看的不受影响），联系人会看到你的安全身份变了。以后的新消息照常。")
        }
        .sheet(isPresented: $isEnteringResetPassword) {
            IdentityResetPasswordSheet { password in
                try await app.finishIdentityReset(password: password)
            } onCancel: {
                Task { await app.cancelIdentityReset() }
            }
        }
        .alert("在浏览器里批准", isPresented: approvalBinding) {
            Button("已经批准了") { finishReset(password: nil) }
            Button("取消", role: .cancel) { Task { await app.cancelIdentityReset() } }
        } message: {
            Text("服务器要你在浏览器里确认是本人。批准后回到这里继续。")
        }
        .animation(Motion.snappy(reduceMotion), value: error)
        .animation(Motion.standard(reduceMotion), value: succeeded)
        .sensoryFeedback(.error, trigger: rejections)
        .sensoryFeedback(.success, trigger: succeeded) { _, new in new }
        .onAppear { if !succeeded { focused = true } }
    }

    private var field: some View {
        TextField("EsTc LW2K PGiF …", text: $input, axis: .vertical)
            .font(.body.monospaced())
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.asciiCapable)
            #endif
            .lineLimit(3...4)
            .focused($focused)
            .disabled(succeeded)
            .onChange(of: input) { _, new in inputChanged(new) }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(Color.beamSurface, in: RoundedRectangle(cornerRadius: 26))
            .overlay {
                RoundedRectangle(cornerRadius: 26)
                    .strokeBorder(Color.red, lineWidth: 1)
                    .opacity(error == nil && invalid.isEmpty ? 0 : 1)
            }
            .modifier(Shake(trigger: reduceMotion ? 0 : rejections))
            .accessibilityIdentifier("recovery-key-input")
    }

    /// 输入框下面一行：位数 / 字符不对 / 没找回来的原因 / 找回来了；右边“粘贴”。
    private var status: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if succeeded {
                    Label("找回来了，以前的消息正在同步", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(StatusTone.success.color)
                } else if let error {
                    Text(error)
                        .foregroundStyle(.red)
                } else if !invalid.isEmpty {
                    Text("恢复密码里没有“\(String(invalid))”，看看是不是看错了")
                        .foregroundStyle(.red)
                } else if RecoveryKeyFormat.isComplete(input) {
                    Label("位数对了", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(StatusTone.success.color)
                } else {
                    Text("\(RecoveryKeyFormat.count(input)) / \(RecoveryKeyFormat.length)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !succeeded {
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    Task { @MainActor in pasted(text) }
                }
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .labelStyle(.titleAndIcon)
            }
        }
        .padding(.horizontal, 20)
    }

    private var submit: some View {
        Button(action: recover) {
            OnboardingButtonLabel(title: succeeded ? "找回来了" : "找回以前的消息", isWorking: isWorking)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .disabled(!canSubmit)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("recovery-key-submit")
    }

    private var invalid: [Character] { RecoveryKeyFormat.invalidCharacters(input) }

    private var approvalBinding: Binding<Bool> {
        Binding(get: { resetApprovalURL != nil }, set: { if !$0 { resetApprovalURL = nil } })
    }

    private func startReset() {
        guard !isResetting else { return }
        isResetting = true
        error = nil
        Task {
            defer { isResetting = false }
            do {
                switch try await app.startIdentityReset() {
                case .none:
                    try await app.finishIdentityReset(password: nil)
                case .password:
                    isEnteringResetPassword = true
                case .browser(let url):
                    openURL(url)
                    resetApprovalURL = url
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func finishReset(password: String?) {
        Task {
            do {
                try await app.finishIdentityReset(password: password)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// 不强求 48 位才让点：万一 SDK 换了格式也不会把人卡死，对不对交给服务器上的备份判断。
    private var canSubmit: Bool {
        !isWorking && !succeeded && app.chat != nil && RecoveryKeyFormat.count(input) > 0 && invalid.isEmpty
    }

    private func inputChanged(_ new: String) {
        error = nil
        // 多行输入框的回车是换行：当成“提交”。
        let submitted = new.contains("\n")
        let formatted = RecoveryKeyFormat.grouped(new)
        if formatted != new { input = formatted }
        if submitted, canSubmit { recover() }
    }

    private func pasted(_ text: String) {
        input = RecoveryKeyFormat.grouped(text)
        if RecoveryKeyFormat.isComplete(input), canSubmit { recover() }
    }

    private func recover() {
        let key = input
        guard canSubmit, let chat = app.chat else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await chat.recover(with: key)
                focused = false
                succeeded = true
            } catch {
                self.error = error.localizedDescription
                rejections += 1
            }
        }
    }
}

/// 重置加密身份前输登录密码（服务器要确认是本人）。
private struct IdentityResetPasswordSheet: View {
    let onSubmit: (String) async throws -> Void
    let onCancel: () -> Void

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
                    .textContentType(.password)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(submit)
                    .onChange(of: password) { error = nil }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 52)
                    .background(Color.beamSurface, in: RoundedRectangle(cornerRadius: 26))
                    .accessibilityIdentifier("identity-reset-password")
                Group {
                    if let error {
                        Text(error).foregroundStyle(.red)
                    } else {
                        Text("服务器要确认是你本人在重置。")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
                .padding(.horizontal, 20)
                Button(action: submit) {
                    OnboardingButtonLabel(title: "重置", isWorking: isWorking)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .tint(.red)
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
                }
            }
            #endif
        }
        .onAppear { focused = true }
        .onDisappear { if !finished { onCancel() } }
        #if os(iOS)
        .presentationDetents([.medium])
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
                self.error = error.localizedDescription
            }
        }
    }
}
