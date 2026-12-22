import BeamCore
import SwiftUI
import UniformTypeIdentifiers

/// 输入聊天恢复密码，找回以前的消息（验证这台设备时、“我 → 聊天恢复密码”里都用它）。
///
/// 不用一格一格的表单：一句说明、一个输入框、键盘上方一颗玻璃胶囊提交（照登录页）。
/// 进来就弹键盘；输入或粘贴时自动每 4 个一组，下面数着位数，输到恢复密码里没有的字符当场说；
/// 粘贴一整串对的就直接提交。没找回来输入框晃一下、震一下，内容不清空；
/// 找回来了亮绿勾、震一下，停一会儿再让外面换页（`succeeded`），不是“啪”一下没了。
struct RecoveryKeyEntry: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var succeeded: Bool
    @State private var input = ""
    @State private var error: String?
    @State private var isWorking = false
    @State private var isUsingPasskey = false
    @State private var passkeyState: PasskeyRecoveryAvailability = PasskeyService.isSupported ? .checking : .unsupported
    @State private var passkeyError: String?
    @State private var rejections = 0
    @State private var isImporting = false
    @State private var isScanning = false
    @FocusState private var focused: Bool

    /// iPhone 上用 UIKit 的选择器：SwiftUI 的 `.fileImporter` 在真机上点“打开”可能没反应（见 `DocumentPicker`）。
    private func importFile() {
        #if os(iOS)
        DocumentPicker.present(types: [.plainText, .text], allowsMultipleSelection: false) { urls in
            if let url = urls.first { read(url) }
        }
        #else
        isImporting = true
        #endif
    }

    private func read(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            // 选择器拷进临时目录的那份（里面是恢复密码）读完就删，不留在磁盘上（#66）。
            OutgoingFiles.discardImported(url)
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            error = String(localized: "这个文件读不出来")
            return
        }
        guard RecoveryKeyFormat.extract(from: text) != nil else {
            error = String(localized: "这个文件里没找到恢复密码")
            return
        }
        pasted(text)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !succeeded {
                    passkeyBlock
                }
                Text(manualPrompt)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                field
                status
                if !succeeded {
                    // 不放在键盘上方：那里只留提交，免得两颗大按钮把输入框挤没了。
                    IdentityResetButton()
                        .disabled(isWorking || isUsingPasskey)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                }
            }
            .padding(16)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.beamBackground)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            submit.padding(.vertical, 12)
        }
        .animation(Motion.snappy(reduceMotion), value: error)
        .animation(Motion.snappy(reduceMotion), value: passkeyError)
        .animation(Motion.standard(reduceMotion), value: passkeyState)
        .animation(Motion.standard(reduceMotion), value: succeeded)
        .sensoryFeedback(.error, trigger: rejections)
        .sensoryFeedback(.success, trigger: succeeded) { _, new in new }
        .task { await checkPasskey() }
    }

    private var hasAvailablePasskey: Bool {
        if case .available = passkeyState { return true }
        return false
    }

    private var manualPrompt: LocalizedStringKey {
        if hasAvailablePasskey, !succeeded {
            return "或手动输入开启聊天恢复密码时保存的那串字符（不是登录密码）。"
        }
        return "输入开启聊天恢复密码时保存的那串字符（不是登录密码），这台设备就能看到以前的消息。"
    }

    @ViewBuilder private var passkeyBlock: some View {
        switch passkeyState {
        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在检查通行密钥…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
        case .available(let records):
            VStack(alignment: .leading, spacing: 12) {
                Text("这个账号已用通行密钥保存恢复密码，验证后即可找回以前的消息。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                Button {
                    recoverWithPasskey(records)
                } label: {
                    ButtonLabel(title: String(localized: "用通行密钥找回"), systemImage: "person.badge.key.fill", isWorking: isUsingPasskey)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(isUsingPasskey || isWorking || app.chat == nil || app.isResettingIdentity || app.isChangingRecovery)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("recovery-key-passkey")
                if let passkeyError {
                    Text(passkeyError)
                        .font(.footnote)
                        .foregroundStyle(Color.beamDanger)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
            }
            .padding(16)
            .background(Color.beamSurface, in: .beamCard)
            .padding(.bottom, 4)
        case .outdated:
            StatusCard(
                tone: .danger,
                title: String(localized: "通行密钥记录已过期"),
                detail: String(localized: "聊天恢复密码已经换过新的，原来的通行密钥不能再用了。请手动输入新的恢复密码。")
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.beamSurface, in: .beamCard)
        case .newerVersion:
            StatusCard(
                tone: .progress,
                title: String(localized: "通行密钥记录版本较新"),
                detail: String(localized: "这份通行密钥记录是更新版本的 Beam 保存的，请更新 App 或手动输入恢复密码。")
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.beamSurface, in: .beamCard)
        case .unreachable:
            HStack(alignment: .center, spacing: 12) {
                StatusCard(
                    tone: .progress,
                    title: String(localized: "暂时没查到通行密钥记录"),
                    detail: String(localized: "可以重试一次，或直接手动输入恢复密码。")
                )
                Spacer(minLength: 0)
                Button("重试") {
                    Task { await checkPasskey() }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.beamSurface, in: .beamCard)
        case .none, .unsupported:
            EmptyView()
        }
    }

    private var field: some View {
        TextField("EsTc LW2K PGiF …", text: $input, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.body.monospaced())
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.asciiCapable)
            #endif
            .lineLimit(3...4)
            .focused($focused)
            .disabled(succeeded)
            .onChange(of: input) { _, new in inputChanged(new) }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(Color.beamSurface, in: .beamCard)
            .overlay {
                RoundedRectangle.beamCard
                    .strokeBorder(Color.beamDanger, lineWidth: 1)
                    .opacity(error == nil && invalid.isEmpty ? 0 : 1)
            }
            // 底部一条细进度线：输了多少（满 48 位变绿），不用盯着数字看（#39）。
            .overlay(alignment: .bottom) {
                GeometryReader { proxy in
                    let fraction = min(Double(RecoveryKeyFormat.count(input)) / Double(RecoveryKeyFormat.length), 1)
                    Capsule()
                        .fill(RecoveryKeyFormat.isComplete(input) ? StatusTone.success.color : Color.accentColor)
                        .frame(width: proxy.size.width * fraction, height: 2)
                        .animation(Motion.snappy(reduceMotion), value: fraction)
                }
                .frame(height: 2)
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
                .opacity(succeeded || input.isEmpty ? 0 : 1)
                .accessibilityHidden(true)
            }
            .modifier(Shake(trigger: reduceMotion ? 0 : rejections))
            .accessibilityIdentifier("recovery-key-input")
    }

    /// 输入框下面一行：位数 / 字符不对 / 没找回来的原因 / 找回来了；右边“粘贴”。
    private var status: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if succeeded {
                    Label("找回来了，以前的消息正在同步", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(StatusTone.success.color)
                } else if let error {
                    Text(error)
                        .foregroundStyle(Color.beamDanger)
                } else if !invalid.isEmpty {
                    Text(invalidMessage)
                        .foregroundStyle(Color.beamDanger)
                } else if RecoveryKeyFormat.isComplete(input) {
                    Label("位数对了", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(StatusTone.success.color)
                } else {
                    Text("\(RecoveryKeyFormat.count(input)) / \(RecoveryKeyFormat.length)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !succeeded {
                #if os(iOS)
                // 打印在纸上、写在本子上、别的设备屏幕上的：用相机扫（#38），只放一个图标，行里挤得下。
                if RecoveryKeyScanner.isSupported {
                    Button("扫描恢复密码", systemImage: "text.viewfinder") { isScanning = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .sheet(isPresented: $isScanning) {
                            RecoveryKeyScanner { key in pasted(key) }
                        }
                }
                #endif
                // 存成文件的那份：直接选文件，或者把整个文件的内容粘过来，都能挑出恢复密码。
                Button("从文件", systemImage: "doc", action: importFile)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    #if os(macOS)
                    .fileImporter(isPresented: $isImporting, allowedContentTypes: [.plainText, .text]) { result in
                        if case .success(let url) = result { read(url) }
                    }
                    #endif
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    Task { @MainActor in pasted(text) }
                }
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .labelStyle(.titleAndIcon)
            }
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder private var submit: some View {
        let button = Button(action: recover) {
            OnboardingButtonLabel(title: succeeded ? String(localized: "找回来了") : String(localized: "找回以前的消息"), isWorking: isWorking)
        }
        .buttonBorderShape(.capsule)
        .disabled(!canSubmit)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("recovery-key-submit")

        // 有通行密钥时首位主按钮留给“用通行密钥找回”，输入框没字时不放两颗蓝色主按钮。
        if hasAvailablePasskey && input.isEmpty && !succeeded {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.glassProminent)
        }
    }

    private var invalid: [Character] { RecoveryKeyFormat.invalidCharacters(input) }

    /// 输错的字符具体说可能是哪个（0 → 小写 o，I / l → 1 或 i），别的字符只说没有（#39）。
    private var invalidMessage: String {
        let hints = invalid.compactMap { character in
            RecoveryKeyFormat.suggestion(for: character).map { String(localized: "“\(String(character))”可能是\($0)") }
        }
        guard hints.count == invalid.count else {
            return String(localized: "恢复密码里没有“\(String(invalid))”，看看是不是看错了")
        }
        return String(localized: "恢复密码里没有容易看混的字符：") + hints.joined(separator: String(localized: "，"))
    }

    /// 不强求 48 位才让点：万一 SDK 换了格式也不会把人卡死，对不对交给服务器上的备份判断。
    private var canSubmit: Bool {
        !isWorking && !isUsingPasskey && !succeeded && app.chat != nil && !app.isResettingIdentity && !app.isChangingRecovery
            && RecoveryKeyFormat.count(input) > 0 && invalid.isEmpty
    }

    private func inputChanged(_ new: String) {
        error = nil
        // 多行输入框的回车是换行：当成“提交”。
        let submitted = new.contains("\n")
        // 整段粘进来的（带中文说明的那份文件）：挑出恢复密码那一段。
        if !RecoveryKeyFormat.invalidCharacters(new).isEmpty, let key = RecoveryKeyFormat.extract(from: new) {
            input = key
            if canSubmit, RecoveryKeyFormat.isComplete(key) { recover() }
            return
        }
        let formatted = RecoveryKeyFormat.grouped(new)
        if formatted != new { input = formatted }
        if submitted, canSubmit { recover() }
    }

    private func pasted(_ text: String) {
        input = RecoveryKeyFormat.extract(from: text) ?? RecoveryKeyFormat.grouped(text)
        if RecoveryKeyFormat.isComplete(input), canSubmit { recover() }
    }

    private func checkPasskey() async {
        guard PasskeyService.isSupported else {
            if !succeeded { focused = true }
            return
        }
        passkeyState = .checking
        let state = await app.passkeyRecoveryAvailability()
        guard !Task.isCancelled else { return }
        passkeyState = state
        // 有通行密钥记录（或刚查到异常提示）时不自动弹键盘，免得挡住通行密钥按钮或提示（docs/M4.md）。
        if !succeeded, state == .none, input.isEmpty {
            focused = true
        }
    }

    private func recoverWithPasskey(_ records: [PasskeyRecoveryRecord]) {
        guard !isUsingPasskey, !isWorking, !succeeded, app.chat != nil else { return }
        focused = false
        isUsingPasskey = true
        passkeyError = nil
        error = nil
        Task {
            defer { isUsingPasskey = false }
            do {
                try await app.recoverWithPasskey(records: records)
                succeeded = true
            } catch PasskeyServiceError.cancelled {
                // 用户取消系统弹窗：静默返回。
            } catch PasskeyRecoveryError.recoveryKeyRotated {
                passkeyState = .outdated
                passkeyError = nil
                rejections += 1
            } catch {
                passkeyError = error.userMessage
                rejections += 1
            }
        }
    }

    private func recover() {
        let key = input
        guard canSubmit, let chat = app.chat else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await chat.recover(with: key)
                focused = false
                succeeded = true
            } catch {
                self.error = error.userMessage
                rejections += 1
            }
        }
    }
}

/// “忘了恢复密码？”：确认 → 输登录密码或去浏览器批准（服务器要确认是本人）→ 重置加密身份，
/// 新的恢复密码照“开启”一样亮出来给用户存（`AppModel.unsavedRecoveryKey`）。
/// 输恢复密码的页面、没路可走的“验证这台设备”都用它。
struct IdentityResetButton: View {
    var title = String(localized: "忘了恢复密码？")
    /// 页面上唯一的出路时用蓝色主按钮，否则普通玻璃。
    var prominent = false
    var message = String(localized: "以前的加密消息在这台设备上就再也看不到了（还登录着的其他设备上能看的不受影响），联系人会看到你的安全身份变了。以后的新消息照常。")

    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var isConfirming = false
    @State private var isEnteringPassword = false
    @State private var approvalURL: URL?
    @State private var isWorking = false
    @State private var error: String?
    /// 出错时重置已经开始了（可能已经做完、只差开恢复密码）：给“重试”，不从头再重置一遍。
    @State private var retryable = false

    var body: some View {
        styled(Button { isConfirming = true } label: {
            ButtonLabel(title: title, isWorking: isWorking)
        })
        .buttonBorderShape(.capsule)
        .disabled(isWorking || app.chat == nil || app.isChangingRecovery)
        .accessibilityIdentifier("recovery-key-forgot")
        .confirmationDialog(title, isPresented: $isConfirming, titleVisibility: .visible) {
            Button("重置，生成新的恢复密码", role: .destructive, action: start)
        } message: {
            Text(message)
        }
        .sheet(isPresented: $isEnteringPassword) {
            IdentityResetPasswordSheet { password in
                try await app.finishIdentityReset(password: password)
            } onCancel: {
                Task { await app.cancelIdentityReset() }
            }
        }
        .alert("在浏览器里批准", isPresented: approvalBinding) {
            Button("已经批准了", action: finishAfterApproval)
            Button("取消", role: .cancel) { Task { await app.cancelIdentityReset() } }
        } message: {
            Text("服务器要你在浏览器里确认是本人。批准后回到这里继续。")
        }
        .alert("没重置成", isPresented: errorBinding) {
            if retryable {
                Button("重试", action: finishAfterApproval)
                Button("取消", role: .cancel) { Task { await app.cancelIdentityReset() } }
            } else {
                Button("好") {}
            }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder private func styled(_ button: some View) -> some View {
        if prominent {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.glass)
        }
    }

    private var approvalBinding: Binding<Bool> {
        Binding(get: { approvalURL != nil }, set: { if !$0 { approvalURL = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { error != nil }, set: { if !$0 { error = nil } })
    }

    private func start() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            let auth: IdentityResetAuth
            do {
                auth = try await app.startIdentityReset()
            } catch {
                await app.cancelIdentityReset()
                retryable = false
                self.error = error.userMessage
                return
            }
            switch auth {
            case .none:
                await submit()
            case .password:
                isEnteringPassword = true
            case .browser(let url):
                openURL(url)
                approvalURL = url
            }
        }
    }

    /// 浏览器里批准了回来、或者出错后点“重试”：转着圈提交。
    private func finishAfterApproval() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            await submit()
        }
    }

    /// 没成不取消：服务器那边可能已经换好身份、只差开恢复密码（断网之类），重试直接接着开，
    /// 不用再做一次重置。用户点“取消”才放弃。
    private func submit() async {
        do {
            try await app.finishIdentityReset(password: nil)
        } catch {
            retryable = true
            self.error = error.userMessage
        }
    }
}

