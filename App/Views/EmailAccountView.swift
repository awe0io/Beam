import BeamCore
import SwiftUI

/// 表单里“邮箱 → 发送验证码 → 填码”这几行。换邮箱、登录后忘了密码共用（登录页一步一屏，另外画）。
private struct EmailCodeSection: View {
    let emailCode: EmailCode
    let purpose: EmailCodePurpose
    let emailLabel: String
    let note: String
    @Binding var email: String
    @Binding var code: String
    @Binding var error: String?
    var isLocked = false

    @Environment(AppModel.self) private var app
    @State private var isSending = false
    @FocusState private var focused: Field?

    private enum Field { case email, code }

    private var isSent: Bool { EmailCode.email(from: email).map { emailCode.isSent(to: $0, for: purpose) } ?? false }

    var body: some View {
        MeSection {
            MeFieldRow { focused = .email } field: {
                TextField(emailLabel, text: $email, prompt: Text(verbatim: "name@example.com"))
                    .textContentType(purpose == .changeEmail ? .emailAddress : .username)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    #endif
                    .focused($focused, equals: .email)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .onChange(of: email) { error = nil }
                    .accessibilityIdentifier("email-address")
            }
            MeDivider(inset: 20)
            if isSent {
                MeFieldRow { focused = .code } field: {
                    TextField("6 位验证码", text: $code)
                        .monospacedDigit()
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        #endif
                        .focused($focused, equals: .code)
                        .onChange(of: code) { _, new in
                            let digits = EmailCode.code(from: new)
                            if digits != new { code = digits }
                            error = nil
                        }
                        .accessibilityIdentifier("email-code")
                }
                MeDivider(inset: 20)
            }
            // 只在等重发时走秒。
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let wait = isSent ? emailCode.wait(at: context.date) : 0
                MeActionRow(
                    title: wait > 0 ? String(localized: "\(wait) 秒后可以重新发送")
                        : isSent ? String(localized: "重新发送") : String(localized: "发送验证码"),
                    isWorking: isSending, action: send)
                    .monospacedDigit()
                    .disabled(wait > 0 || isSending || EmailCode.email(from: email) == nil)
            }
            .accessibilityIdentifier("email-send")
        } footer: {
            if let error {
                Text(error).foregroundStyle(Color.beamDanger)
            } else if isSent {
                Text("验证码 10 分钟内有效；没收到就看看垃圾邮件。")
            } else {
                Text(note)
            }
        }
        .disabled(isLocked)
    }

    private func send() {
        guard !isSending, let server = app.session?.homeserver else { return }
        guard let address = EmailCode.email(from: email) else {
            error = MatrixAccountError.invalidEmail.message
            return
        }
        // 键盘上的“发送”不受按钮上的倒计时管：刚发过就去填码。再发一封，手上那封里的码就作废了。
        if emailCode.isSent(to: address, for: purpose), emailCode.wait(at: .now) > 0 {
            focused = .code
            return
        }
        isSending = true
        error = nil
        Task {
            defer { isSending = false }
            do {
                try await emailCode.send(to: address, for: purpose, on: server, with: app)
                code = ""
                focused = .code
            } catch is CancellationError {
            } catch {
                self.error = error.userMessage
            }
        }
    }
}

