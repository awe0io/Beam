import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 登录 / 注册。首屏和每一步共用背后一块粒子画布（`Support/Dust`，手指能拨动），粒子一直在，只是换图形。
///
/// - 首屏（`.mode`）：照 elory.ai 的等候页排（用户 2026-12-25 定）：粒子拼的标志、名字、一句话、
///   `320×50` 的主按钮、苹果登录、条款，最下面是弱一级的“用自己的服务器”；整组竖直居中，间距跟着屏幕高度走。
/// - 分步填写（有哪些步、先后见 `SignInModel.flow`）：粒子变成这一步的样子（用户 2026-12-25 选的）：邮箱是信封，
///   验证码是纸飞机，密码是锁，姓名是人像。下面依次是标题、做完的小条、标签会上浮的输入框、当场打勾的规则（`SignInRules.swift`）、
///   和首屏一样的 `320×50` 主按钮；各步同一个高度，换步骤不跳。左上角有底色的返回键一直在，从屏幕左边往右划也能返回。
/// - iOS 上换步骤、等服务器、报错时键盘全程不掉（`SteadyTextField`）；退回首屏或登录成功时当场收起键盘。
struct SignInView: View {
    /// 从开屏或欢迎页接手时，粒子从那颗标志、那个字的位置出发；nil 就从四周聚过来，字和按钮直接在。
    private let arrival: DustArrival?

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase

    @State private var model = SignInModel()
    /// 密码框右侧的小眼睛：换步骤时自动收起，不把明文留在屏幕上。
    @State private var showsPassword = false
    /// 电脑上“用手机扫码登录”的面板。
    @State private var isShowingQRSignIn = false

    @State private var shakes = 0
    @State private var focusRequests = 0
    @State private var dust: DustField
    /// 接手时名字和按钮晚一点出来，先看粒子聚成标志。
    @State private var landingRevealed: Bool
    /// 开屏正中那颗实心标志还盖在粒子上面，马上化开。
    @State private var showsSolidMark: Bool
    /// 首屏已经露全，可以联网了。
    @State private var isSettled = false
    /// 标题到主按钮这一组、按钮下面的次要按钮和条款各有多高：剩下的空按它们分。
    @State private var formHeight: CGFloat = 288
    @State private var extrasHeight: CGFloat = 0
    /// 填写页的内容有多高：放得下就不滚，空白处的手指归粒子。
    @State private var stepHeight: CGFloat = 0

    #if os(macOS)
    @FocusState private var focusedStep: SignInModel.Step?
    #endif

    private static let pageMargin: CGFloat = 24
    private static let landingButtonSize = CGSize(width: 320, height: 50)
    private static let landingButtonSpacing: CGFloat = 12
    /// 系统开屏上标志的边长（`LaunchLogo`）。
    static let splashMarkSize: CGFloat = 132

    init(arrival: DustArrival? = nil) {
        self.arrival = arrival
        _dust = State(initialValue: DustField(arrival: arrival ?? .sky))
        _landingRevealed = State(initialValue: arrival == nil)
        let startsFromMark = if case .mark = arrival { true } else { false }
        _showsSolidMark = State(initialValue: startsFromMark)
    }

    private var isServerBusy: Bool {
        model.isWorking || model.isCheckingInput
    }

