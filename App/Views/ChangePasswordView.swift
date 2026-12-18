import BeamCore
import SwiftUI

/// “我 → 登录密码”：改账号密码。服务器要当前密码确认是本人；可以顺便让别的设备都退出（丢了设备、密码泄露时用）。
/// 聊天恢复密码是另一回事，不受影响。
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
    @FocusState private var focused: Field?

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
        .onChange(of: current) { error = nil }
        .onChange(of: new) { error = nil }
        .onChange(of: repeated) { error = nil }
        .animation(Motion.snappy(reduceMotion), value: isDone)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    private var fields: some View {
        Section {
            SecureField("当前密码", text: $current)
                .textContentType(.password)
                .focused($focused, equals: .current)
                .submitLabel(.next)
                .onSubmit { focused = .new }
                .accessibilityIdentifier("password-current")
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
            } else {
                Text("至少 8 位。聊天恢复密码不受影响。")
            }
        }
        Section {
            Toggle("让其他设备都重新登录", isOn: $signOutOthers)
        } footer: {
            Text("丢了设备或者担心密码泄露时打开。这台设备不受影响，其他设备要用新密码重新登录。")
        }
        // 填了东西的页面要有看得出是按钮的提交（规范硬规则 17）。
        Section {
            Button(action: submit) {
                OnboardingButtonLabel(title: String(localized: "修改密码"), isWorking: isWorking)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(isWorking || current.isEmpty || new.isEmpty || repeated.isEmpty)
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

    private func submit() {
        guard !isWorking, !current.isEmpty else { return }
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
        guard new != current else {
            error = String(localized: "新密码和当前密码一样")
            focused = .new
            return
        }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.changePassword(current: current, new: new, signOutOtherDevices: signOutOthers)
                current = ""
                new = ""
                repeated = ""
                focused = nil
                isDone = true
            } catch MatrixAccountError.wrongCredentials {
                error = String(localized: "当前密码不对")
                focused = .current
            } catch let failure as MatrixAccountError {
                error = failure.message
            } catch {
                self.error = String(localized: "没改成，稍后再试")
            }
        }
    }
}
