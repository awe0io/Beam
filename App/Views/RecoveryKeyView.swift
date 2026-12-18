import BeamCore
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 聊天恢复密码（Matrix 的恢复密钥 + 服务器上的密钥备份）：
/// - 没开：说明一句，整行按钮“开启”，开好后把恢复密码给用户看一次，让他用通行密钥保存、拷贝或存成文件。
/// - 开了：绿色状态，支持管理通行密钥找回，也可以换一个新的（旧的作废）。
/// - 这个账号开过、但这台设备还没拿到钥匙：优先用通行密钥找回，或者让用户输入那时保存的恢复密码。
///
/// 只给系统生成的恢复密码（不让自设口令：弱口令容易被猜，也容易和登录密码搞混）。
/// “我 → 聊天恢复密码”推入它；聊天页顶部的提醒用 Sheet 打开它。
struct RecoveryKeyView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 嵌在“验证这台设备”里时用那边的标题，不让标题跳。
    var title = String(localized: "聊天恢复密码")
    /// 刚找回来：输入页多停一会儿，让用户看到绿勾（见 `RecoveryKeyEntry`）。
    @State private var justRecovered = false
    @State private var isWorking = false
    @State private var error: String?
    @State private var isConfirmingReset = false
    @State private var copied = false
    /// 恢复密码展示页上核对过（点过）的组。
    @State private var checkedGroups: Set<Int> = []
    @State private var passkeyState: PasskeyRecoveryAvailability = PasskeyService.isSupported ? .checking : .unsupported
    @State private var isSavingPasskey = false
    @State private var passkeySaved = false
    @State private var isRemovingPasskeys = false
    @State private var isConfirmingRemovePasskeys = false
    @State private var isShowingSavePasskeySheet = false
    @State private var passkeyError: String?
    @State private var passkeySuccess: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if app.unsavedRecoveryKey == nil, app.recovery == .needsRecoveryKey || justRecovered {
                RecoveryKeyEntry(succeeded: $justRecovered)
            } else {
                BeamForm {
                    if let key = app.unsavedRecoveryKey {
                        reveal(key)
                    } else {
                        switch app.recovery {
                        case .unknown: checking
                        case .disabled: disabled
                        case .enabled: enabled
                        case .needsRecoveryKey: EmptyView()
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog("换一个新的恢复密码？", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("换新的", role: .destructive) { run { try await $0.resetRecoveryKey() } }
        } message: {
            if PasskeyService.isSupported {
                Text("旧的恢复密码会作废，之前用通行密钥保存的记录也会清除，换好后可以重新保存。以前的消息还在，用新的恢复密码就能找回。")
            } else {
                Text("旧的恢复密码会作废。以前的消息还在，用新的恢复密码就能找回。")
            }
        }
        .confirmationDialog("移除已保存的通行密钥？", isPresented: $isConfirmingRemovePasskeys, titleVisibility: .visible) {
            Button("移除", role: .destructive, action: removePasskeys)
        } message: {
            Text("这会清除服务器上的通行密钥找回记录，以后换设备需要手动输入恢复密码或用另一台设备验证。你拷贝或存成文件的恢复密码不受影响。")
        }
        .sheet(isPresented: $isShowingSavePasskeySheet) {
            SavePasskeyRecoverySheet {
                passkeySuccess = String(localized: "已保存，换设备时可以用通行密钥找回聊天记录。")
                Task { await refreshPasskey() }
            }
        }
        .topNotice(String(localized: "通行密钥"), message: $passkeyError, tone: .danger)
        .topNotice(String(localized: "已用通行密钥保存"), message: $passkeySuccess, tone: .success)
        .onChange(of: app.recovery) { error = nil }
        .onChange(of: justRecovered) { _, done in
            guard done else { return }
            Task {
                try? await Task.sleep(for: .seconds(0.8))
                justRecovered = false
            }
        }
        .task(id: shouldLoadPasskeyStatus) {
            guard shouldLoadPasskeyStatus else { return }
            await refreshPasskey()
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .sensoryFeedback(.success, trigger: passkeySaved) { _, new in new }
        .onDisappear { RecoveryKeyExport.cleanUp() }
    }

    /// 自己在做，或者注册后的自动设置正在开（这时点按钮会撞上）。
    private var isBusy: Bool { isWorking || app.isChangingRecovery }

    private var shouldLoadPasskeyStatus: Bool {
        PasskeyService.isSupported && app.recovery == .enabled && app.unsavedRecoveryKey == nil
    }

    // MARK: 各个状态

    private var checking: some View {
        Section {
            HStack(spacing: 10) {
                ProgressView()
                Text("正在和服务器核对…")
                    .foregroundStyle(.secondary)
            }
        } footer: {
            Text("开启后，换手机或重装时输入聊天恢复密码，就能找回以前的消息。")
        }
    }

    @ViewBuilder private var disabled: some View {
        Section {
            StatusValueRow(title: String(localized: "状态"), value: String(localized: "未开启"), tone: .danger)
        } footer: {
            Text("现在换手机、重装或退出登录后，以前的消息就看不到了。")
        }
        Section {
            actionRow(String(localized: "开启聊天恢复密码")) { try await $0.enableRecovery() }
        } footer: {
            footer(String(localized: "开启后会给你一串恢复密码，只显示这一次，记得存好。"))
        }
    }

    @ViewBuilder private var enabled: some View {
        Section {
            StatusValueRow(title: String(localized: "状态"), value: String(localized: "已开启"), tone: .success)
        } footer: {
            Text("换手机或重装后，输入聊天恢复密码就能找回以前的消息。")
        }
        if PasskeyService.isSupported {
            passkeySection
        }
        Section {
            Button {
                isConfirmingReset = true
            } label: {
                rowLabel(String(localized: "换一个新的恢复密码"))
            }
            .disabled(isBusy || isRemovingPasskeys || app.chat == nil)
        } footer: {
            footer(String(localized: "忘了恢复密码时用：旧的作废，给你一个新的。"))
        }
    }

    @ViewBuilder private var passkeySection: some View {
        Section {
            switch passkeyState {
            case .checking:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在检查通行密钥…")
                        .foregroundStyle(.secondary)
                }
            case .available(let records):
                StatusValueRow(
                    title: String(localized: "通行密钥"),
                    value: records.count == 1 ? String(localized: "已保存") : String(localized: "已保存 \(records.count) 个"),
                    tone: .success
                )
                if records.count < PasskeyRecovery.maxRecords {
                    Button {
                        isShowingSavePasskeySheet = true
                    } label: {
                        Text("再添一个通行密钥")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .disabled(isBusy || isRemovingPasskeys || app.chat == nil)
                }
                Button(role: .destructive) {
                    isConfirmingRemovePasskeys = true
                } label: {
                    HStack {
                        Text("移除已保存的通行密钥")
                        Spacer()
                        if isRemovingPasskeys { ProgressView() }
                    }
                    .contentShape(.rect)
                }
                .disabled(isBusy || isRemovingPasskeys)
            case .none:
                StatusValueRow(title: String(localized: "通行密钥"), value: String(localized: "未保存"), tone: .neutral)
                Button {
                    isShowingSavePasskeySheet = true
                } label: {
                    Text("用通行密钥保存恢复密码")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .disabled(isBusy || app.chat == nil)
            case .outdated:
                StatusValueRow(title: String(localized: "通行密钥"), value: String(localized: "已过期"), tone: .danger)
                Button {
                    isShowingSavePasskeySheet = true
                } label: {
                    Text("重新用通行密钥保存")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .disabled(isBusy || isRemovingPasskeys || app.chat == nil)
                Button(role: .destructive) {
                    isConfirmingRemovePasskeys = true
                } label: {
                    HStack {
                        Text("移除旧的通行密钥记录")
                        Spacer()
                        if isRemovingPasskeys { ProgressView() }
                    }
                    .contentShape(.rect)
                }
                .disabled(isBusy || isRemovingPasskeys)
            case .newerVersion:
                StatusValueRow(title: String(localized: "通行密钥"), value: String(localized: "版本较新"), tone: .progress)
            case .unreachable:
                StatusValueRow(title: String(localized: "通行密钥"), value: String(localized: "暂时查不到"), tone: .progress)
                Button("重试") {
                    Task { await refreshPasskey() }
                }
            case .unsupported:
                EmptyView()
            }
        } header: {
            Text("通行密钥找回")
        } footer: {
            Text(passkeySectionFooter)
        }
    }

    private var passkeySectionFooter: LocalizedStringKey {
        switch passkeyState {
        case .available:
            "换设备时可以用通行密钥找回聊天记录。移除记录只会清掉通行密钥找回方式，不会让拷贝或存成文件的恢复密码失效。"
        case .outdated:
            "聊天恢复密码已经换过新的，旧的通行密钥记录不能再用了。核对新的恢复密码后即可重新保存。"
        case .newerVersion:
            "服务器上的通行密钥记录来自更新版本的 Beam，更新 App 后即可使用。"
        case .unreachable:
            "暂时连不上服务器，请稍后再试。"
        case .checking, .none, .unsupported:
            "用通行密钥加密保存恢复密码后，换设备时不用手动抄写。Beam 不保存恢复密码明文，添加前需先核对一次。"
        }
    }

    @ViewBuilder private func reveal(_ key: String) -> some View {
        Section {
            // 每 4 个一组排成 3 行，方便逐组核对、抄写（照 Apple 账号恢复密钥的样子）。
            // 无障碍大字号时 4 列放不下，切 2 列。
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: dynamicTypeSize.isAccessibilitySize ? 2 : 4), spacing: 10) {
                ForEach(Array(key.split(separator: " ").enumerated()), id: \.offset) { index, group in
                    // 抄写、核对时点一组打一个勾（变绿），不容易漏组（#39）。
                    let checked = checkedGroups.contains(index)
                    Button {
                        if checked { checkedGroups.remove(index) } else { checkedGroups.insert(index) }
                    } label: {
                        Text(group)
                            .font(.body.monospaced().weight(.medium))
                            .foregroundStyle(checked ? StatusTone.success.color : .primary)
                            .overlay(alignment: .topTrailing) {
                                if checked {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(StatusTone.success.color)
                                        .offset(x: 9, y: -3)
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("第 \(index + 1) 组，\(group.map(String.init).joined(separator: " "))")
                    .accessibilityValue(checked ? String(localized: "已核对") : String(localized: "未核对"))
                    .accessibilityHint(checked ? String(localized: "取消核对标记") : String(localized: "标为已核对"))
                }
            }
            .padding(.vertical, 8)
            .animation(Motion.snappy(reduceMotion), value: checkedGroups)
            .sensoryFeedback(.selection, trigger: checkedGroups)
            .onChange(of: key) {
                checkedGroups = []
                passkeySaved = false
            }
        } header: {
            Text("你的聊天恢复密码")
        } footer: {
            if PasskeyService.isSupported {
                Text("可以用通行密钥保存，换设备时更方便找回；也可以拷贝或存成文件备份。只显示这一次，Beam 和服务器都不保存明文。设备都退出了又忘了它，以前的消息就找不回了。")
            } else {
                Text("抄写或核对时点一组打一个勾。只显示这一次。存到安全的地方，比如“密码”App 的备注里，或者打印出来。Beam 和服务器都不保存它。忘了的话，在还登录着的设备上换一个新的；设备都退出了又忘了它，以前的消息就找不回了。")
            }
        }
        // 按钮一样高；放在同一个定宽容器里撑满，上面两个合起来和下面一个严格一样宽，大字号也不会截断。
        Section {
            VStack(spacing: 12) {
                if PasskeyService.isSupported {
                    if passkeySaved {
                        Label("已用通行密钥保存", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(StatusTone.success.color)
                            .padding(.vertical, 6)
                            .accessibilityIdentifier("recovery-key-passkey-saved")
                    } else {
                        Button {
                            saveWithPasskey(key)
                        } label: {
                            ButtonLabel(title: String(localized: "用通行密钥保存"), systemImage: "person.badge.key.fill", width: nil, isWorking: isSavingPasskey)
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(isSavingPasskey || isBusy)
                        .accessibilityIdentifier("recovery-key-save-passkey")
                    }
                }
                HStack(spacing: 12) {
                    Button {
                        copy(key)
                    } label: {
                        ButtonLabel(title: copied ? String(localized: "已拷贝") : String(localized: "拷贝"), systemImage: copied ? "checkmark" : "doc.on.doc", width: nil)
                    }
                    ShareLink(item: export(key), preview: SharePreview(String(localized: "Beam 聊天恢复密码"))) {
                        ButtonLabel(title: String(localized: "存成文件"), systemImage: "square.and.arrow.up", width: nil)
                    }
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .disabled(isSavingPasskey)
                savedConfirmButton
            }
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .animation(Motion.standard(reduceMotion), value: passkeySaved)
        }
    }

    @ViewBuilder private var savedConfirmButton: some View {
        let button = Button {
            RecoveryKeyExport.cleanUp()
            app.recoveryKeySaved()
        } label: {
            ButtonLabel(title: String(localized: "我已经存好了"), width: nil)
        }
        .buttonBorderShape(.capsule)
        .disabled(isSavingPasskey)

        // 同一屏只留一个蓝色主按钮：支持通行密钥且还没保存时，“用通行密钥保存”在首位高亮；
        // 存完后或不支持通行密钥时，“我已经存好了”高亮。
        if !PasskeyService.isSupported || passkeySaved {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.glass)
        }
    }

    // MARK: 小零件

    private func export(_ key: String) -> RecoveryKeyExport {
        // 文件里写的“生成时间”是恢复密码生成的时间，不是打开这页的时间。
        let now = app.unsavedRecoveryKeyCreated ?? Date()
        let userID = app.session?.userID
        return RecoveryKeyExport(
            fileName: RecoveryKeyFile.fileName(localpart: userID?.localpart ?? "", date: now),
            contents: RecoveryKeyFile.contents(key: key, userID: userID?.description ?? "", date: now)
        )
    }

    /// 整行可点的按钮行，做事时行尾转圈（硬规则 2、19：不要横跨整屏的大按钮）。
    private func actionRow(_ title: String, _ action: @escaping (any ChatService) async throws -> String) -> some View {
        Button {
            run(action)
        } label: {
            rowLabel(title)
        }
        .disabled(isBusy || app.chat == nil)
    }

    private func rowLabel(_ title: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            if isBusy { ProgressView() }
        }
        .contentShape(.rect)
    }

    @ViewBuilder private func footer(_ text: String?) -> some View {
        if let error {
            Text(error).foregroundStyle(Color.beamDanger)
        } else if let text {
            Text(text)
        }
    }

    private func run(_ action: @escaping (any ChatService) async throws -> String) {
        guard app.chat != nil, !isWorking, !app.isChangingRecovery else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                // 存在 AppModel 里：开着的时候用户关了页面，回来还能看到这串恢复密码。
                try await app.changeRecovery(action)
                copied = false
                passkeySaved = false
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func saveWithPasskey(_ key: String) {
        guard !isSavingPasskey, !isBusy else { return }
        isSavingPasskey = true
        passkeyError = nil
        Task {
            defer { isSavingPasskey = false }
            do {
                try await app.saveRecoveryKeyWithPasskey(key)
                passkeySaved = true
            } catch PasskeyServiceError.cancelled {
                // 用户取消系统弹窗：静默返回。
            } catch {
                passkeyError = error.userMessage
            }
        }
    }

    private func refreshPasskey() async {
        guard PasskeyService.isSupported else { return }
        passkeyState = .checking
        passkeyState = await app.passkeyRecoveryAvailability()
    }

    private func removePasskeys() {
        guard !isRemovingPasskeys else { return }
        isRemovingPasskeys = true
        passkeyError = nil
        Task {
            defer { isRemovingPasskeys = false }
            do {
                try await app.removePasskeyRecoveryRecords()
                await refreshPasskey()
            } catch {
                passkeyError = error.userMessage
            }
        }
    }

    /// 只拷到本机剪贴板，两分钟后自动清掉（不经通用剪贴板同步到别的设备）。
    private func copy(_ key: String) {
        Clipboard.copySecret(key, lifetime: .seconds(120))
        copied = true
        // 过一会儿变回“拷贝”，想再拷一次也看得出能点。
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// 已经开启恢复密码的用户想补存通行密钥：先输入并核对现有恢复密码，再调通行密钥加密保存（docs/M4.md）。
private struct SavePasskeyRecoverySheet: View {
    let onSaved: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var input = ""
    @State private var error: String?
    @State private var isWorking = false
    @State private var rejections = 0
    @State private var isImporting = false
    @FocusState private var focused: Bool

    private var invalid: [Character] { RecoveryKeyFormat.invalidCharacters(input) }

    private var invalidMessage: String {
        let hints = invalid.compactMap { character in
            RecoveryKeyFormat.suggestion(for: character).map { String(localized: "“\(String(character))”可能是\($0)") }
        }
        guard hints.count == invalid.count else {
            return String(localized: "恢复密码里没有“\(String(invalid))”，看看是不是看错了")
        }
        return String(localized: "恢复密码里没有容易看混的字符：\(hints.joined(separator: String(localized: "，")))")
    }

    private var canSubmit: Bool {
        !isWorking && app.chat != nil && !app.isChangingRecovery
            && RecoveryKeyFormat.count(input) > 0 && invalid.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Beam 不保存恢复密码明文。先输入你保存的聊天恢复密码核对一次，再用通行密钥加密保存。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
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
                        .onChange(of: input) { _, new in inputChanged(new) }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .background(Color.beamSurface, in: .beamCard)
                        .overlay {
                            RoundedRectangle.beamCard
                                .strokeBorder(Color.beamDanger, lineWidth: 1)
                                .opacity(error == nil && invalid.isEmpty ? 0 : 1)
                        }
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
                            .opacity(input.isEmpty ? 0 : 1)
                            .accessibilityHidden(true)
                        }
                        .modifier(Shake(trigger: reduceMotion ? 0 : rejections))
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Group {
                            if let error {
                                Text(error).foregroundStyle(Color.beamDanger)
                            } else if !invalid.isEmpty {
                                Text(invalidMessage).foregroundStyle(Color.beamDanger)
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
                    .padding(.horizontal, 20)
                }
                .padding(16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.beamBackground)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button(action: submit) {
                    OnboardingButtonLabel(title: String(localized: "核对并保存"), isWorking: isWorking)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(!canSubmit)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .navigationTitle("核对恢复密码")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isWorking)
                }
            }
        }
        .interactiveDismissDisabled(isWorking)
        .sensoryFeedback(.error, trigger: rejections)
        .onAppear { focused = true }
    }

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

    private func inputChanged(_ new: String) {
        error = nil
        let submitted = new.contains("\n")
        if !RecoveryKeyFormat.invalidCharacters(new).isEmpty, let key = RecoveryKeyFormat.extract(from: new) {
            input = key
            return
        }
        let formatted = RecoveryKeyFormat.grouped(new)
        if formatted != new { input = formatted }
        if submitted, canSubmit { submit() }
    }

    private func pasted(_ text: String) {
        error = nil
        input = RecoveryKeyFormat.extract(from: text) ?? RecoveryKeyFormat.grouped(text)
    }

    private func submit() {
        let key = input
        guard canSubmit else { return }
        focused = false
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.verifyAndSaveRecoveryKeyWithPasskey(key)
                onSaved()
                dismiss()
            } catch PasskeyServiceError.cancelled {
                // 用户取消系统弹窗：静默留在当前页。
            } catch {
                self.error = error.userMessage
                rejections += 1
            }
        }
    }
}

/// 聊天页顶部的提醒：没开恢复密码、或这台设备还没输入时出现，点了打开 `RecoveryKeyView`。
struct RecoveryReminder: View {
    let status: RecoveryStatus
    /// 给了恢复密码、用户点了“稍后”还没存。
    var unsaved = false
    var iconSize: CGFloat = 44
    let action: () -> Void

    var body: some View {
        DisclosureButtonRow(action: action) {
            if unsaved {
                IconRow(systemImage: "key.fill", tint: Color.beamDanger, title: String(localized: "存好聊天恢复密码"), subtitle: String(localized: "还没存，换手机会丢聊天记录"), iconSize: iconSize)
            } else if status == .needsRecoveryKey {
                IconRow(systemImage: "key.fill", title: String(localized: "输入恢复密码"), subtitle: String(localized: "找回以前的消息"), iconSize: iconSize)
            } else {
                IconRow(systemImage: "key.fill", tint: Color.beamDanger, title: String(localized: "开启聊天恢复密码"), subtitle: String(localized: "聊天记录还没备份，换手机会丢"), iconSize: iconSize)
            }
        }
        .accessibilityIdentifier("recovery-reminder")
    }
}

/// 恢复密码存成文件：有名字的 .txt（带账号和时间，见 `RecoveryKeyFile`），不是系统默认的“text.txt”。
/// 临时文件写在 tmp 里，存好、离开页面、App 启动或退出时删掉。
struct RecoveryKeyExport: Transferable {
    let fileName: String
    let contents: String

    private static var folder: URL {
        FileManager.default.temporaryDirectory.appending(path: "RecoveryKeyExport", directoryHint: .isDirectory)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .utf8PlainText) { export in
            // 每次导出一个单独的文件夹：两个窗口同时导出不会互相删掉。
            let directory = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appending(path: export.fileName)
            #if os(iOS)
            try Data(export.contents.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try Data(export.contents.utf8).write(to: url, options: .atomic)
            #endif
            return SentTransferredFile(url)
        }
    }

    /// 存好、离开页面、App 启动和退出时都清：App 半路被杀掉，下次启动也会删掉。
    static func cleanUp() {
        try? FileManager.default.removeItem(at: folder)
    }
}