    var body: some View {
        watchingInputs
            .sensoryFeedback(.success, trigger: model.confirmations)
            .sensoryFeedback(.warning, trigger: shakes)
            .sensoryFeedback(.selection, trigger: model.step)
            .task { await settle() }
            // 国行 iPhone 上刚点了“允许联网”：弹窗收起、网络通了，各再问一次。
            .onChange(of: scenePhase) { _, phase in if phase == .active { askServer() } }
            .onReceive(NotificationCenter.default.publisher(for: NetworkStatus.didReconnect)) { _ in askServer() }
            .onChange(of: model.step) { _, newStep in
                showsPassword = false
                dust.show(newStep.form)
                if newStep == .mode {
                    dismissKeyboard()
                } else {
                    // 首屏看过了，填写页不再占一行。
                    app.dismissSignInNotice()
                    #if os(macOS)
                    focusedStep = newStep
                    #endif
                }
            }
            .onChange(of: isServerBusy) { _, busy in dust.isBusy = busy }
            .onChange(of: shakes) { dust.alarm() }
            .onChange(of: app.session != nil) { _, signedIn in
                if signedIn {
                    dismissKeyboard()
                }
            }
            #if os(macOS)
            .onChange(of: model.isWorking) { _, working in
                if !working, model.step != .mode {
                    focusedStep = model.step
                }
            }
            .onChange(of: focusRequests) {
                if model.step != .mode {
                    focusedStep = model.step
                }
            }
            #endif
            // 苹果给的是转发地址，看不出以前注册过没有。
            .alert(String(localized: "你有 Beam 账号了吗？"), isPresented: $model.asksAppleAccount) {
                Button("创建新账号") { perform { await model.createWithApple(app) } }
                Button("关联已有账号") { model.linkWithApple() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("你隐藏了邮箱，Beam 认不出你以前注册过没有。已经有账号就关联上，不然会多出一个新账号。")
            }
            .sheet(isPresented: $isShowingQRSignIn) {
                if let server = model.server {
                    QRSignInView(homeserver: server)
                }
            }
    }

    /// 输入框改动的监听单独一层：和 body 里的写成一长串，编译器推不动类型。
    private var watchingInputs: some View {
        stages
            .onChange(of: model.serverText) {
                if model.step == .server { dust.nudge() }
                app.dismissSignInNotice()
                model.serverTextChanged(using: app)
            }
            .onChange(of: model.usernameText) {
                inputEdited()
                model.usernameTextChanged(using: app)
            }
            .onChange(of: model.password) { inputEdited() }
            .onChange(of: model.newPassword) { inputEdited() }
            .onChange(of: model.nameText) { inputEdited() }
            .onChange(of: model.emailText) { inputEdited() }
            .onChange(of: model.codeText) {
                // 发了新码会把框清空，那不是用户在改。
                if !model.codeText.isEmpty { inputEdited() }
                // 填满 6 位（多半是系统自动填的）就直接交，不用再点。
                if model.codeTextChanged() { submit() }
            }
            .onChange(of: model.inviteCode) {
                inputEdited()
                model.inviteCodeChanged()
            }
    }

    private var stages: some View {
        GeometryReader { proxy in
            ZStack {
                if model.step == .mode {
                    landingStage(in: proxy)
                        .transition(stageTransition)
                } else {
                    stepStage(in: proxy)
                        .transition(stageTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { dustLayer }
        .background(Color.beamChatBackground.ignoresSafeArea())
        .overlay {
            if showsSolidMark, case .mark(let side) = arrival, !reduceMotion {
                Image("LaunchLogo")
                    .resizable()
                    .frame(width: side, height: side)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .animation(Motion.brand(reduceMotion), value: model.step == .mode)
    }

    /// 粒子画布铺满整个窗口：从开屏、欢迎页飞过来，被手指带走，都不会被裁掉。
    @ViewBuilder
    private var dustLayer: some View {
        if let canvas = dust.canvas {
            DustView(canvas: canvas)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dust.canvasMoved(to: $0) }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// 首屏与分步页切换：退场 0.10 秒先走完，进场延迟 0.09 秒再出来，新旧两屏文字绝不叠在一起。
    private var stageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 10))
                .animation(Motion.standard(false).delay(0.09)),
            removal: .opacity
                .animation(.easeOut(duration: 0.10))
        )
    }

    /// 首屏露全、粒子聚好以后才第一次联网：国行 iPhone 的联网权限弹窗跟着第一次请求弹，
    /// 不能盖在开屏和 hello 上（用户 2026-12-25 定）。在这之前别的地方也不许联网。
    private func settle() async {
        guard !isSettled else { return }
        if arrival != nil { await playLaunchHandoff() }
        try? await Task.sleep(for: .seconds(arrival == nil || reduceMotion ? 0.6 : 1.2))
        guard !Task.isCancelled else { return }
        isSettled = true
        NetworkStatus.shared.start()
        askServer()
    }

    /// 后台先问好服务器用不用邮箱登录、有没有苹果登录。问到了就不再问。
    private func askServer() {
        guard isSettled, model.step == .mode, !model.isWorking, !model.serverCheck.isFound else { return }
        model.serverTextChanged(using: app)
        Task { await app.refreshAppleOffer() }
    }

    private func playLaunchHandoff() async {
        // 实心标志先盖住一小会儿，等画布画出第一帧再化开。
        try? await Task.sleep(for: .milliseconds(120))
        withAnimation(.easeOut(duration: 0.35)) { showsSolidMark = false }
        try? await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 780))
        withAnimation(.easeOut(duration: reduceMotion ? 0.2 : 0.5)) { landingRevealed = true }
    }

    private func inputEdited() {
        dust.nudge()
        model.inputChanged()
        app.dismissSignInNotice()
    }

    private func dismissKeyboard() {
        #if os(iOS)
        SteadyTextField.dismissKeyboard()
        #endif
    }
}

// MARK: - 首屏（登录 / 注册）

extension SignInView {
    private func landingStage(in proxy: GeometryProxy) -> some View {
        ZStack {
            DustTouchSurface(field: dust)
                .ignoresSafeArea()
            // 放得下就不用滚动容器，手指拖动全归粒子；字号调大放不下了才滚。
            ViewThatFits(in: .vertical) {
                landingColumn(in: proxy)
                ScrollView { landingColumn(in: proxy).padding(.vertical, 16) }
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 从填写页退回来时键盘还在收，排版不跟着它挪。
        .ignoresSafeArea(.keyboard)
    }

    /// 间距照 elory.ai 量的：标志图形高占窗口的 26%，下面几段都跟着窗口高度走。
    private func landingColumn(in proxy: GeometryProxy) -> some View {
        let height = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
        let width = min(proxy.size.width, 440) - Self.pageMargin * 2
        func scaled(_ share: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(height * share, low), high) }
        let figureHeight = min(scaled(0.26, 88, 264), width * DustFigure.heightRatio)
        let markSize = figureHeight / DustFigure.heightRatio

        return VStack(spacing: 0) {
            if let notice = app.signInNotice {
                noticeBanner(notice)
                    .padding(.bottom, 16)
                    .opacity(landingRevealed ? 1 : 0)
            }

            Color.clear
                .frame(width: min(markSize, width), height: figureHeight)
                .overlay {
                    if dust.canvas == nil {
                        BrandMarkView(
                            size: markSize,
                            isWorking: model.isWorking,
                            strikeTrigger: model.confirmations,
                            deflectTrigger: shakes
                        )
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if model.step == .mode { dust.aim(at: frame, side: markSize) }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(verbatim: "Beam")
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(.primary)
                Text("端到端加密聊天，原画质互传")
                    .font(.system(size: 17))
                    .foregroundStyle(.beamSecondary)
                    .multilineTextAlignment(.center)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dust.keepClear(name: $0) }
            .padding(.top, scaled(0.03, 10, 30))
            .opacity(landingRevealed ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            modeActions(width: min(Self.landingButtonSize.width, width))
                .padding(.top, scaled(0.034, 18, 32))
                .opacity(landingRevealed ? 1 : 0)

            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Color.beamDanger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .transition(.opacity)
                    .accessibilityIdentifier("signin-error")
            }

            // 点一下苹果登录可能就注册好了，条款要在这儿就看得到。
            LegalLinksText(prefix: String(localized: "继续即表示同意"), alignment: .center)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dust.keepClear(legal: $0) }
                .padding(.top, scaled(0.02, 12, 18))
                .opacity(landingRevealed ? 1 : 0)

            serverEntryFooter
                .padding(.top, 8)
                .opacity(landingRevealed ? 1 : 0)
        }
        .frame(width: width)
        .animation(Motion.standard(reduceMotion), value: landingButtonCount)
        .animation(Motion.standard(reduceMotion), value: model.error)
    }

    /// “通过 Apple 继续”：只在用 Beam 的服务器时有。
    private var showsApple: Bool {
        app.offersApple && model.activeCustomServerDisplay == nil
    }

    /// 首屏的入口，放在同一个定宽列里，一样大：登录和注册合成一个按钮，填了邮箱再分（用户 2026-12-23 定）；
    /// 不会用邮箱登录的自建服务器才分成两个，主按钮深色底上是白的、浅色底上是黑的（照 elory.ai），次按钮浅灰纯色胶囊。
    private func modeActions(width: CGFloat) -> some View {
        VStack(spacing: Self.landingButtonSpacing) {
            #if os(macOS)
            primaryLandingButton(
                title: String(localized: "扫码登录"),
                identifier: "signin-mode-qr"
            ) {
                isShowingQRSignIn = true
            }
            if model.mergesEntries {
                secondaryLandingButton(
                    title: String(localized: "用邮箱登录或注册"),
                    identifier: "signin-mode-email"
                ) {
                    perform { await model.continueWithEmail(with: app) }
                }
            } else {
                secondaryLandingButton(
                    title: String(localized: "用账号密码登录"),
                    identifier: "signin-mode-signin"
                ) {
                    perform { await model.choose(.signIn, with: app) }
                }
                registerButton
            }
            #else
            if model.mergesEntries {
                primaryLandingButton(
                    title: String(localized: "登录或注册"),
                    identifier: "signin-mode-email"
                ) {
                    perform { await model.continueWithEmail(with: app) }
                }
            } else {
                primaryLandingButton(
                    title: String(localized: "登录"),
                    identifier: "signin-mode-signin"
                ) {
                    perform { await model.choose(.signIn, with: app) }
                }
                registerButton
            }
            if showsApple {
                AppleContinueButton(size: CGSize(width: width, height: Self.landingButtonSize.height), isSecondary: true) { perform { await model.continueWithApple(with: app) } }
                    .disabled(model.isWorking)
                    .transition(.opacity)
            }
            #endif
        }
        .frame(width: width)
    }

    private var registerButton: some View {
        secondaryLandingButton(
            title: String(localized: "注册新账号"),
            identifier: "signin-mode-register"
        ) {
            perform { await model.choose(.register, with: app) }
        }
    }

    /// 首屏现在有几颗按钮，多一颗少一颗时整组跟着挪。
    private var landingButtonCount: Int {
        #if os(macOS)
        model.mergesEntries ? 2 : 3
        #else
        (model.mergesEntries ? 1 : 2) + (showsApple ? 1 : 0)
        #endif
    }

    private func primaryLandingButton(title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.beamChatBackground)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: Self.landingButtonSize.height)
                .background(Color.primary, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(CapsulePressStyle())
        .disabled(model.isWorking)
        .accessibilityIdentifier(identifier)
    }

    private func secondaryLandingButton(title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: Self.landingButtonSize.height)
                .background(Color.incomingBubble, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.beamSeparator, lineWidth: 1 / max(displayScale, 1))
                }
                .contentShape(Capsule())
        }
        .buttonStyle(CapsulePressStyle())
        .disabled(model.isWorking)
        .accessibilityIdentifier(identifier)
    }

    /// 默认用 Beam 的服务器（界面上不提域名）；“用自己的服务器”用 13pt 次要灰字细边小胶囊，明显弱于上方主次按钮。
    @ViewBuilder
    private var serverEntryFooter: some View {
        if let customServer = model.activeCustomServerDisplay {
            HStack(spacing: 8) {
                tertiaryCapsule(
                    title: customServer,
                    systemImage: "globe",
                    identifier: "signin-edit-server"
                ) {
                    model.edit(.server)
                }
                .accessibilityLabel("\(SignInModel.Step.server.label)：\(customServer)")
                .accessibilityHint(String(localized: "回去修改"))

                tertiaryCapsule(
                    title: String(localized: "改用 Beam 的服务器"),
                    systemImage: nil,
                    identifier: "signin-use-beam-server"
                ) {
                    model.useBeamServer()
                }
            }
        } else {
            tertiaryCapsule(
                title: String(localized: "用自己的服务器"),
                systemImage: nil,
                identifier: "signin-mode-own-server"
            ) {
                model.useOwnServer()
            }
        }
    }

    private func tertiaryCapsule(
        title: String,
        systemImage: String?,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption2.weight(.medium))
                }
                Text(title)
                    .font(.footnote)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 260)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.beamSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .overlay {
                Capsule()
                    // 分隔线的灰在白底上只有 1.15:1，看不出这是能点的。
                    .strokeBorder(Color.beamSecondary.opacity(0.45), lineWidth: 1)
            }
            .padding(.vertical, 7)
            .contentShape(.rect)
        }
        .buttonStyle(CapsulePressStyle())
        .disabled(model.isWorking)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - 分步填写页

