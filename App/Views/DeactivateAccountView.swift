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
    /// 服务器不收密码确认（只认网页确认）：改成去账号管理网页注销。
    @State private var needsBrowser = false
    @State private var isOpeningBrowser = false
    @FocusState private var focused: Bool
    @Environment(\.openURL) private var openURL

    private var usesBrowser: Bool { needsBrowser }

    var body: some View {
        BeamForm {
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
            if usesBrowser {
                browserSection
            } else {
                passwordSections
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

    /// 服务器不收密码确认：到服务器的账号管理网页上注销（网页上会再确认一次）。
    @ViewBuilder private var browserSection: some View {
        Section {
            Button(action: openAccountPage) {
                OnboardingButtonLabel(title: String(localized: "到账号管理网页注销"), isWorking: isOpeningBrowser)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .tint(StatusTone.danger.color)
            .disabled(isOpeningBrowser || app.isChangingRecovery)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } footer: {
            if let error {
                Text(error).foregroundStyle(StatusTone.danger.color)
            } else {
                Text("这个账号要在服务器的账号管理网页上注销。注销后回到 Beam，这台设备会自动退出。网页上注销时，服务器上的钥匙备份不会先删（备份用你的恢复密码加密，服务器解不开）。")
            }
        }
    }

    private func openAccountPage() {
        guard !isOpeningBrowser else { return }
        isOpeningBrowser = true
        error = nil
        Task {
            defer { isOpeningBrowser = false }
            if let url = await app.accountDeactivationURL() {
                openURL(url)
            } else {
                error = String(localized: "这个服务器没给出账号管理网页，请联系服务器管理员注销。")
            }
        }
    }

    @ViewBuilder private var passwordSections: some View {
            Section {
                SecureField("登录密码", text: $password)
                    .textContentType(.password)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(askToConfirm)
                    .accessibilityIdentifier("deactivate-password")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let error {
                        Text(error).foregroundStyle(StatusTone.danger.color)
                    } else {
                        Text("输入登录密码确认是你本人（不是聊天恢复密码）。")
                    }
                    // 扫码登录的这台设备：账号可能根本没设过密码（比如在别的服务器上用网页登录注册的）。
                    if app.session?.usesOAuth == true {
                        Button("没有登录密码？到账号管理网页注销") { needsBrowser = true }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                    }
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
            } catch MatrixAccountError.deactivationUnsupported {
                // 服务器不收密码确认：有账号管理网页就换成去网页注销，没有才说联系管理员。
                if await app.accountDeactivationURL() != nil {
                    needsBrowser = true
                } else {
                    error = MatrixAccountError.deactivationUnsupported.message
                }
            } catch let failure as MatrixAccountError {
                error = failure.message
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
