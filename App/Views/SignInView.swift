import SwiftUI

/// 登录 / 注册：和 Beam 聊一段（硬规则 18 的分步，一次一项）。页面就是一个会话页：
/// Beam 用对方气泡问，你填的字从输入框飞出去变成自己的气泡，点气泡能回去改。
/// （登录 / 注册）→ 用户名 → 密码 →（注册时）邀请码；默认用 Beam 的服务器、不提服务器，“用自己的服务器”才多一步填域名。
///
/// 动画都由 `SignInModel` 的状态推出来（`SignInTranscript`）：
/// - 发出去：字从输入框的位置飞到右边落位。要等服务器就显示“正在输入”，等完换成下一个问题。
/// - 没过：气泡飞回输入框，输入框晃一下、给警告触感，Beam 说哪里不对。当场就能看出不对的（没填、太短）不飞，直接晃。
/// - 回去改：那一条飞回输入框，后面的淡出。
/// 减弱动态效果时全部只淡入淡出。键盘从头到尾不掉（iOS 的 `SteadyTextField`）。
struct SignInView: View {
    /// 刚从欢迎页过来：第一句先打几个点再出来。
    let greets: Bool

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = SignInModel()
    /// 注册时设密码可以点眼睛看一眼，确认没打错。
    @State private var showsPassword = false
    /// 电脑上“用手机扫码登录”的 Sheet。
    @State private var isShowingQRSignIn = false

    /// 发出去还在等服务器的那条。
    @State private var pending: SignInTranscript.Pending?
    /// 问题已经说出口的那一步；和 `model.step` 不一样时显示“正在输入”。
    @State private var revealed: SignInModel.Step?
    @State private var revealTask: Task<Void, Never>?
    /// 上一条回答是什么时候发的：等服务器已经等够了，下一个问题就不用再打点。
    @State private var sentAt = ContinuousClock.now
    @State private var shakes = 0
    @State private var focusRequests = 0
    @State private var flight = FlightPlan()
    #if os(macOS)
    @FocusState private var focusedStep: SignInModel.Step?
    #endif

    /// 没有网络要等的步骤，下一个问题出来前打几个点的时间。输入框这时已经能打字，不耽误人。
    private static let beat = Duration.milliseconds(350)

    init(greets: Bool = false) {
        self.greets = greets
        _revealed = State(initialValue: greets ? nil : .mode)
    }

    private var items: [SignInTranscript.Item] {
        SignInTranscript.items(
            notice: app.signInNotice, completed: model.completed, step: model.step,
            isRevealed: revealed == model.step, pending: pending, error: model.error)
    }