/// “我 → 邮箱”：看登录用的邮箱、换一个。换要登录密码和新邮箱收到的验证码。
struct EmailAccountView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var emailCode = EmailCode()
    @State private var email = ""
    @State private var code = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var passwordError: String?
    @State private var isDone = false
    @FocusState private var passwordFocused: Bool

    private var bound: String? { app.boundEmail?.address }

    var body: some View {
        MePage(String(localized: "邮箱")) {
            if let bound {
                MeSection {
                    MeRow { StatusCard(tone: .success, title: bound, detail: detail(of: bound)) } trailing: { EmptyView() }
                }
            }
            if isDone {
                MeSection {
                    MeRow { Text("邮箱换好了，下次用新邮箱登录。").foregroundStyle(StatusTone.success.color) } trailing: { EmptyView() }
                }
            } else {
                EmailCodeSection(
                    emailCode: emailCode, purpose: .changeEmail,
                    emailLabel: bound == nil ? String(localized: "邮箱") : String(localized: "新邮箱"),
                    note: bound == nil ? String(localized: "绑定后用它登录，忘了密码也靠它找回。别的用户看不到。")
                        : String(localized: "换好后用新邮箱登录，原来的就不能登录了。"),
                    email: $email, code: $code, error: $error, isLocked: isWorking)
                MeSection {
                    MeFieldRow { passwordFocused = true } field: {
                        SecureField("登录密码", text: $password)
                            .textContentType(.password)
                            .focused($passwordFocused)
                            .submitLabel(.done)
                            .onSubmit(submit)
                            .onChange(of: password) { passwordError = nil }
                            .accessibilityIdentifier("email-password")
                    }
                } footer: {
                    if let passwordError {
                        Text(passwordError).foregroundStyle(Color.beamDanger)
                    } else if app.appleLinked == true {
                        Text(AppleSignIn.passwordHint)
                    } else {
                        Text("确认是你本人。")
                    }
                }
                MeSubmitButton(title: bound == nil ? String(localized: "绑定邮箱") : String(localized: "换邮箱"), isWorking: isWorking, action: submit)
                    .disabled(isWorking || password.isEmpty || code.count != EmailCode.length)
            }
        }
        .animation(Motion.snappy(reduceMotion), value: isDone)
        .task { await app.refreshEmail() }
    }

    private func detail(of email: String) -> String {
        email.lowercased().hasSuffix("@privaterelay.appleid.com")
            ? String(localized: "用它登录、找回密码。这是 Apple 的隐藏邮件地址，发到这里的信会转到你的真邮箱。")
            : String(localized: "用它登录、找回密码。别的用户看不到。")
    }

    private func submit() {
        guard !isWorking, !password.isEmpty, code.count == EmailCode.length, let server = app.session?.homeserver else { return }
        // 发完码又改了邮箱：换的会是发过码的那个，先让他重新发。
        guard let address = EmailCode.email(from: email), emailCode.isSent(to: address, for: .changeEmail) else {
            error = String(localized: "先给这个邮箱发验证码")
            return
        }
        isWorking = true
        error = nil
        passwordError = nil
        Task {
            defer { isWorking = false }
            do {
                try await emailCode.verify(code, on: server, with: app)
                guard let proof = emailCode.proof else { return }
                try await app.changeEmail(password: password, proof: proof)
                password = ""
                isDone = true
            } catch is CancellationError {
            } catch MatrixAccountError.wrongCredentials {
                passwordError = String(localized: "登录密码不对")
            } catch {
                if error as? MatrixAccountError == .registrationExpired {
                    emailCode.forget()
                    code = ""
                }
                self.error = error.userMessage
            }
        }
    }
}

/// 登录着（或者登录过期了）忘了登录密码：用邮箱验证码设一个新的。
/// 不能在这里让别的设备退出：没用原来的密码，服务器分不出哪台是这台，会连这台一起退出。
struct ResetPasswordSheet: View {
    /// 设好了，把新密码交回去。
    let onDone: (String) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var emailCode = EmailCode()
    @State private var email = ""
    @State private var code = ""
    @State private var new = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var passwordError: String?
    @FocusState private var passwordFocused: Bool

    var body: some View {
        NavigationStack {
            // 换邮箱页和这个面板共用 `EmailCodeSection`，一起用“我”那套卡片。
            MePage(String(localized: "重置登录密码"), hidesTabBar: false) {
                EmailCodeSection(
                    emailCode: emailCode, purpose: .resetPassword,
                    emailLabel: String(localized: "邮箱"), note: String(localized: "填这个账号的邮箱。"),
                    email: $email, code: $code, error: $error, isLocked: isWorking)
                MeSection {
                    MeFieldRow { passwordFocused = true } field: {
                        SecureField("新密码", text: $new)
                            .textContentType(.newPassword)
                            .focused($passwordFocused)
                            .submitLabel(.done)
                            .onSubmit(submit)
                            .onChange(of: new) { passwordError = nil }
                            .accessibilityIdentifier("reset-new-password")
                    }
                } footer: {
                    if let passwordError {
                        Text(passwordError).foregroundStyle(Color.beamDanger)
                    } else {
                        Text("至少 8 位。通行密钥和加密聊天不受影响。")
                    }
                }
                MeSubmitButton(title: String(localized: "重置密码"), isWorking: isWorking, action: submit)
                    .disabled(isWorking || new.isEmpty || code.count != EmailCode.length)
            }
            #if os(macOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            #endif
        }
        .onAppear { if email.isEmpty { email = app.boundEmail?.address ?? "" } }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 380)
        #endif
    }

    private func submit() {
        guard !isWorking, code.count == EmailCode.length, let server = app.session?.homeserver else { return }
        guard new.count >= 8 else {
            passwordError = String(localized: "新密码至少 8 位")
            return
        }
        guard let address = EmailCode.email(from: email), emailCode.isSent(to: address, for: .resetPassword) else {
            error = String(localized: "先给这个邮箱发验证码")
            return
        }
        isWorking = true
        error = nil
        passwordError = nil
        Task {
            defer { isWorking = false }
            do {
                try await emailCode.verify(code, on: server, with: app)
                guard let proof = emailCode.proof else { return }
                try await app.matrix.resetPassword(new, proof: proof, signOutOtherDevices: false, on: server)
                dismiss()
                onDone(new)
            } catch is CancellationError {
            } catch MatrixAccountError.weakPassword {
                passwordError = MatrixAccountError.weakPassword.message
            } catch {
                if error as? MatrixAccountError == .registrationExpired {
                    emailCode.forget()
                    code = ""
                }
                self.error = error.userMessage
            }
        }
    }
}
