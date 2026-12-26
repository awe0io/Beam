import BeamCore
import SwiftUI

// 设备验证的界面（docs/M2.md §2.1）：聊天页顶部提醒 → “验证这台设备” → 在另一台设备上接受 → 比对 7 个表情。
// 另一台设备发来的请求：主界面弹窗问是不是本人，接受后弹出同一个比对页。

/// 聊天页顶部：这台设备还没验证。
struct VerifyDeviceReminder: View {
    var iconSize: CGFloat = 44
    let action: () -> Void

    var body: some View {
        DisclosureButtonRow(action: action) {
            IconRow(systemImage: "checkmark.shield.fill", title: String(localized: "验证这台设备"), subtitle: String(localized: "验证后才能看到以前的消息"), iconSize: iconSize)
        }
        .accessibilityIdentifier("verify-device-reminder")
    }
}

/// “验证这台设备”：按这个账号有什么路直接到那一步，只有两条路都有时才让用户选。
/// - 只有另一台设备：直接发请求，进比对流程。
/// - 只有恢复密码：直接到输入页。
/// - 都没有：说清楚，给“重置并开启恢复密码”（不然顶上的提醒永远消不掉）。
struct VerifyDeviceSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// 最近一次查到的“有没有别的设备能验证”。nil：还没查到。
    @State private var hasOtherDevice: Bool?
    @State private var queryFailed = false
    @State private var isQuerying = false
    /// 进过输恢复密码页就一直停在那：找回成功后恢复密码状态会变，不能半路跳回别的页。
    @State private var keyEntryShown = false
    @State private var autoStarted = false

    /// 从恢复页直接点“向手机发送验证请求”进来：跳过选项页直接发起验证并展示表情比对流程（Codex 审查）。
    private let startImmediately: Bool

    /// - Parameter otherDevice: 聊天页提前查好的结果，打开时不用先等；这里还会再查一次，以新的为准。
    init(otherDevice: Bool? = nil, startImmediately: Bool = false) {
        _hasOtherDevice = State(initialValue: otherDevice)
        self.startImmediately = startImmediately
    }

    private enum Route: Equatable {
        case flow, keyEntry, newKey, checking, onlyOtherDevice, choices, noWay
    }

    private var route: Route {
        if app.verification != nil, !app.verificationIsIncoming { return .flow }
        if startImmediately { return .onlyOtherDevice }
        if keyEntryShown { return .keyEntry }
        // 重置好了：新的恢复密码亮着让用户存。
        if app.unsavedRecoveryKey != nil { return .newKey }
        let needsKey = app.recovery == .needsRecoveryKey
        guard let hasOtherDevice else {
            if queryFailed { return needsKey ? .keyEntry : .noWay }
            return .checking
        }
        // 恢复密码状态还没同步到：先等，免得按“没开”走错一步。
        if app.recovery == .unknown { return .checking }
        switch (hasOtherDevice, needsKey) {
        case (true, true): return PasskeyService.isSupported ? .choices : .onlyOtherDevice
        case (true, false): return .onlyOtherDevice
        case (false, true): return .keyEntry
        case (false, false): return .noWay
        }
    }

    /// 恢复密码还没存好、正在重置时不能半路关掉（和不能下拉一样）；Mac 照旧留着“取消”，不然没有出路。
    private var canClose: Bool {
        #if os(iOS)
        app.unsavedRecoveryKey == nil && !app.isResettingIdentity
        #else
        true
        #endif
    }

    var body: some View {
        NavigationStack {
            Group {
                switch route {
                case .flow:
                    VerificationFlowView(onFinish: { dismiss() })
                case .keyEntry, .newKey:
                    RecoveryKeyView(title: String(localized: "验证这台设备")) {
                        Task { await app.startVerification() }
                    }
                    .onAppear { if route == .keyEntry { keyEntryShown = true } }
                case .checking, .onlyOtherDevice:
                    Delayed { WaitingDots(size: 9) }
                        .foregroundStyle(.beamSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.beamBackground)
                case .choices:
                    choices
                case .noWay:
                    noWay
                }
            }
            .navigationTitle("验证这台设备")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationDestination(for: VerifyRoute.self) { _ in
                RecoveryKeyView(title: String(localized: "验证这台设备")) {
                    Task { await app.startVerification() }
                }
            }
            .toolbar {
                if canClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 460)
        #endif
        .task { await query() }
        // 只有另一台设备一条路：不让用户再点一下，直接发请求。
        .onChange(of: route, initial: true) { _, route in
            guard route == .onlyOtherDevice, !autoStarted else { return }
            autoStarted = true
            Task { await app.startVerification() }
        }
        // 下拉关掉或点“取消”时还在验证：告诉另一台设备取消。
        .onDisappear {
            if !app.verificationIsIncoming { app.closeVerification() }
        }
        // 验证好了（比如在另一台设备上输了恢复密码，或别的途径）：这页没用了。
        // 输恢复密码找回的：输入页亮着绿勾，停一会儿再关。
        // 忘了恢复密码重置的：新的恢复密码正在生成或亮着让用户存，存好（“我已经存好了”）才关。
        .onChange(of: app.deviceVerification) { _, status in
            guard status == .verified, app.verification == nil else { return }
            Task {
                try? await Task.sleep(for: .seconds(0.8))
                if app.unsavedRecoveryKey == nil, !app.isChangingRecovery, !app.isResettingIdentity { dismiss() }
            }
        }
        .onChange(of: app.unsavedRecoveryKey) { _, key in
            if key == nil, app.deviceVerification == .verified, app.verification == nil { dismiss() }
        }
        .interactiveDismissDisabled(app.unsavedRecoveryKey != nil || app.isResettingIdentity)
    }

    private func query() async {
        guard !isQuerying else { return }
        isQuerying = true
        defer { isQuerying = false }
        let found = await app.canVerifyWithOtherDevice()
        if let found { hasOtherDevice = found }
        queryFailed = found == nil
    }

    private var choices: some View {
        BeamForm {
            Section {
                DisclosureButtonRow {
                    Task { await app.startVerification() }
                } label: {
                    IconRow(systemImage: "laptopcomputer.and.iphone", title: String(localized: "用另一台设备验证"), subtitle: String(localized: "在已经登录的设备上点接受，比对表情"))
                }
                .accessibilityIdentifier("verify-with-device")
                NavigationLink(value: VerifyRoute.recoveryKey) {
                    IconRow(
                        systemImage: "person.badge.key.fill",
                        title: String(localized: "用通行密钥恢复"),
                        subtitle: String(localized: "验证已保存的通行密钥找回聊天记录")
                    )
                }
            } footer: {
                Text("验证后能看到以前的消息，你的其他设备也会信任它。")
            }
        }
    }

    /// 没有别的设备、也没开恢复密码：唯一的出路是重置加密身份（这台设备成了已验证，顺便开好恢复密码）。
    private var noWay: some View {
        ContentUnavailableView {
            Label(queryFailed ? String(localized: "没查到能验证的设备") : String(localized: "没有能用来验证的设备"), systemImage: "lock.shield")
        } description: {
            Text(queryFailed
                 ? String(localized: "可能是网络不好。可以再找一次；确定没有别的设备了，就重置加密备份。")
                 : String(localized: "这个账号没有别的设备，也没开启通行密钥。重置后这台设备会验证好，以后的新消息照常，以前的加密消息看不到了。"))
        } actions: {
            VStack(spacing: 12) {
                IdentityResetButton(
                    title: String(localized: "重置备份"),
                    prominent: true,
                    message: String(localized: "以前的加密消息在这台设备上看不到了，联系人会看到你的安全身份变了。重置后可以重新用通行密钥保护新消息。")
                )
                Button { Task { await query() } } label: {
                    ButtonLabel(title: String(localized: "再找一次"), isWorking: isQuerying)
                }
                .secondaryCapsule()
                .disabled(isQuerying)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 40)
        .background(Color.beamBackground)
    }
}

private enum VerifyRoute: Hashable {
    case recoveryKey
}

/// 比对的每一步：等对方接受 → 准备 → 比对表情 → 等对方确认 → 完成；失败时说一句为什么。
struct VerificationFlowView: View {
    /// 比对表情跟着系统字号放大（有上限，见用处）。
    @ScaledMetric(relativeTo: .largeTitle) private var emojiSize: CGFloat = 40
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 点“完成”或关掉之后：收起所在的 Sheet。
    let onFinish: () -> Void

    var body: some View {
        ScrollView {
            content
                .padding(16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
        }
        .background(Color.beamBackground)
        .animation(Motion.standard(reduceMotion), value: app.verification)
        .sensoryFeedback(.success, trigger: app.verification) { _, new in new == .done }
    }

    private var peerName: String? {
        if case .peer(_, let name) = app.verificationTarget { return name }
        return nil
    }

    @ViewBuilder private var content: some View {
        switch app.verification {
        case .waitingForOtherDevice:
            if let peerName {
                progress(String(localized: "等 \(peerName) 点“接受”"), detail: String(localized: "请对方打开 Beam，在弹窗里点“接受”。"))
            } else {
                progress(String(localized: "在另一台设备上点“接受”"), detail: String(localized: "打开 Beam 的那台手机或电脑会弹出验证请求。"))
            }
        case .preparing, nil:
            progress(String(localized: "正在准备比对…"), detail: peerName.map { String(localized: "正在和 \($0) 交换加密信息。") } ?? String(localized: "两台设备正在交换钥匙。"))
        case .comparing(let codes):
            comparing(codes)
        case .confirming:
            if let peerName {
                progress(String(localized: "等 \(peerName) 确认…"), detail: String(localized: "让对方也点“一样”。"))
            } else {
                progress(String(localized: "等另一台设备确认…"), detail: String(localized: "在另一台设备上也点“一样”。"))
            }
        case .done:
            done
        case .failed(let message):
            ContentUnavailableView {
                Label("验证没成功", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                VStack(spacing: 12) {
                    // 自己发起的可以当场再发一次；另一边发来的只能等那边重新发起。
                    if !app.verificationIsIncoming {
                        Button {
                            Task {
                                switch app.verificationTarget {
                                case .ownDevice:
                                    await app.startVerification()
                                case .peer(let userID, let name):
                                    await app.startUserVerification(userID: userID, name: name)
                                }
                            }
                        } label: {
                            ButtonLabel(title: String(localized: "重试"))
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .accessibilityIdentifier("verification-retry")
                    }
                    Button {
                        app.closeVerification()
                        onFinish()
                    } label: {
                        ButtonLabel(title: String(localized: "关闭"))
                    }
                    .secondaryCapsule()
                }
            }
            .padding(.top, 40)
        }
    }

    private func progress(_ title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            WaitingDots(size: 9)
                .foregroundStyle(Color.accentColor)
                .frame(height: 36)
            Text(title)
                .font(.title2.bold())
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    /// 表情分行：平常上 4 下 3，无障碍大字号每行 2 个。
    private func emojiRows(_ count: Int) -> [[Int]] {
        let perRow = dynamicTypeSize.isAccessibilitySize ? 2 : 4
        return stride(from: 0, to: count, by: perRow).map { Array($0..<min($0 + perRow, count)) }
    }

    private func comparing(_ codes: VerificationCodes) -> some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Text(codes.matchQuestion)
                    .font(.title2.bold())
                Text(peerName.map { String(localized: "当面或语音核对 \($0) 屏幕上显示的，顺序也要一样。") } ?? String(localized: "看另一台设备上显示的，顺序也要一样。"))
                    .font(.subheadline)
                    .foregroundStyle(.beamSecondary)
            }
            .multilineTextAlignment(.center)
            switch codes {
            case .emojis(let emojis):
                // 7 个排成上 4 下 3，两行都居中（4 列网格会让第二行挤在左边）；无障碍大字号时每行 2 个。
                VStack(spacing: 16) {
                    ForEach(emojiRows(emojis.count), id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(row, id: \.self) { index in
                                VStack(spacing: 4) {
                                    Text(emojis[index].symbol)
                                        .font(.system(size: min(emojiSize, 64)))
                                    Text(emojis[index].name)
                                        .font(.footnote)
                                        .foregroundStyle(.beamSecondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                }
                                // 小屏（375pt）上 4 个 72 宽会贴边：最宽 72，放不下就一起收窄。
                                .frame(minWidth: 0, maxWidth: dynamicTypeSize.isAccessibilitySize ? 140 : 72)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(emojis[index].name)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .padding(.horizontal, 8)
                .background(Color.beamSurface, in: .beamCard)
            case .decimals(let values):
                Text(values.map { String(format: "%04d", Int($0)) }.joined(separator: "  "))
                    .font(.system(.title, design: .monospaced, weight: .bold))
                    .padding(.horizontal, 20)
                    .frame(minHeight: 64)
                    .background(Color.beamSurface, in: .beamCard)
            }
            VStack(spacing: 12) {
                Button {
                    Task { await app.answerVerification(matches: true) }
                } label: {
                    OnboardingButtonLabel(title: String(localized: "一样"))
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("verification-match")
                Button(role: .destructive) {
                    Task { await app.answerVerification(matches: false) }
                } label: {
                    ButtonLabel(title: String(localized: "不一样"))
                }
                .secondaryCapsule(tint: .beamDanger)
                .accessibilityIdentifier("verification-mismatch")
            }
        }
        .padding(.top, 24)
    }

    private var done: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(StatusTone.success.color)
                .accessibilityHidden(true)
            Text(peerName.map { String(localized: "已确认是 \($0) 本人") } ?? String(localized: "验证好了"))
                .font(.title2.bold())
            Text(peerName != nil
                 ? String(localized: "以后如果对方的加密身份变了，聊天顶部会立刻提醒你。")
                 : String(localized: "两台设备互相信任了，以前的消息会陆续出现。"))
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
            Button {
                app.closeVerification()
                onFinish()
            } label: {
                OnboardingButtonLabel(title: String(localized: "完成"))
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .padding(.top, 12)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

/// 主界面上：另一台设备发来验证请求时问一句是不是本人；接受了弹出比对页。
struct IncomingVerificationPrompt: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .alert(
                title,
                isPresented: Binding(
                    get: { app.incomingVerification != nil },
                    // 点按钮时按钮自己处理；这里只防系统把弹窗收了却没回答（按钮先于还是后于这里不一定，放到下一轮）。
                    set: { presented in
                        guard !presented, let id = app.incomingVerification?.id else { return }
                        Task { @MainActor in
                            if app.incomingVerification?.id == id { app.declineIncomingVerification() }
                        }
                    }
                )
            ) {
                Button(isOwnDeviceRequest ? String(localized: "是我，接受") : String(localized: "接受")) { app.acceptIncomingVerification() }
                Button(isOwnDeviceRequest ? String(localized: "不是我") : String(localized: "拒绝"), role: .cancel) { app.declineIncomingVerification() }
            } message: {
                if let request = app.incomingVerification, !request.isOwnDevice {
                    Text("接受后两边会显示同一组 7 个表情，当面或语音核对一致就能确认是本人。")
                } else {
                    // 设备 ID 一起给：两台同名（“Beam iPhone”）时，可以到那台的“我 → 已登录的设备”里核对是哪一台（#39）。
                    let deviceID = app.incomingVerification.map { String(localized: "设备 ID：\($0.deviceID)。") } ?? ""
                    Text("\(deviceID)接受后两边会显示 7 个表情，比对一样就验证好了。不是你本人的设备就点“不是我”。")
                }
            }
            .sheet(isPresented: Binding(
                get: { app.verification != nil && app.verificationIsIncoming },
                set: { presented in if !presented { app.closeVerification() } }
            )) {
                NavigationStack {
                    VerificationFlowView(onFinish: {})
                        .navigationTitle(incomingSheetTitle)
                        #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #endif
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("取消") { app.closeVerification() }
                            }
                        }
                }
                #if os(macOS)
                .frame(minWidth: 440, minHeight: 460)
                #endif
            }
    }

    private var isOwnDeviceRequest: Bool {
        app.incomingVerification?.isOwnDevice ?? true
    }

    private var incomingSheetTitle: String {
        if case .peer = app.verificationTarget { return String(localized: "验证身份") }
        return String(localized: "验证设备")
    }

    private var title: String {
        if let request = app.incomingVerification, !request.isOwnDevice {
            let fallback = app.handle(request.senderID)
            return String(localized: "“\(request.senderName ?? fallback)”想和你核对身份")
        }
        let name = app.incomingVerification?.deviceName ?? String(localized: "你的另一台设备")
        return String(localized: "“\(name)”想验证身份")
    }
}

/// 私聊详情里点“验证对方身份”弹出的比对面板。
struct VerifyPeerSheet: View {
    let userID: String
    let name: String

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VerificationFlowView(onFinish: { dismiss() })
                .navigationTitle("验证身份")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 460)
        #endif
        .task { await app.startUserVerification(userID: userID, name: name) }
        .onDisappear {
            if !app.verificationIsIncoming { app.closeVerification() }
        }
    }
}

extension VerificationCodes {
    /// 比对表情，还是比对数字（对方客户端不支持表情时）。
    var matchQuestion: String {
        switch self {
        case .emojis: String(localized: "两边的表情一样吗？")
        case .decimals: String(localized: "两边的数字一样吗？")
        }
    }
}
