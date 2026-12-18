import SwiftUI

/// 分步登录 / 注册（硬规则 18）：（登录 / 注册）→ 用户名 → 密码 →（注册时）邀请码，一次一项。
/// 默认用 Beam 的服务器、不提服务器；“用自己的服务器”才多一步填域名。
/// 输入时当场校验（合格了框里出现绿勾，服务器一步在后台找服务器时转圈），提交时按钮就地转圈；
/// 没过或服务器拒绝就晃一下、给警告触感、出一句人话；过了给成功触感、进下一步；
/// 做完的项收成顶部的小条，点了回去改。减弱动态效果时只淡入淡出，不晃。
struct SignInView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = SignInModel()
    /// 注册时设密码可以点眼睛看一眼，确认没打错。
    @State private var showsPassword = false
    @FocusState private var focusedStep: SignInModel.Step?
    /// 电脑上“用手机扫码登录”的 Sheet。
    @State private var isShowingQRSignIn = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let notice = app.signInNotice {
                        noticeCard(notice)
                            .transition(.opacity)
                    }
                    if !model.completed.isEmpty {
                        completedSteps
                            .transition(.opacity)
                    }
                    question
                        .id(model.step)
                        .transition(stepTransition)
                }
                .padding(16)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(Motion.standard(reduceMotion), value: model.step)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.beamBackground)
            .navigationTitle(model.mode == .register ? String(localized: "注册") : String(localized: "登录"))
            .beamLargeTitle()
            .safeAreaInset(edge: .bottom) {
                if model.step != .mode {
                    submitButton
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .sensoryFeedback(.success, trigger: model.confirmations)
        .sensoryFeedback(.warning, trigger: model.rejections)
        .onAppear {
            focusedStep = model.step
            model.serverTextChanged(using: app)
        }
        .onChange(of: model.step) { _, step in focusedStep = step }
        // 等服务器时输入框禁用会丢焦点，等完了放回去。
        .onChange(of: model.isWorking) { _, working in
            if !working { focusedStep = model.step }
        }
        .onChange(of: model.serverText) { model.serverTextChanged(using: app) }
        .onChange(of: model.usernameText) { inputChanged() }
        .onChange(of: model.password) { inputChanged() }
        .onChange(of: model.inviteCode) {
            inputChanged()
            model.inviteCodeChanged()
        }
        .sheet(isPresented: $isShowingQRSignIn) {
            if let server = model.server {
                QRSignInView(homeserver: server)
            }
        }
    }

    private func inputChanged() {
        model.inputChanged()
        app.dismissSignInNotice()
    }

    /// 被服务器退出时的一句提醒（蓝字：提醒，不是出错）。白底，和下面的输入框同宽、左对齐，不铺状态色底（硬规则 15）。
    private func noticeCard(_ text: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(StatusTone.progress.color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(StatusTone.progress.color)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 44)
        .background(Color.beamSurface, in: .beamCard)
        .accessibilityElement(children: .combine)
    }

    private var stepTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                // 往前从右边进来，往回从左边进来（像导航的推入和返回）。
                insertion: .move(edge: model.movedBack ? .leading : .trailing).combined(with: .opacity),
                removal: .opacity)
    }

    // MARK: 做完的步骤

    private var completedSteps: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.completed) { item in
                Button {
                    model.edit(item.step)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(item.step.label)
                            .foregroundStyle(.secondary)
                        Text(item.value)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Image(systemName: "pencil")
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(Color.beamSurface, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking)
                .accessibilityLabel("\(item.step.label)：\(item.value)")
                .accessibilityHint("回去修改")
            }
        }
    }

    // MARK: 当前这一步

    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.question)
                    .font(.title2.bold())
                Text(model.hint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if model.step == .mode {
                modeChoices
            } else {
                field
            }
            // 自己的服务器填到一半想回来：小号胶囊（硬规则 2、19），回到刚才那一步。
            if model.step == .server {
                Button("改用 Beam 的服务器") { model.useBeamServer() }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("signin-use-beam-server")
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Color.beamDanger)
                    .transition(.opacity)
            }
            if model.step == .invite, let hint = model.inviteServerHint {
                Label(hint, systemImage: "info.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(StatusTone.progress.color)
                    .transition(.opacity)
            }
            // 没有邮箱，找回不了密码：在登录输错的地方直说怎么办。
            if model.mode == .signIn, model.step == .password {
                Text("忘了密码：Beam 不收邮箱，没法自己找回，请服务器管理员帮你重置。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // 注册提交前（密码这一步可能就直接注册了）明确告诉用户同意哪些条款（App Store 1.2）。
            if model.mode == .register, model.step == .password || model.step == .invite {
                LegalLinksText(prefix: String(localized: "注册即表示同意"), alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(Motion.snappy(reduceMotion), value: model.error)
    }

    private var field: some View {
        HStack(spacing: 12) {
            input
                // Mac 默认的带框样式会在自己画的底里再画一圈框（DESIGN.md 平台差异）。
                .textFieldStyle(.plain)
                .focused($focusedStep, equals: model.step)
                .onSubmit(submit)
                .submitLabel(model.submitsForm ? .go : .next)
                .autocorrectionDisabled()
                .modifier(FieldTraits(step: model.step, mode: model.mode))
                .disabled(model.isWorking)
            if model.step == .password, model.mode == .register {
                Button {
                    showsPassword.toggle()
                    focusedStep = .password
                } label: {
                    Image(systemName: showsPassword ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsPassword ? String(localized: "隐藏密码") : String(localized: "显示密码"))
            }
            if model.step == .server, model.serverCheck == .checking {
                ProgressView()
                    .controlSize(.small)
                    .transition(.opacity)
                    .accessibilityLabel("正在找服务器")
            } else if model.currentInputIsValid {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    .accessibilityLabel(model.step == .server ? String(localized: "找到了服务器") : String(localized: "格式正确"))
            }
        }
        .font(.body)
        .padding(.horizontal, 20)
        .frame(minHeight: 53)
        .background(Color.beamSurface, in: .beamCard)
        .overlay {
            RoundedRectangle.beamCard
                .strokeBorder(Color.beamDanger.opacity(model.error == nil ? 0 : 1), lineWidth: 1)
        }
        .animation(Motion.snappy(reduceMotion), value: model.currentInputIsValid)
        .animation(Motion.snappy(reduceMotion), value: model.serverCheck)
        .modifier(Shake(trigger: reduceMotion ? 0 : model.rejections))
    }

    /// 选登录还是注册：整行可点的按钮，点了直接进下一步（不是单选控件，硬规则 1、2）。
    /// 电脑上第一行是“用手机扫码登录”：手机上已经登录了就不用再输密码，还能直接拿到聊天记录的钥匙。
    private var modeChoices: some View {
        VStack(spacing: 8) {
            #if os(macOS)
            modeRow(title: String(localized: "用手机扫码登录"), detail: String(localized: "iPhone 上已经登录了 Beam，用这个最省事"), identifier: "signin-mode-qr") {
                isShowingQRSignIn = true
            }
            modeRow(title: String(localized: "用账号密码登录"), detail: String(localized: "已经有账号"), identifier: "signin-mode-signin") { model.choose(.signIn) }
            #else
            modeRow(title: String(localized: "登录"), detail: String(localized: "已经有账号"), identifier: "signin-mode-signin") { model.choose(.signIn) }
            #endif
            modeRow(title: String(localized: "注册新账号"), detail: model.usesOwnServer ? String(localized: "有的服务器要邀请码") : String(localized: "需要邀请码"),
                    identifier: "signin-mode-register") { model.choose(.register) }
            // 默认用 Beam 的服务器；自己搭的从这里进，和上面隔开一点，不和登录、注册抢眼。
            if !model.usesOwnServer {
                modeRow(title: String(localized: "用自己的服务器"), detail: String(localized: "自己搭了 Matrix 服务器"), identifier: "signin-mode-own-server") {
                    model.useOwnServer()
                }
                .padding(.top, 12)
            }
        }
    }

    private func modeRow(title: String, detail: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .frame(minHeight: 53)
            .background(Color.beamSurface, in: .beamCard)
            .contentShape(RoundedRectangle.beamCard)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}

/// 没过校验时左右晃一下（扫码登录的核对码输入框也用）。
struct Shake: ViewModifier {
    let trigger: Int

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat.zero, trigger: trigger) { content, offset in
            content.offset(x: offset)
        } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(-10, duration: 0.06)
                LinearKeyframe(9, duration: 0.07)
                LinearKeyframe(-6, duration: 0.07)
                LinearKeyframe(3, duration: 0.06)
                LinearKeyframe(0, duration: 0.05)
            }
        }
    }
}

extension SignInView {
    @ViewBuilder private var input: some View {
        switch model.step {
        case .server:
            TextField("matrix.example.com", text: $model.serverText)
                .accessibilityIdentifier("signin-server")
        case .username:
            TextField("用户名", text: $model.usernameText)
                .accessibilityIdentifier("signin-username")
        case .password:
            if showsPassword, model.mode == .register {
                TextField("密码", text: $model.password)
                    .accessibilityIdentifier("signin-password")
            } else {
                SecureField("密码", text: $model.password)
                    .accessibilityIdentifier("signin-password")
            }
        case .invite:
            TextField("邀请码", text: $model.inviteCode)
                .accessibilityIdentifier("signin-invite")
        case .mode:
            EmptyView()
        }
    }

    // MARK: 提交

    /// 引导流程里唯一的提交按钮：居中的玻璃胶囊，不整宽（硬规则 19）。
    private var submitButton: some View {
        Button(action: submit) {
            OnboardingButtonLabel(title: model.submitTitle, isWorking: model.isWorking)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .disabled(model.isWorking)
        .accessibilityIdentifier("signin-submit")
    }

    private func submit() {
        Task { await model.submit(with: app) }
    }
}

/// 各步输入框的键盘和自动填充。macOS 没有这些。
private struct FieldTraits: ViewModifier {
    let step: SignInModel.Step
    let mode: SignInModel.Mode?

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        switch step {
        case .server:
            content
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
        case .username:
            content
                .textContentType(.username)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
        case .password:
            content
                .textContentType(mode == .register ? .newPassword : .password)
        case .invite, .mode:
            content
                .textInputAutocapitalization(.never)
        }
        #else
        content
        #endif
    }
}
