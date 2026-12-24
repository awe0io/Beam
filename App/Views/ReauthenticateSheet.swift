import BeamCore
import SwiftUI

/// 软退出后盖在主界面上：服务器作废了令牌，但这台设备和本机的聊天记录、钥匙都还在，
/// 输入密码就接着用（同一个设备 ID）。不想输也可以退出这个账号（本机数据删掉）。
struct ReauthenticateSheet: View {
    @Environment(AppModel.self) private var app
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var isConfirmingSignOut = false
    /// 这台服务器能用邮箱自己重置密码。
    @State private var canReset = false
    @State private var isResetting = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            BeamForm {
                Section {
                    StatusCard(
                        tone: .progress,
                        title: String(localized: "登录已过期"),
                        detail: String(localized: "服务器要求重新输入密码。这台设备上的聊天记录都还在，输入后接着用。")
                    )
                }
                Section {
                    // 登录认邮箱；不知道邮箱（没绑、这次没问到）才写账户 ID。
                    if let email = app.boundEmail?.address {
                        LabeledContent("邮箱", value: email)
                    } else if let session = app.session {
                        LabeledContent("账户 ID", value: app.handle(session.userID.description))
                    }
                    SecureField("密码", text: $password)
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.continue)
                        .onSubmit { submit() }
                        .onChange(of: password) { error = nil }
                        .accessibilityIdentifier("reauth-password")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let error { Text(error).foregroundStyle(Color.beamDanger) }
                        if canReset {
                            Button("忘了密码") { isResetting = true }
                                .font(.footnote)
                                .buttonStyle(.borderless)
                                .disabled(isWorking)
                        }
                    }
                }
                // 填了东西的页面要有看得出是按钮的提交（规范硬规则 17），不是一行灰字。
                Section {
                    Button { submit() } label: {
                        OnboardingButtonLabel(title: String(localized: "继续"), isWorking: isWorking)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(isWorking || password.isEmpty)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                #if os(iOS)
                if offersApple {
                    Section {
                        AppleContinueButton { submit(usingApple: true) }
                            .disabled(isWorking)
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                    }
                }
                #endif
                Section {
                    Button("退出这个账号", role: .destructive) { isConfirmingSignOut = true }
                        .disabled(isWorking || app.isSigningOut)
                        .confirmationDialog("退出这个账号？", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
                            Button("退出并删除本机记录", role: .destructive) { Task { await app.signOut() } }
                        } message: {
                            Text("这台设备上的聊天记录会删掉。开启过通行密钥的话，重新登录后用通行密钥还能恢复以前的消息。")
                        }
                } footer: {
                    if canReset {
                        Text("服务器已经移除了这台设备时用。")
                    } else {
                        Text("忘了密码（这台服务器不能自己找回，可以请管理员重置），或者服务器已经移除了这台设备时用。")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("输入密码")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .onAppear { focused = true }
        .task { await app.refreshAppleOffer() }
        .task {
            guard let server = app.session?.homeserver else { return }
            canReset = (try? await app.matrix.emailSupport(on: server))?.sendsCodes == true
        }
        .sheet(isPresented: $isResetting) {
            ResetPasswordSheet { new in
                password = new
                submit()
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 380)
        #endif
    }

    /// 关联过苹果（或者还没问到）的，不用密码也能接着用。
    private var offersApple: Bool {
        app.offersApple && app.appleLinked != false && app.session?.homeserver == SignInModel.defaultServerURL
    }

    private func submit(usingApple: Bool = false) {
        guard !isWorking, usingApple || !password.isEmpty else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                if usingApple {
                    try await app.reauthenticateWithApple()
                } else {
                    try await app.reauthenticate(password: password)
                }
                password = ""
            } catch is CancellationError {
            } catch let failure as MatrixAccountError {
                // 密码不对是最常见的；服务器换了设备的话只能退出重登。
                error = failure.message
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