/// 重置加密身份前输登录密码（服务器要确认是本人）。
private struct IdentityResetPasswordSheet: View {
    let onSubmit: (String) async throws -> Void
    let onCancel: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?
    @State private var finished = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                SecureField("登录密码", text: $password)
                    .textFieldStyle(.plain)
                    .textContentType(.password)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(submit)
                    .onChange(of: password) { error = nil }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 52)
                    .background(Color.beamSurface, in: .beamCard)
                    .accessibilityIdentifier("identity-reset-password")
                Group {
                    if let error {
                        Text(error).foregroundStyle(Color.beamDanger)
                    } else {
                        Text("服务器要确认是你本人在重置。")
                            .foregroundStyle(.secondary)
                        if app.appleLinked == true {
                            Text(AppleSignIn.passwordHint).foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.footnote)
                .padding(.horizontal, 20)
                Button(action: submit) {
                    OnboardingButtonLabel(title: String(localized: "重置"), isWorking: isWorking)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .tint(Color.beamDanger)
                .disabled(isWorking || password.isEmpty)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(Color.beamBackground)
            .navigationTitle("输入登录密码")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isWorking)
                }
            }
            #endif
        }
        .onAppear { focused = true }
        // 提交中不让关：服务器那边可能已经在换身份了，半路关掉不知道停在哪。
        .interactiveDismissDisabled(isWorking)
        .onDisappear { if !finished { onCancel() } }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 400, minHeight: 260)
        #endif
    }

    private func submit() {
        guard !isWorking, !password.isEmpty else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await onSubmit(password)
                finished = true
                dismiss()
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