extension SignInModel.Step {
    /// 这一步粒子拼成什么。
    var form: DustForm {
        switch self {
        case .mode: .mark
        case .email: .email
        case .code: .code
        case .password: .password
        case .newPassword: .newPassword
        case .name, .username: .person
        case .invite: .invite
        case .server: .server
        }
    }
}

extension SignInView {
    /// 从上到下：粒子图形、标题、小条、输入框、规则、主按钮，中间不留大空；条款这类补充放在按钮下面，
    /// 字再多也不会把按钮推到键盘后面。
    private func stepStage(in proxy: GeometryProxy) -> some View {
        let height = proxy.size.height
        let fits = stepHeight > 0 && stepHeight <= proxy.size.height + 0.5

        return ScrollView {
            stepColumn(height: height)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stepHeight = $0 }
                .frame(minHeight: proxy.size.height, alignment: .top)
                .frame(maxWidth: .infinity)
                .background {
                    // 放不下要滚的时候，拖动归滚动。点一下空白处收起键盘。
                    DustTouchSurface(field: dust, onTap: dismissKeyboard)
                        .allowsHitTesting(fits)
                }
        }
        .scrollDisabled(fits)
        // 键盘弹起、收起、换了高矮，整组跟着挪，不硬跳。
        .animation(Motion.standard(reduceMotion), value: height)
        .animation(Motion.standard(reduceMotion), value: extrasHeight)
        .overlay(alignment: .top) {
            backButton
                .frame(maxWidth: 440, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, Self.stepTop)
        }
        #if os(iOS)
        .simultaneousGesture(edgeSwipe)
        #endif
    }

    private static let stepTop: CGFloat = 4

    private func stepColumn(height: CGFloat) -> some View {
        let (top, figure, gap) = stepSpacing(height: height)
        return VStack(spacing: 0) {
            // 粒子聚在这一块；画布在最底下，这里只占位置。
            Color.clear
                .frame(width: 220, height: figure)
                .overlay {
                    if dust.canvas == nil {
                        BrandMarkView(
                            size: figure,
                            isWorking: isServerBusy,
                            strikeTrigger: model.confirmations,
                            deflectTrigger: shakes
                        )
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if model.step != .mode { dust.aim(at: frame, side: figure / DustFigure.heightRatio) }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .padding(.top, top)
                .padding(.bottom, gap)

            VStack(spacing: 0) {
                // 每一块各自成组：键盘高度变了、整组挪位置时，字和底色、边框一起走，不各走各的。
                stepHeader
                    .geometryGroup()
                contextLine
                    .geometryGroup()
                    .padding(.bottom, 10)

                inputBox
                    .geometryGroup()
                    .onTapGesture { focusRequests += 1 }
                    .modifier(Shake(trigger: reduceMotion ? 0 : shakes))

                RuleList(
                    rules: model.rules,
                    error: model.isWorking ? nil : model.error,
                    suggestion: model.isWorking ? nil : model.emailSuggestion,
                    acceptSuggestion: {
                        model.acceptEmailSuggestion()
                        focusRequests += 1
                    }
                )
                .geometryGroup()
                .padding(.top, 12)
                .padding(.horizontal, 14)

                submitButton
                    .geometryGroup()
                    .padding(.top, 10)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { formHeight = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                // 字后面不放星星。
                if model.step != .mode { dust.keepClear(name: frame, legal: Self.nowhere) }
            }

            VStack(spacing: 2) {
                secondaryAction
                stepFootnote
            }
            .padding(.top, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { extrasHeight = $0 }
        }
        .padding(.horizontal, Self.pageMargin)
        .padding(.bottom, 8)
        .frame(maxWidth: 440)
    }

    private static let nowhere = CGRect(x: -20_000, y: -20_000, width: 1, height: 1)

    /// 键盘上面看得见多高就用多高（用户 2026-12-25：原来按固定的键盘高度留位置，“偏上”“不能灵活一点”）：
    /// 空出来的大半给图形，剩下的上下分开，整组落在中间。键盘收起来图形就变大、整组往下挪。
    private func stepSpacing(height: CGFloat) -> (top: CGFloat, figure: CGFloat, gap: CGFloat) {
        // 图形大小按“下面有一颗次要小胶囊”算，换步骤时不忽大忽小。
        let figure = min(210, max(56, (height - formHeight - 64) * 0.72))
        let rest = max(0, height - formHeight - max(extrasHeight, 4) - 8 - figure)
        let gap = min(28, max(8, rest * 0.2))
        return (max(4, (rest - gap) * 0.48), figure, gap)
    }

    /// 返回上一步：有底色的圆按钮，一直在左上角（用户 2026-12-25：“没有按钮返回上一界面”）。
    private var backButton: some View {
        Button {
            model.goBack()
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(Color.incomingBubble, in: Circle())
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.16), lineWidth: 1) }
                .contentShape(Circle())
        }
        .buttonStyle(CapsulePressStyle())
        .disabled(model.isWorking)
        .accessibilityLabel(String(localized: "上一步"))
        .accessibilityIdentifier("signin-back")
    }

    #if os(iOS)
    /// 从屏幕左边往右划，和系统的返回一样。
    private var edgeSwipe: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .global)
            .onEnded { value in
                let moved = value.translation
                guard value.startLocation.x < 28, moved.width > 70, abs(moved.height) < moved.width else { return }
                model.goBack()
            }
    }
    #endif

    /// 当前步骤标题（30pt Bold，居中）：退场 0.08 秒先散掉、进场延迟 0.07 秒按方向滑入，绝不叠字。
    private var stepHeader: some View {
        let slide: CGFloat = model.movedBack ? -14 : 14
        return ZStack {
            Text(model.question(for: model.step))
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .id(model.step)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: slide))
                                .animation(Motion.standard(false).delay(0.07)),
                            removal: .opacity
                                .animation(.easeOut(duration: 0.08))
                        )
                )
        }
        .animation(Motion.standard(reduceMotion), value: model.step)
    }

    /// 标题下面固定高的一行：做完的项收成小条（服务器、邮箱、用户名），点了回去改；还没有就写一句话。
    private var contextLine: some View {
        ZStack {
            if !model.completed.isEmpty {
                // 放不下就各自缩短成省略号，不横着滚。
                HStack(spacing: 6) {
                    ForEach(model.completed) { completedChip($0) }
                }
                .transition(.opacity)
            } else if let subtitle = model.subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.beamSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .id(subtitle)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 36)
        .animation(Motion.snappy(reduceMotion), value: model.completed.map(\.id))
        .animation(Motion.snappy(reduceMotion), value: model.subtitle)
    }

    /// 做完的小条：值后面一支笔，看得出点了能改。
    private func completedChip(_ item: SignInModel.CompletedStep) -> some View {
        Button {
            model.edit(item.step)
        } label: {
            HStack(spacing: 6) {
                Text(item.value)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "pencil")
                    .font(.caption.weight(.semibold))
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.beamSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(Color.incomingBubble, in: Capsule())
            .verticalHitPadding(8)
        }
        .buttonStyle(CapsulePressStyle())
        .disabled(model.isWorking)
        .accessibilityLabel("\(item.step.label)：\(item.value)")
        .accessibilityHint(String(localized: "回去修改"))
    }

    private var hasError: Bool { !model.isWorking && model.error != nil }

    /// 换步骤时旧的那个还在淡出，焦点才接得过来，键盘不掉。
    private var inputBox: some View {
        ZStack {
            #if os(iOS)
            if model.step == .code {
                CodeCells(
                    code: model.codeText, length: EmailCode.length, isLocked: model.isWorking, hasError: hasError
                ) {
                    steadyField
                }
                .transition(.opacity)
            } else {
                floatingField
                    .transition(.opacity)
            }
            #else
            floatingField
            #endif
        }
        .animation(Motion.snappy(reduceMotion), value: model.step)
    }

    private var floatingField: some View {
        let isVerified = model.isInputVerified && !model.isWorking && model.error == nil
        return FloatingField(
            label: model.step.label,
            isFloating: !text(for: model.step).wrappedValue.isEmpty,
            tone: hasError ? .bad : isVerified ? .good : .idle
        ) {
            steadyField
        } trailing: {
            if Self.isPassword(model.step) {
                Button {
                    showsPassword.toggle()
                } label: {
                    Image(systemName: showsPassword ? "eye.slash" : "eye")
                        .font(.subheadline)
                        .foregroundStyle(.beamSecondary)
                        .frame(width: 38, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking)
                .accessibilityLabel(showsPassword ? String(localized: "隐藏密码") : String(localized: "显示密码"))
            }
            trailingValidationIcon
        }
        .animation(Motion.snappy(reduceMotion), value: model.isInputVerified)
        .animation(Motion.snappy(reduceMotion), value: model.isCheckingInput)
    }

    /// 每一步是一个新的框，焦点直接从旧的接过来，键盘不掉。
    private var steadyField: some View {
        ZStack(alignment: .leading) {
            inputField(for: model.step)
                .id(model.step)
                .transition(
                    .asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.06)),
                        removal: .opacity.animation(.easeOut(duration: 0.06))
                    )
                )
        }
        .animation(Motion.snappy(reduceMotion), value: model.step)
    }

    @ViewBuilder
    private var trailingValidationIcon: some View {
        if model.isCheckingInput {
            WaitingDots()
                .foregroundStyle(.beamSecondary)
                .padding(.trailing, 6)
                .transition(.opacity)
                .accessibilityLabel(model.step == .server ? String(localized: "正在找服务器") : String(localized: "正在查用户名"))
        } else if model.isInputVerified, !model.isWorking, model.error == nil {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(StatusTone.success.color)
                .padding(.trailing, 4)
                .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                .accessibilityLabel(verifiedLabel)
        }
    }

    private var verifiedLabel: String {
        switch model.step {
        case .server: String(localized: "找到了服务器")
        case .username: String(localized: "这个用户名可以用")
        default: String(localized: "格式正确")
        }
    }

    /// 按钮下面的补充文字（条款、忘了密码、跨服邀请提醒），统一 13pt 次要层级、居中。
    @ViewBuilder
    private var stepFootnote: some View {
        switch model.step {
        case .username where model.isNamingAccount, .name where model.assignsID, .invite:
            LegalLinksText(prefix: String(localized: "注册即表示同意"), alignment: .center)
        default:
            EmptyView()
        }
    }

    /// 提交按钮下面的次要小胶囊：忘了密码；改用 Beam 的服务器；邀请码是别的服务器上的，换过去。
    @ViewBuilder
    private var secondaryAction: some View {
        if model.step == .server {
            tertiaryCapsule(
                title: String(localized: "改用 Beam 的服务器"),
                systemImage: nil,
                identifier: "signin-use-beam-server"
            ) {
                model.useBeamServer()
            }
        } else if model.canResetPassword {
            tertiaryCapsule(
                title: String(localized: "忘了密码"),
                systemImage: nil,
                identifier: "signin-forgot"
            ) {
                perform { await model.forgotPassword(with: app) }
            }
        } else if model.step == .newPassword {
            Toggle("同时退出其他设备", isOn: $model.signsOutOtherDevices)
                .font(.footnote)
                .foregroundStyle(.beamSecondary)
                .frame(maxWidth: 280, minHeight: 44)
                .disabled(model.isWorking)
                .accessibilityIdentifier("signin-signout-others")
        } else if model.step == .code {
            // 只在这一步走秒；到时间才点得动。
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let wait = model.emailCode.wait(at: context.date)
                tertiaryCapsule(
                    title: wait > 0 ? String(localized: "\(wait) 秒后可以重新发送") : String(localized: "重新发送"),
                    systemImage: nil,
                    identifier: "signin-resend"
                ) {
                    resendCode()
                }
                .monospacedDigit()
                .disabled(wait > 0)
            }
        } else if model.step == .invite, let inviteServer = model.inviteServer {
            Label("这个邀请码是 \(inviteServer) 上的，要换到那台服务器注册。", systemImage: "info.circle.fill")
                .font(.footnote)
                .foregroundStyle(StatusTone.progress.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            tertiaryCapsule(
                title: String(localized: "换到 \(inviteServer)"),
                systemImage: "arrow.triangle.2.circlepath",
                identifier: "signin-use-invite-server"
            ) {
                model.useInviteServer()
            }
        }
    }

    /// 主按钮，和首屏那颗一样大、一样的黑白。没填好时变淡，仍然点得动：点了说清还差什么。
    private var submitButton: some View {
        let isReady = model.currentInputIsValid || model.isWorking
        return Button(action: submit) {
            ZStack {
                Text(model.submitTitle)
                    .opacity(model.isWorking ? 0 : 1)
                if model.isWorking { WaitingDots(size: 7) }
            }
            .font(.title3.weight(.semibold))
            .foregroundStyle(Color.beamChatBackground)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 16)
            .frame(maxWidth: Self.landingButtonSize.width, minHeight: Self.landingButtonSize.height)
            .background(Color.primary.opacity(isReady ? 1 : 0.38), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(SubmitPressStyle())
        .disabled(model.isWorking)
        .animation(Motion.snappy(reduceMotion), value: isReady)
        .accessibilityLabel(model.submitTitle)
        .accessibilityValue(model.isWorking ? String(localized: "正在处理") : "")
        .accessibilityIdentifier("signin-submit")
    }

    /// 登录已失效等提醒：彩色圆点 + 蓝色提醒字，点一下收起（硬规则 15、21）。
    private func noticeBanner(_ text: String) -> some View {
        Button {
            app.dismissSignInNotice()
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(StatusTone.progress.color)
                    .frame(width: 8, height: 8)
                Text(text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StatusTone.progress.color)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.beamSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .background(Color.incomingBubble, in: .beamMedium)
            .contentShape(.beamMedium)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(String(localized: "点一下收起"))
        .accessibilityIdentifier("signin-notice")
    }
}

// MARK: - 输入绑定与提交

extension SignInView {
    private func text(for step: SignInModel.Step) -> Binding<String> {
        switch step {
        case .server: $model.serverText
        case .username: $model.usernameText
        case .password: $model.password
        case .newPassword: $model.newPassword
        case .name: $model.nameText
        case .email: $model.emailText
        case .code: $model.codeText
        case .invite: $model.inviteCode
        case .mode: .constant("")
        }
    }

    private static func isPassword(_ step: SignInModel.Step) -> Bool { step == .password || step == .newPassword }

    private func isSecure(_ step: SignInModel.Step) -> Bool {
        Self.isPassword(step) && !showsPassword
    }

    private func identifier(for step: SignInModel.Step) -> String {
        switch step {
        case .server: "signin-server"
        case .username: "signin-username"
        case .password: "signin-password"
        case .newPassword: "signin-new-password"
        case .name: "signin-name"
        case .email: "signin-email"
        case .code: "signin-code"
        case .invite: "signin-invite"
        case .mode: ""
        }
    }

    @ViewBuilder
    private func inputField(for step: SignInModel.Step) -> some View {
        #if os(iOS)
        SteadyTextField(
            text: text(for: step),
            traits: traits(for: step),
            isLocked: model.isWorking,
            isActive: app.session == nil && model.step != .mode,
            isConcealed: step == .code,
            focusRequest: focusRequests,
            label: step.label,
            identifier: identifier(for: step),
            onSubmit: submit
        )
        #else
        Group {
            if isSecure(step) {
                SecureField("", text: text(for: step))
            } else {
                TextField("", text: text(for: step))
            }
        }
        // Mac 默认的带框样式会在自画底色里再套一圈框（DESIGN.md 平台落地）。
        .textFieldStyle(.plain)
        .font(.body)
        .autocorrectionDisabled()
        .focused($focusedStep, equals: step)
        .onSubmit(submit)
        .disabled(model.isWorking)
        .opacity(model.isWorking ? 0.6 : 1)
        .onAppear { focusedStep = step }
        .accessibilityLabel(step.label)
        .accessibilityIdentifier(identifier(for: step))
        #endif
    }

    #if os(iOS)
    private func traits(for step: SignInModel.Step) -> SteadyTextField.Traits {
        let returnKey: UIReturnKeyType = model.submitsForm ? .go : .next
        return switch step {
        case .server:
            .init(keyboard: .URL, contentType: .URL)
        case .username:
            // 起名时不标成“用户名”：钥匙串会拿它当登录名存，登录用的是邮箱。
            .init(keyboard: .asciiCapable, contentType: model.isNamingAccount ? nil : .username, returnKey: returnKey)
        case .password:
            .init(contentType: model.mode == .register ? .newPassword : .password, isSecure: isSecure(step), returnKey: returnKey)
        case .newPassword:
            .init(contentType: .newPassword, isSecure: isSecure(step), returnKey: returnKey)
        case .name:
            .init(contentType: .name, capitalizesWords: true, returnKey: returnKey)
        case .email:
            .init(keyboard: .emailAddress, contentType: model.mode == .register && !model.decidesByEmail ? .emailAddress : .username, returnKey: returnKey)
        case .code:
            // 邮件、短信里的验证码，键盘上方会自动提示。
            .init(keyboard: .numberPad, contentType: .oneTimeCode, returnKey: returnKey)
        case .invite, .mode:
            .init(returnKey: returnKey)
        }
    }
    #endif

    private func submit() { perform { await model.submit(with: app) } }

    private func resendCode() { perform { await model.resendCode(with: app) } }

    private func perform(_ action: @escaping @MainActor () async -> Void) {
        Task {
            guard !model.isWorking else { return }
            let rejections = model.rejections
            await action()
            if app.session != nil {
                dismissKeyboard()
                return
            }
            guard model.rejections != rejections else { return }
            shakes += 1
            focusRequests += 1
            if let error = model.error {
                AccessibilityNotification.Announcement(error).post()
            }
        }
    }
}

/// 纯色胶囊按钮的按下反馈：按下时微降不透明度，不可点时变淡。
private struct CapsulePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressedLabel(configuration: configuration)
    }

    // 不能叫 Body：会和 ButtonStyle 的关联类型 Body 撞名，编译不过。
    private struct PressedLabel: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .opacity(!isEnabled ? 0.45 : (configuration.isPressed ? 0.68 : 1))
        }
    }
}

/// 主按钮的按下反馈。等服务器时不变淡：三个点就在上面走。
private struct SubmitPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.68 : 1)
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
