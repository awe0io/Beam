import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 登录 / 注册：走干净克制的简洁路线，靠精准的位置、留白档位和字号深浅拉开主次，
/// 把全部品牌动效集中在 Beam 图标那道“25.6° 折射光束”与输入框底边的“光束导轨”上。
///
/// - 首屏（`.mode`）：照 elory.ai 的等候页排（用户 2026-12-25 定）：粒子拼的标志（`Support/Dust`，手指能拨动）、名字、一句话、
///   `320×50` 的主按钮、苹果登录、条款，最下面是弱一级的“用自己的服务器”；整组竖直居中，间距跟着屏幕高度走。
///   点登录，粒子飞到填写页标志的位置聚成小标志，再换成 `BrandMarkView`。
/// - 分步填写（有哪些步、先后见 `SignInModel.flow`）：照 Muse 的登录页排（用户 2026-12-22 定）：
///   标志在标题正上方，标题居中，下面紧跟输入框、说明/报错和居中的 `220×44` 提交胶囊，一组落在上半屏；
///   各步同一个高度，换步骤不跳，提交按钮始终在键盘上面。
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
    @State private var typingPulse = 0
    @State private var focusRequests = 0
    @State private var dust: DustField
    /// 接手时名字和按钮晚一点出来，先看粒子聚成标志。
    @State private var landingRevealed: Bool
    /// 开屏正中那颗实心标志还盖在粒子上面，马上化开。
    @State private var showsSolidMark: Bool
    /// 首屏已经露全，可以联网了。
    @State private var isSettled = false
    /// 填写页上粒子已经聚好，换成会报状态的 `BrandMarkView`。
    @State private var isMarkSolid = false
    /// 没有键盘时这一页有多高：填写页的位置和标志大小按它算，各步键盘高矮不一，位置也不动。
    @State private var fullHeight: CGFloat = 0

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
                markStepChanged(to: newStep)
                if newStep == .mode {
                    dismissKeyboard()
                } else {
                    #if os(macOS)
                    focusedStep = newStep
                    #endif
                }
            }
            .onChange(of: model.isWorking) { _, working in dust.isBusy = working }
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
                typingPulse += 1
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
        .background {
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                .ignoresSafeArea(.keyboard)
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

    /// 进填写页：粒子飞到小标志的位置聚好，再换成画出来的标志，画布停下。退回首屏反过来。
    private func markStepChanged(to step: SignInModel.Step) {
        guard step != .mode else {
            isMarkSolid = false
            dust.show(true)
            return
        }
        guard !isMarkSolid else { return }
        Task {
            try? await Task.sleep(for: .seconds(reduceMotion ? 0 : 0.85))
            // 等的时候可能已经退回首屏了。
            guard model.step != .mode else { return }
            withAnimation(.easeOut(duration: 0.25)) { isMarkSolid = true }
            dust.show(false)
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
        typingPulse += 1
        model.inputChanged()
        app.dismissSignInNotice()
    }

    private func dismissKeyboard() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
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

extension SignInView {
    /// 顶栏下面依次是标志、标题、输入框、说明、提交按钮，中间不留大空；条款这类补充文字放在按钮下面，
    /// 字再多也不会把按钮推到键盘后面。
    private func stepStage(in proxy: GeometryProxy) -> some View {
        let height = fullHeight > 0 ? fullHeight : proxy.size.height
        let markSize: CGFloat = height < 660 ? 44 : 72

        return VStack(spacing: 0) {
            stepTopBar
                .padding(.horizontal, Self.pageMargin)
                .padding(.top, 8)
                .padding(.bottom, 4)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)

            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: topGap(height: height, markSize: markSize))

                    if let notice = app.signInNotice {
                        noticeBanner(notice)
                            .padding(.bottom, 16)
                    }

                    // 标志换步骤时不动，光束跟着等待、成功、报错走。
                    BrandMarkView(
                        size: markSize,
                        isWorking: isServerBusy,
                        strikeTrigger: model.confirmations,
                        deflectTrigger: shakes,
                        playsEntrance: dust.canvas == nil
                    )
                    .opacity(isMarkSolid || dust.canvas == nil ? 1 : 0)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        if model.step != .mode { dust.aim(at: frame, side: markSize) }
                    }
                    .accessibilityHidden(true)
                    .padding(.bottom, 12)

                    stepHeader
                        .padding(.bottom, 20)

                    opticalInputBox

                    // 和输入框里的字对齐。
                    statusSlot
                        .padding(.top, 8)
                        .padding(.horizontal, 16)

                    submitCapsule
                        .padding(.top, 12)

                    VStack(spacing: 6) {
                        secondaryAction
                        stepFootnote
                    }
                    .padding(.top, 10)
                }
                .padding(.horizontal, Self.pageMargin)
                .padding(.bottom, 20)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// 标志上面空多少。不跟着当时的键盘算（有没有候选栏差 30pt 左右，换一步就会跳）：
    /// iPhone 一律按带候选栏的键盘（约 300pt）留位置，贴着顶栏往下一点；iPad 和 Mac 页面高，整组放在偏上三分之一。
    private func topGap(height: CGFloat, markSize: CGFloat) -> CGFloat {
        let topBar: CGFloat = 56
        // 标志、标题、输入框、两行说明、按钮，加上中间的间距。
        let group: CGFloat = markSize + 226
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
            return min(24, max(0, (height - 300 - topBar - group) * 0.3))
        }
        #endif
        return min(140, max(8, (height - topBar - group) * 0.25))
    }

    /// 顶栏：左边返回圆按钮，右边做完的步骤小条（硬规则 18）。
    private var stepTopBar: some View {
        HStack(spacing: 8) {
            Button {
                model.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .verticalHitPadding(4)
            .disabled(model.isWorking)
            .accessibilityLabel(String(localized: "上一步"))
            .accessibilityIdentifier("signin-back")

            // 放不下就各自缩短成省略号，不横着滚、不被返回键切掉半截。
            HStack(spacing: 6) {
                ForEach(model.completed) { item in
                    completedChip(item)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .animation(Motion.snappy(reduceMotion), value: model.completed.map(\.id))
        }
        // 第一步没有小条也一样高，下面的标题不跟着动。
        .frame(minHeight: 44)
    }

    /// 做完的步骤小条：13pt Medium 中性胶囊，点击直接退回那一步修改。
    private func completedChip(_ item: SignInModel.CompletedStep) -> some View {
        Button {
            model.edit(item.step)
        } label: {
            Text(item.value)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.beamSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 11)
                .frame(minHeight: 30)
                .background(Color.incomingBubble, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.beamSeparator, lineWidth: 1 / max(displayScale, 1))
                }
                .padding(.vertical, 7)
                .contentShape(.rect)
        }
        .buttonStyle(CapsulePressStyle())
        .disabled(model.isWorking)
        .accessibilityLabel("\(item.step.label)：\(item.value)")
        .accessibilityHint(String(localized: "回去修改"))
    }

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

    /// 纯色输入框（17pt 正文字号，从属于 30pt 标题）+ 底边 2.5pt 光束导轨（硬规则 3）。
    private var opticalInputBox: some View {
        let borderColor: Color = if model.error != nil && !model.isWorking {
            Color.beamDanger.opacity(0.6)
        } else {
            Color.beamSeparator
        }

        return HStack(spacing: 8) {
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
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(minHeight: 52)
        .background(Color.incomingBubble, in: .beamMedium)
        .overlay(alignment: .bottom) {
            BeamConduitBar(
                progress: model.inputProgress,
                isValid: model.inputProgress >= 1,
                isWorking: isServerBusy,
                hasError: !model.isWorking && model.error != nil,
                typingTrigger: typingPulse,
                advanceTrigger: model.confirmations,
                errorTrigger: shakes
            )
        }
        .clipShape(.beamMedium)
        .overlay {
            RoundedRectangle.beamMedium
                .strokeBorder(borderColor, lineWidth: model.error == nil ? 1 / max(displayScale, 1) : 1)
        }
        .contentShape(.beamMedium)
        .onTapGesture { focusRequests += 1 }
        .modifier(Shake(trigger: reduceMotion ? 0 : shakes))
        .animation(Motion.snappy(reduceMotion), value: model.isInputVerified)
        .animation(Motion.snappy(reduceMotion), value: model.isCheckingInput)
        .animation(Motion.snappy(reduceMotion), value: model.error != nil)
    }

    @ViewBuilder
    private var trailingValidationIcon: some View {
        if model.isCheckingInput {
            WaitingDots()
                .foregroundStyle(.beamSecondary)
                .padding(.trailing, 4)
                .transition(.opacity)
                .accessibilityLabel(model.step == .server ? String(localized: "正在找服务器") : String(localized: "正在查用户名"))
        } else if model.isInputVerified, !model.isWorking, model.error == nil {
            Image(systemName: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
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

    /// 说明与报错槽位（13pt 说明级，与 30pt 标题、17pt 输入拉开三级层次）：
    /// 错开淡出/淡入时间（60ms 先退完、70ms 再进），彻底杜绝红字和灰字叠在一起。
    private var statusSlot: some View {
        let activeError = model.isWorking ? nil : model.error
        let statusKey = activeError.map { "err:\($0)" } ?? "hint:\(model.hint(for: model.step))"

        return ZStack(alignment: .topLeading) {
            Group {
                if let activeError {
                    Label(activeError, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(Color.beamDanger)
                        .accessibilityIdentifier("signin-error")
                } else {
                    Text(model.hint(for: model.step))
                        .font(.footnote)
                        .foregroundStyle(.beamSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .id(statusKey)
            .transition(
                .asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.07)),
                    removal: .opacity.animation(.easeOut(duration: 0.06))
                )
            )
        }
        .frame(minHeight: 34, alignment: .topLeading)
        .animation(.linear(duration: 0.2), value: statusKey)
    }

    /// 按钮下面的补充文字（条款、忘了密码、跨服邀请提醒），统一 13pt 次要层级、居中。
    @ViewBuilder
    private var stepFootnote: some View {
        switch model.step {
        case .username where model.isNamingAccount, .name where model.assignsID, .invite:
            LegalLinksText(prefix: String(localized: "注册即表示同意"), alignment: .center)
        case .password where model.mode == .signIn && !model.canResetPassword:
            Text("忘了密码：这台服务器不能自己找回，请它的管理员帮你重置。")
                .font(.footnote)
                .foregroundStyle(.beamSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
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

    /// 主提交胶囊（居中，宽 220、高 44；不做横跨整屏的大按钮，硬规则 19）。
    /// 未填合格时仍允许点按以触发当场校验提示与轻晃；等服务器时就地转圈并锁定防重交。
    private var submitCapsule: some View {
        let isReady = model.currentInputIsValid || model.isWorking
        return Button(action: submit) {
            ButtonLabel(title: model.submitTitle, width: nil, isWorking: model.isWorking)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .tint(isReady ? Color.accentColor : Color.secondary.opacity(0.45))
        .disabled(model.isWorking)
        .accessibilityLabel(model.submitTitle)
        .accessibilityIdentifier("signin-submit")
        .frame(width: 220)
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

    private func placeholder(for step: SignInModel.Step) -> String {
        switch step {
        case .server: "matrix.example.com"
        case .username, .password, .newPassword, .name, .invite, .code: step.label
        case .email: "name@example.com"
        case .mode: ""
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
            placeholder: placeholder(for: step),
            text: text(for: step),
            traits: traits(for: step),
            isLocked: model.isWorking,
            isActive: app.session == nil && model.step != .mode,
            focusRequest: focusRequests,
            label: "\(model.question(for: step))，\(model.hint(for: step))", // l10n: 不翻
            identifier: identifier(for: step),
            onSubmit: submit
        )
        #else
        Group {
            if isSecure(step) {
                SecureField(placeholder(for: step), text: text(for: step))
            } else {
                TextField(placeholder(for: step), text: text(for: step))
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
        .accessibilityLabel(model.question(for: step))
        .accessibilityHint(model.hint(for: step))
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
