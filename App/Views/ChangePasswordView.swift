import BeamCore
import SwiftUI

/// “我 → 登录密码”：改账号密码。服务器要当前密码确认是本人；可以顺便让别的设备都退出（丢了设备、密码泄露时用）。
/// 聊天恢复密码是另一回事，不受影响。
/// 关联了苹果的账号可能从来没设过密码（用苹果注册的）：默认用苹果确认，不要当前密码。
struct ChangePasswordView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var repeated = ""
    @State private var signOutOthers = false
    @State private var isWorking = false
    @State private var error: String?
    @State private var isDone = false
    @State private var isResetting = false
    /// 关联了苹果，但想用当前密码改（能顺便让别的设备退出）。
    @State private var prefersPassword = false
    @FocusState private var focused: Field?

    private var usesApple: Bool { AppleSignIn.isSupported && app.appleLinked == true && !prefersPassword }

    private enum Field { case current, new, repeated }

    var body: some View {
        BeamForm {
            if isDone {
                done
            } else {
                fields
            }
        }
        .formStyle(.grouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("登录密码")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .onAppear { focused = .current }
        #endif
        .hidesTabBarWithTransition()
        .task { await app.refreshEmail() }
        .sheet(isPresented: $isResetting) {
            ResetPasswordSheet { _ in
                signOutOthers = false
                switchMethod(toPassword: false)
                isDone = true
            }
        }
        .onChange(of: current) { error = nil }
        .onChange(of: new) { error = nil }
        .onChange(of: repeated) { error = nil }
        .animation(Motion.snappy(reduceMotion), value: isDone)
        .animation(Motion.snappy(reduceMotion), value: usesApple)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    private var fields: some View {
        if !usesApple {
            Section {
                SecureField("当前密码", text: $current)
                    .textContentType(.password)
                    .focused($focused, equals: .current)
                    .submitLabel(.next)
                    .onSubmit { focused = .new }
                    .accessibilityIdentifier("password-current")
            } footer: {
                if prefersPassword {
                    Button("不记得了，用 Apple 确认") { switchMethod(toPassword: false) }
                        .font(.footnote)
                        .buttonStyle(.borderless)
                } else if app.boundEmail?.address != nil {
                    Button("忘了密码，用邮箱重置") { isResetting = true }
                        .font(.footnote)
                        .buttonStyle(.borderless)
                }
            }
        }
        Section {
            SecureField("新密码", text: $new)
                .textContentType(.newPassword)
                .focused($focused, equals: .new)
                .submitLabel(.next)
                .onSubmit { focused = .repeated }
                .accessibilityIdentifier("password-new")
            SecureField("再输一次", text: $repeated)
                .textContentType(.newPassword)
                .focused($focused, equals: .repeated)
                .submitLabel(.done)
                .onSubmit(submit)
                .accessibilityIdentifier("password-repeat")
        } footer: {
            if let error {
                Text(error).foregroundStyle(Color.beamDanger)
            } else if usesApple {
                VStack(alignment: .leading, spacing: 8) {
                    Text("至少 8 位。提交时用 Apple 确认是你本人，不用原来的密码。设好后能在别的设备上用它登录，扫码登录电脑、移除设备也要用。")
                    Button("记得当前密码，用它来改") { switchMethod(toPassword: true) }
                        .font(.footnote)
                        .buttonStyle(.borderless)
                }
            } else {
                Text("至少 8 位。通行密钥和加密聊天不受影响。")
            }
        }
        if !usesApple {
            Section {
                Toggle("让其他设备都重新登录", isOn: $signOutOthers)
            } footer: {
                Text("丢了设备或者担心密码泄露时打开。这台设备不受影响，其他设备要用新密码重新登录。")
            }
        }
        // 填了东西的页面要有看得出是按钮的提交（规范硬规则 17）。
        Section {
            Button(action: submit) {
                OnboardingButtonLabel(title: usesApple ? String(localized: "设置密码") : String(localized: "修改密码"), isWorking: isWorking)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(isWorking || (current.isEmpty && !usesApple) || new.isEmpty || repeated.isEmpty)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    @ViewBuilder
    private var done: some View {
        Section {
            StatusCard(
                tone: .success,
                title: String(localized: "密码改好了"),
                detail: signOutOthers ? String(localized: "其他设备要用新密码重新登录。") : String(localized: "下次在新设备上登录用新密码。")
            )
        }
        Section {
            Button { dismiss() } label: {
                OnboardingButtonLabel(title: String(localized: "完成"))
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private func switchMethod(toPassword: Bool) {
        guard !isWorking else { return }
        current = ""
        error = nil
        signOutOthers = false
        prefersPassword = toPassword
    }

    private func submit() {
        guard !isWorking, usesApple || !current.isEmpty else { return }
        guard new.count >= 8 else {
            error = String(localized: "新密码至少 8 位")
            focused = .new
            return
        }
        guard new == repeated else {
            error = String(localized: "两次输的新密码不一样")
            focused = .repeated
            return
        }
        guard usesApple || new != current else {
            error = String(localized: "新密码和当前密码一样")
            focused = .new
            return
        }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                if usesApple {
                    try await app.setPasswordWithApple(new)
                } else {
                    try await app.changePassword(current: current, new: new, signOutOtherDevices: signOutOthers)
                }
                current = ""
                new = ""
                repeated = ""
                focused = nil
                isDone = true
            } catch is CancellationError {
            } catch MatrixAccountError.wrongCredentials {
                error = String(localized: "当前密码不对")
                focused = .current
            } catch let failure as MatrixAccountError {
                error = failure.message
            } catch let failure as AppleSignInError {
                error = failure.userMessage
            } catch {
                self.error = String(localized: "没改成，稍后再试")
            }
        }
    }
}
