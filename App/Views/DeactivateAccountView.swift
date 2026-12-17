import BeamCore
import SwiftUI

/// “我 → 注销账号”（上架要求 App 内能注销，#49）：先说清楚注销后会怎样，输登录密码确认，再红字二次确认。
/// 服务器停用账号、作废所有设备；成功后本机聊天数据删掉，回到登录页。
struct DeactivateAccountView: View {
    @Environment(AppModel.self) private var app
    @State private var password = ""
    @State private var isWorking = false
    @State private var isConfirming = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("注销后：", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(StatusTone.danger.color)
                    ForEach(Self.consequences, id: \.self) { line in
                        Text("· \(line)")
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            Section {
                SecureField("登录密码", text: $password)
                    .textContentType(.password)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(askToConfirm)
                    .accessibilityIdentifier("deactivate-password")
            } footer: {
                if let error {
                    Text(error).foregroundStyle(StatusTone.danger.color)
                } else {
                    Text("输入登录密码确认是你本人（不是聊天恢复密码）。")
                }
            }
            Section {
                Button(role: .destructive, action: askToConfirm) {
                    OnboardingButtonLabel(title: String(localized: "注销账号"), isWorking: isWorking)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .tint(StatusTone.danger.color)
                .disabled(isWorking || password.isEmpty || app.isChangingRecovery)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        }
        .formStyle(.grouped)
        .navigationTitle("注销账号")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .hidesTabBarWithTransition()
        .onChange(of: password) { error = nil }
        .confirmationDialog("确定注销账号？", isPresented: $isConfirming, titleVisibility: .visible) {
            Button("注销", role: .destructive, action: submit)
        } message: {
            Text("注销后不能恢复，这个用户名也不能再注册。")
        }
    }

    private static let consequences = [
        String(localized: "账号停用，不能再登录，用户名不能再注册。"),
        String(localized: "所有登录着的设备都会退出，这台设备上的聊天记录会删掉。"),
        String(localized: "服务器上的钥匙备份马上删掉，你的资料清空；你传过的照片和文件随后从服务器删掉，别人那边也打不开了。"),
        String(localized: "已经发到别人设备上的消息不受影响。"),
        String(localized: "不能撤销。"),
    ]

    private func askToConfirm() {
        guard !isWorking, !password.isEmpty else { return }
        focused = false
        isConfirming = true
    }

    private func submit() {
        guard !isWorking, !password.isEmpty else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                // 成功后 session 清空，整个主界面换成登录页，这一页跟着没了。
                try await app.deactivateAccount(password: password)
            } catch MatrixAccountError.wrongCredentials {
                error = String(localized: "登录密码不对")
                focused = true
            } catch let failure as MatrixAccountError {
                error = failure.message
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