    var body: some View {
        NavigationStack {
            transcript
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if model.step != .mode {
                        composer
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 24)))
                    }
                }
                .animation(Motion.standard(reduceMotion), value: model.step == .mode)
                #if os(iOS)
                .safeAreaInset(edge: .top, spacing: 0) { headerPill }
                #endif
                .background(Color.beamChatBackground)
                .navigationTitle(model.mode == .register ? String(localized: "注册") : String(localized: "登录"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) { headerLogo }
                        .sharedBackgroundVisibility(.hidden)
                }
                #endif
        }
        .sensoryFeedback(.success, trigger: model.confirmations)
        .sensoryFeedback(.warning, trigger: shakes)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: pending) { _, new in new != nil }
        .task { await greet() }
        .onAppear { model.serverTextChanged(using: app) }
        .onChange(of: model.step) { _, step in stepChanged(to: step) }
        .onChange(of: model.serverText) { model.serverTextChanged(using: app) }
        .onChange(of: model.usernameText) { inputChanged() }
        .onChange(of: model.password) { inputChanged() }
        .onChange(of: model.inviteCode) {
            inputChanged()
            model.inviteCodeChanged()
        }
        #if os(macOS)
        // 等服务器时输入框禁用会丢焦点，等完了放回去。
        .onChange(of: pending) { _, pending in
            if pending == nil { focusedStep = model.step }
        }
        .onChange(of: focusRequests) { focusedStep = model.step }
        #endif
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

    // MARK: 顶上：Beam 的标志和名字，和会话页一样

    #if os(iOS)
    private var headerLogo: some View {
        Image("LaunchLogo")
            .resizable()
            .scaledToFit()
            .frame(width: 48, height: 48)
            .accessibilityHidden(true)
    }

    private var headerPill: some View {
        Text(verbatim: "Beam")
            .font(.system(size: 16, weight: .semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .frame(minHeight: 38)
            .glassEffect(.regular, in: Capsule())
            .padding(.top, -6)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
    #endif

    // MARK: 对话

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(items) { item in
                    row(item)
                        .transition(transition(of: item))
                }
            }
            .animation(Motion.send(reduceMotion), value: items)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        // 贴着底，离输入框近；键盘起落、多了几条都跟着底走。
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private func row(_ item: SignInTranscript.Item) -> some View {
        switch item {
        case .notice(let text):
            incoming {
                HStack(spacing: 8) {
                    Circle()
                        .fill(StatusTone.progress.color)
                        .frame(width: 8, height: 8)
                    Text(text)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(StatusTone.progress.color)
                }
            }
        case .question(let step, let isCurrent):
            incoming {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.question(for: step))
                        .font(isCurrent ? .body.weight(.semibold) : .body)
                    if isCurrent {
                        Text(model.hint(for: step))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityAddTraits(isCurrent ? .isHeader : [])
        case .extras(let step):
            extras(step)
        case .answer(let step, let value, let isPending, let isLatest):
            answer(step, value: value, isPending: isPending, isLatest: isLatest)
        case .typing:
            incoming { TypingDots() }
                .accessibilityLabel("正在处理")
        case .error(let message):
            incoming {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color.beamDanger)
            }
        }
    }

    private func incoming(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background { BubbleBackground(isOwn: false, hasTail: true) }
            .accessibilityElement(children: .combine)
            .padding(.trailing, 48)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func answer(_ step: SignInModel.Step, value: String, isPending: Bool, isLatest: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            Button {
                edit(step)
            } label: {
                Text(value)
                    .font(.body)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background { BubbleBackground(isOwn: true, hasTail: true) }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!isPending && pending == nil)
            .accessibilityLabel("\(step.label)：\(step == .password ? String(localized: "已填好") : value)")
            .accessibilityHint(isPending ? "" : String(localized: "回去修改"))
            .modifier(FlightOffset())
            if isLatest {
                Text("轻点可修改")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func transition(of item: SignInTranscript.Item) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        switch item {
        case .answer(let step, _, _, _):
            return AnyTransition(Flight(plan: flight, step: step))
        case .extras:
            // 里面的按钮自己依次升起，走的时候直接淡出。
            return .opacity
        case .question, .typing, .notice, .error:
            // 从左下角冒出来，像刚收到一条。
            return .asymmetric(
                insertion: .scale(scale: 0.7, anchor: .bottomLeading).combined(with: .opacity),
                removal: .opacity)
        }
    }

    // MARK: 问题下面的东西

    @ViewBuilder private func extras(_ step: SignInModel.Step) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch step {
            case .mode:
                modeChoices
            case .server:
                // 自己的服务器填到一半想回来：小号胶囊（硬规则 2、19），回到刚才那一步。
                Button("改用 Beam 的服务器") { model.useBeamServer() }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(pending != nil)
                    .accessibilityIdentifier("signin-use-beam-server")
            case .username:
                EmptyView()
            case .password:
                if model.mode == .register {
                    legal
                } else {
                    // 没有邮箱，找回不了密码：在登录输错的地方直说怎么办。
                    Text("忘了密码：Beam 不收邮箱，没法自己找回，请服务器管理员帮你重置。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 13)
                }
            case .invite:
                if let server = model.inviteServer {
                    inviteServerNotice(server)
                }
                legal
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.snappy(reduceMotion), value: model.inviteServer)
    }

    /// 注册提交前（密码这一步可能就直接注册了）明确告诉用户同意哪些条款（App Store 1.2）。
    private var legal: some View {
        LegalLinksText(prefix: String(localized: "注册即表示同意"), alignment: .leading)
            .padding(.horizontal, 13)
    }

    private func inviteServerNotice(_ server: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("这个邀请码是 \(server) 上的，要换到那台服务器注册。", systemImage: "info.circle.fill")
                .font(.footnote)
                .foregroundStyle(StatusTone.progress.color)
            Button("换到 \(server)") {
                flight.returning = nil
                model.useInviteServer()
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .disabled(pending != nil)
            .accessibilityIdentifier("signin-use-invite-server")
        }
        .padding(.horizontal, 13)
        .transition(.opacity)
    }

    /// 选登录还是注册：整行可点的按钮，点了这一行就飞成自己的气泡（不是单选控件，硬规则 1、2）。
    /// 电脑上第一行是“用手机扫码登录”：手机上已经登录了就不用再输密码，还能直接拿到聊天记录的钥匙。
    private var modeChoices: some View {
        VStack(spacing: 8) {
            #if os(macOS)
            modeRow(0, title: String(localized: "用手机扫码登录"), detail: String(localized: "iPhone 上已经登录了 Beam，用这个最省事"), identifier: "signin-mode-qr") {
                isShowingQRSignIn = true
            }
            modeRow(1, title: String(localized: "用账号密码登录"), detail: String(localized: "已经有账号"), identifier: "signin-mode-signin") { model.choose(.signIn) }
            #else
            modeRow(0, title: String(localized: "登录"), detail: String(localized: "已经有账号"), identifier: "signin-mode-signin") { model.choose(.signIn) }
            #endif
            modeRow(2, title: String(localized: "注册新账号"), detail: model.usesOwnServer ? String(localized: "有的服务器要邀请码") : String(localized: "需要邀请码"),
                    identifier: "signin-mode-register") { model.choose(.register) }
            // 默认用 Beam 的服务器；自己搭的从这里进，和上面隔开一点，不和登录、注册抢眼。
            if !model.usesOwnServer {
                modeRow(3, title: String(localized: "用自己的服务器"), detail: String(localized: "自己搭了 Matrix 服务器"), identifier: "signin-mode-own-server") {
                    model.useOwnServer()
                }
                .padding(.top, 8)
            }
        }
    }

    private func modeRow(_ index: Int, title: String, detail: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            flight.start(fromRow: identifier)
            sentAt = .now
            action()
        } label: {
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
            .background(Color.incomingBubble, in: .beamCard)
            .contentShape(RoundedRectangle.beamCard)
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { flight.rows[identifier] = $0 }
        .modifier(RiseIn(delay: Double(index) * 0.05))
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
    // MARK: 输入栏：和会话页一样的玻璃框，发送键在右端

    private var composer: some View {
        HStack(alignment: .center, spacing: 4) {
            // 换步骤时新旧两个框叠着淡入淡出，焦点直接交接。
            ZStack {
                input(for: model.step)
                    .id(model.step)
                    .transition(.opacity)
            }
            .animation(Motion.snappy(reduceMotion), value: model.step)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { flight.input = $0 }
            if model.step == .password, model.mode == .register {
                Button {
                    showsPassword.toggle()
                } label: {
                    Image(systemName: showsPassword ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showsPassword ? String(localized: "隐藏密码") : String(localized: "显示密码"))
            }
            if pending == nil {
                validity
            }
            sendButton
        }
        .font(.body)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 44)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture { focusRequests += 1 }
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.beamDanger.opacity(model.error == nil ? 0 : 1), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .animation(Motion.snappy(reduceMotion), value: model.currentInputIsValid)
        .animation(Motion.snappy(reduceMotion), value: model.serverCheck)
        .animation(Motion.snappy(reduceMotion), value: model.error)
        .animation(Motion.snappy(reduceMotion), value: pending)
        .modifier(Shake(trigger: reduceMotion ? 0 : shakes))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    /// 输入时当场校验：合格了出绿勾，服务器一步在后台找的时候转圈。
    @ViewBuilder private var validity: some View {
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

    /// 平时是会话页那颗圆的发送键；这一步交出去就是登录 / 注册时，写上字、变成胶囊。等服务器时就地转圈。
    private var sendButton: some View {
        let isReady = model.currentInputIsValid || pending != nil
        return Button(action: submit) {
            ZStack {
                Group {
                    if model.submitsForm {
                        Text(model.submitTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isReady ? Color.white : Color.secondary)
                            .padding(.horizontal, 14)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .opacity(pending == nil ? 1 : 0)
                if pending != nil {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                }
            }
            .frame(minWidth: 32, minHeight: 32)
            .background(isReady ? Color.ownBubble : Color.secondary.opacity(0.25), in: Capsule())
            .frame(minWidth: 38, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(pending == nil)
        .accessibilityLabel(model.submitTitle)
        .accessibilityIdentifier("signin-submit")
    }

    private func text(for step: SignInModel.Step) -> Binding<String> {
        switch step {
        case .server: $model.serverText
        case .username: $model.usernameText
        case .password: $model.password
        case .invite: $model.inviteCode
        case .mode: .constant("")
        }
    }

    private func placeholder(for step: SignInModel.Step) -> String {
        switch step {
        case .server: "matrix.example.com"
        case .username, .password, .invite: step.label
        case .mode: ""
        }
    }

    private func isSecure(_ step: SignInModel.Step) -> Bool {
        step == .password && !(showsPassword && model.mode == .register)
    }

    private func identifier(for step: SignInModel.Step) -> String {
        switch step {
        case .server: "signin-server"
        case .username: "signin-username"
        case .password: "signin-password"
        case .invite: "signin-invite"
        case .mode: ""
        }
    }

    @ViewBuilder private func input(for step: SignInModel.Step) -> some View {
        #if os(iOS)
        SteadyTextField(
            placeholder: placeholder(for: step), text: text(for: step), traits: traits(for: step),
            isLocked: pending != nil, focusRequest: focusRequests,
            label: "\(model.question(for: step))，\(model.hint(for: step))", // l10n: 不翻
            identifier: identifier(for: step), onSubmit: submit)
        #else
        Group {
            if isSecure(step) {
                SecureField(placeholder(for: step), text: text(for: step))
            } else {
                TextField(placeholder(for: step), text: text(for: step))
            }
        }
        // Mac 默认的带框样式会在自己画的底里再画一圈框（DESIGN.md 平台差异）。
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        .focused($focusedStep, equals: step)
        .onSubmit(submit)
        .disabled(pending != nil)
        .opacity(pending == nil ? 1 : 0)
        .onAppear { focusedStep = step }
        .accessibilityLabel(model.question(for: step))
        .accessibilityHint(model.hint(for: step))
        .accessibilityIdentifier(identifier(for: step))
        #endif
    }

    #if os(iOS)
    /// 各步输入框的键盘和自动填充。
    private func traits(for step: SignInModel.Step) -> SteadyTextField.Traits {
        switch step {
        case .server:
            .init(keyboard: .URL, contentType: .URL)
        case .username:
            .init(keyboard: .asciiCapable, contentType: .username)
        case .password:
            .init(contentType: model.mode == .register ? .newPassword : .password, isSecure: isSecure(step), returnKey: .go)
        case .invite, .mode:
            .init(returnKey: .go)
        }
    }
    #endif

    // MARK: 推进

    /// 从欢迎页过来：页面淡进来时先打几个点，再说第一句。
    private func greet() async {
        guard revealed == nil, model.step == .mode else { return }
        if !reduceMotion { try? await Task.sleep(for: .milliseconds(750)) }
        guard model.step == .mode else { return }
        revealed = .mode
    }

    /// 换了一步：往前走，点打够了再说下一句；往回走直接显示。
    private func stepChanged(to step: SignInModel.Step) {
        revealTask?.cancel()
        let waited = sentAt.duration(to: .now)
        guard !reduceMotion, !model.movedBack, waited < Self.beat else {
            revealed = step
            return
        }
        revealTask = Task {
            try? await Task.sleep(for: Self.beat - waited)
            guard !Task.isCancelled else { return }
            revealed = step
        }
    }

    /// 点做完的气泡：它飞回输入框（“方式”飞回那一行），后面的淡出。
    private func edit(_ step: SignInModel.Step) {
        guard pending == nil else { return }
        flight.land(step)
        model.edit(step)
    }

    private func submit() {
        Task {
            guard pending == nil, !model.isWorking else { return }
            let step = model.step
            let rejections = model.rejections
            sentAt = .now
            flight.startFromInput()
            // 当场就有结果的（没填、太短、不用问服务器）在画出来之前就放下了，不会闪。
            pending = .init(step: step, value: SignInTranscript.value(for: step, text: text(for: step).wrappedValue))
            await model.submit(with: app)
            // 登录成功：整页正在退场，最后这条留在原处。
            guard app.session == nil else { return }
            let isRejected = model.rejections != rejections
            if isRejected { flight.land(model.step) }
            pending = nil
            guard isRejected else { return }
            // 气泡先飞回来，落进输入框时再晃。
            if !reduceMotion, sentAt.duration(to: .now) > .milliseconds(50) {
                try? await Task.sleep(for: .milliseconds(220))
            }
            shakes += 1
            focusRequests += 1
            if let error = model.error {
                AccessibilityNotification.Announcement(error).post()
            }
        }
    }
}

// MARK: - 动画零件

/// 气泡从哪儿起飞、飞回哪儿。引用类型：气泡被移除时，它的转场还能读到最新的目的地。
@MainActor
private final class FlightPlan {
    /// 输入框里文字的位置（窗口坐标）。
    var input: CGRect = .zero
    /// 登录、注册那几行的位置。
    var rows: [String: CGRect] = [:]
    /// 起点 / 落点：文字的左边缘和竖直中线。
    private(set) var spot: CGPoint = .zero
    /// 要飞回去的是哪一步的气泡，别的只淡出。
    var returning: SignInModel.Step?
    private var lastRow: String?

    func startFromInput() {
        returning = nil
        spot = CGPoint(x: input.minX, y: input.midY)
    }

    func start(fromRow identifier: String) {
        returning = nil
        lastRow = identifier
        aim(atRow: identifier)
    }

    func land(_ step: SignInModel.Step) {
        returning = step
        if step == .mode, let lastRow {
            aim(atRow: lastRow)
        } else {
            spot = CGPoint(x: input.minX, y: input.midY)
        }
    }

    private func aim(atRow identifier: String) {
        let frame = rows[identifier] ?? input
        // 行里的字缩进 20。
        spot = CGPoint(x: frame.minX + 20, y: frame.midY)
    }
}

/// 自己的回答出场、退场：从输入框飞过来、飞回去。真正的位移由气泡自己算（`FlightOffset`），这里只告诉它起点。
private struct Flight: Transition {
    let plan: FlightPlan
    let step: SignInModel.Step

    func body(content: Content, phase: TransitionPhase) -> some View {
        let isAway = !phase.isIdentity
        let flies = phase == .willAppear || (phase == .didDisappear && plan.returning == step)
        content
            .environment(\.flightSpot, isAway && flies ? plan.spot : nil)
            // 起飞马上看得见，落回去快到了才淡掉。只管透明度，位移照旧走外面的弹簧。
            .animation(phase == .didDisappear ? .easeIn(duration: 0.28) : .easeOut(duration: 0.12)) {
                $0.opacity(isAway ? 0 : 1)
            }
    }
}

private extension EnvironmentValues {
    /// 气泡该从哪儿飞（窗口坐标）；nil 就是在自己的位置上。
    @Entry var flightSpot: CGPoint?
}

/// 把气泡挪到起点：让气泡里文字的左边缘、中线对上起点的文字。只动位移，不改布局。
private struct FlightOffset: ViewModifier {
    @Environment(\.flightSpot) private var spot

    func body(content: Content) -> some View {
        let spot = self.spot
        content.visualEffect { content, proxy in
            let frame = proxy.frame(in: .global)
            // 气泡里的字缩进 13。
            return content.offset(
                x: spot.map { $0.x - 13 - frame.minX } ?? 0,
                y: spot.map { $0.y - frame.midY } ?? 0)
        }
    }
}

/// 出现时从下面升上来一点，几行错开。减弱动态效果时只淡入。
private struct RiseIn: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : 16)
            .onAppear {
                withAnimation(Motion.send(reduceMotion).delay(reduceMotion ? 0 : delay)) { isShown = true }
            }
    }
}

/// “正在输入”的三个点，一直动到有结果为止（代表在等，不是装饰）。减弱动态效果时不动。
private struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 7

    var body: some View {
        // 垫一行正文的高度，和文字气泡一样高。
        Text(verbatim: " ")
            .font(.body)
            .frame(width: size * 3 + 10)
            .overlay {
                TimelineView(.animation(paused: reduceMotion)) { context in
                    let time = context.date.timeIntervalSinceReferenceDate
                    HStack(spacing: 5) {
                        ForEach(0..<3, id: \.self) { index in
                            let lift = reduceMotion ? 0.3 : max(0, sin(time * 7 - Double(index) * 0.9))
                            Circle()
                                .fill(Color.secondary)
                                .frame(width: size, height: size)
                                .opacity(0.4 + 0.5 * lift)
                                .offset(y: reduceMotion ? 0 : CGFloat(-3 * lift))
                        }
                    }
                }
            }
    }
}
