import BeamCore
import SwiftUI

/// 通行密钥管理页（取代 48 位恢复密码展示，docs/PASSKEY_AND_PRIVACY.md）：
/// - 底层仍由 Matrix 4S 密钥加密聊天备份，但界面全程不展示、不拷贝、不导出 48 位恢复密码；
/// - 全部由系统通行密钥（WebAuthn PRF，随 iCloud 钥匙串同步）作为载体加密封存和恢复；
/// - Mac / Windows 通过已恢复的 iPhone 扫一扫或设备验证同步密钥（未来签名的 Mac 也可直接用通行密钥）。
struct RecoveryKeyView: View {
    @Environment(AppModel.self) private var app
    /// 嵌在“验证这台设备”里时用那边的标题，不让标题跳。
    var title = String(localized: "通行密钥")
    /// 嵌在 `VerifyDeviceSheet` 里时直接触发外层的设备验证流程，不再套一层 Sheet。
    var onStartDeviceVerification: (() -> Void)? = nil
    /// 刚恢复成功：停留一会儿显示绿勾（见 `RecoveryKeyEntry`）。
    @State private var justRecovered = false
    @State private var isWorking = false
    @State private var isRemovingPasskeys = false
    @State private var isConfirmingBindExisting = false
    @State private var isConfirmingReset = false
    @State private var isConfirmingRemovePasskeys = false
    @State private var isShowingAddPasskeySheet = false
    @State private var error: String?
    @State private var successMessage: String?
    @State private var successes = 0

    var body: some View {
        Group {
            if app.unsavedRecoveryKey == nil, app.recovery == .needsRecoveryKey || justRecovered {
                RecoveryKeyEntry(succeeded: $justRecovered, onStartDeviceVerification: onStartDeviceVerification)
            } else {
                // 底栏由“我”页那边藏；这一页也会放在弹出的面板里。
                MePage(title, hidesTabBar: false) {
                    if app.unsavedRecoveryKey != nil {
                        pendingPasskeySave
                    } else {
                        switch app.recovery {
                        case .unknown: checking
                        case .disabled: disabled
                        case .enabled: enabled
                        case .needsRecoveryKey: EmptyView()
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if canAddPasskey {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isShowingAddPasskeySheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(isBusy || isRemovingPasskeys || app.chat == nil)
                    .accessibilityLabel("再添一把通行密钥")
                    .accessibilityIdentifier("passkey-add")
                }
            }
        }
        .sheet(isPresented: $isShowingAddPasskeySheet) {
            if case .available(let records) = app.passkeyState {
                AddPasskeySheet(existingRecords: records) {
                    successMessage = String(localized: "已添加新通行密钥，换设备时可以用任意一把恢复聊天记录。")
                    successes += 1
                    Task { await app.refreshPasskeyStatus() }
                }
            }
        }
        .topNotice(String(localized: "通行密钥"), message: $error, tone: .danger)
        .topNotice(String(localized: "已保存通行密钥"), message: $successMessage, tone: .success)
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
            await app.refreshPasskeyStatus()
        }
        .sensoryFeedback(.success, trigger: successes)
    }

    private var isBusy: Bool { isWorking || app.isChangingRecovery }

    private var canAddPasskey: Bool {
        guard PasskeyService.isSupported, app.unsavedRecoveryKey == nil, app.recovery == .enabled,
              case .available(let records) = app.passkeyState
        else { return false }
        return records.count < PasskeyRecovery.maxRecords
    }

    private var shouldLoadPasskeyStatus: Bool {
        PasskeyService.isSupported && app.recovery == .enabled && app.unsavedRecoveryKey == nil
    }

    // MARK: 各个状态

    private var checking: some View {
        MeSection {
            waitingRow(String(localized: "正在和服务器核对…"))
        } footer: {
            Text("开启通行密钥后，换手机或重装时验证面容即可恢复端到端加密聊天记录。")
        }
    }

    /// 4S 密钥刚生成好、正等通行密钥封存（明文仅留在内存，绝不展示给用户）。
    @ViewBuilder private var pendingPasskeySave: some View {
        if PasskeyService.isSupported {
            MeSection {
                MeStatusRow(title: String(localized: "状态"), value: String(localized: "待保存"), tone: .danger)
            } footer: {
                Text("存好以后，换手机、重装或登录新设备，看一下面容就能找回以前的消息。记得开着 iCloud 钥匙串，通行密钥靠它同步。")
            }
            MeSection {
                MeActionRow(title: String(localized: "保存通行密钥"), isWorking: isBusy, action: savePendingPasskey)
                    .disabled(isBusy || app.chat == nil)
                    .accessibilityIdentifier("passkey-save-pending")
            }
        } else {
            MeSection {
                MeStatusRow(title: String(localized: "状态"), value: String(localized: "暂不支持"), tone: .progress)
            } footer: {
                Text("当前版本无法调用通行密钥。请在正式版 iPhone 上开启通行密钥，再用“扫一扫”同步到这台设备。")
            }
            MeSection {
                MeActionRow(title: String(localized: "知道了")) { app.recoveryKeySaved() }
            }
        }
    }

    @ViewBuilder private var disabled: some View {
        MeSection {
            MeStatusRow(title: String(localized: "状态"), value: String(localized: "未开启"), tone: .progress)
        } footer: {
            Text("开启前，换手机、重装或退出登录后，以前的消息将无法恢复。")
        }
        if PasskeyService.isSupported {
            MeSection {
                MeActionRow(title: String(localized: "开启通行密钥"), isWorking: isBusy, action: enablePasskey)
                    .disabled(isBusy || app.chat == nil)
                    .accessibilityIdentifier("passkey-enable")
            } footer: {
                Text("用面容 ID 创建一把随 iCloud 钥匙串同步的通行密钥，保护你的端到端加密聊天记录。")
            }
        } else {
            MeSection {
                MeRow {
                    Text("当前设备不支持创建通行密钥。请在正式版 iPhone 上开启通行密钥，之后用手机“扫一扫”即可同步历史聊天记录。")
                        .font(.subheadline)
                        .foregroundStyle(.beamSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } trailing: { EmptyView() }
            }
        }
    }

    @ViewBuilder private var enabled: some View {
        if PasskeyService.isSupported {
            passkeyManagedSections
        } else {
            MeSection {
                MeStatusRow(title: String(localized: "状态"), value: String(localized: "由 iPhone 管理"))
            } footer: {
                Text("当前设备暂不支持直接管理通行密钥。请在正式版 iPhone 的“隐私和安全 → 通行密钥”里管理；换到新电脑时，用已恢复的 iPhone 扫一扫或确认设备验证即可同步历史消息。")
            }
        }
    }

    @ViewBuilder private var passkeyManagedSections: some View {
        MeSection {
            switch app.passkeyState {
            case .checking:
                waitingRow(String(localized: "正在检查通行密钥…"))
            case .available(let records):
                MeStatusRow(
                    title: String(localized: "状态"),
                    value: records.count == 1 ? String(localized: "已开启") : String(localized: "已保存 \(records.count) 把"),
                    tone: .success
                )
            case .none:
                MeStatusRow(title: String(localized: "状态"), value: String(localized: "未保存通行密钥"), tone: .progress)
            case .outdated:
                MeStatusRow(title: String(localized: "状态"), value: String(localized: "通行密钥已过期"), tone: .danger)
            case .newerVersion:
                MeStatusRow(title: String(localized: "状态"), value: String(localized: "版本较新"), tone: .progress)
            case .unreachable:
                MeStatusRow(title: String(localized: "状态"), value: String(localized: "暂时查不到"), tone: .progress)
            case .unsupported:
                MeStatusRow(title: String(localized: "状态"), value: String(localized: "由 iPhone 管理"))
            }
        } footer: {
            Text(statusFooter)
        }

        switch app.passkeyState {
        case .available:
            MeSection {
                MeActionRow(title: String(localized: "重置通行密钥"), isWorking: isBusy) { isConfirmingReset = true }
                    .disabled(isBusy || isRemovingPasskeys || app.chat == nil)
                    .confirmationDialog("重置通行密钥？", isPresented: $isConfirmingReset, titleVisibility: .visible) {
                        Button("重置并重新保存", role: .destructive, action: resetPasskey)
                    } message: {
                        Text("旧的通行密钥将失效，并为你创建一把新的通行密钥。当前设备上的历史聊天记录会保留并继续备份。")
                    }
                MeDivider(inset: 20)
                MeActionRow(title: String(localized: "移除已保存的通行密钥"), isDestructive: true, isWorking: isRemovingPasskeys) {
                    isConfirmingRemovePasskeys = true
                }
                .disabled(isBusy || isRemovingPasskeys)
                .confirmationDialog("移除已保存的通行密钥？", isPresented: $isConfirmingRemovePasskeys, titleVisibility: .visible) {
                    Button("移除", role: .destructive, action: removePasskeys)
                } message: {
                    Text("这会清除服务器上已保存的通行密钥。移除后，换设备时只能靠其他已登录设备验证，如果所有设备都退出将无法找回历史聊天记录。")
                }
            } footer: {
                Text("点右上角“＋”最多可保存 \(PasskeyRecovery.maxRecords) 把通行密钥（例如同时存到其他密码管理器作为备用）。Mac 和 Windows 端用已恢复的手机“扫一扫”即可同步历史聊天记录。")
            }
        case .none, .outdated:
            MeSection {
                MeActionRow(title: String(localized: "开启通行密钥"), isWorking: isBusy) { isConfirmingBindExisting = true }
                    .disabled(isBusy || isRemovingPasskeys || app.chat == nil)
                    .accessibilityIdentifier("passkey-enable-missing")
                    .confirmationDialog("开启通行密钥？", isPresented: $isConfirmingBindExisting, titleVisibility: .visible) {
                        Button("开启", role: .destructive, action: enablePasskey)
                    } message: {
                        Text("会换一把新的备份钥匙。以前在别的 App 里存过的恢复密码就不能用了，已有的聊天备份还在。")
                    }
            } footer: {
                Text("现在没有能用的通行密钥，换设备后看不到以前的消息。开启后会存一把新的，已有的聊天备份还在。")
            }
        case .unreachable:
            MeSection {
                MeActionRow(title: String(localized: "重试")) {
                    Task { await app.refreshPasskeyStatus() }
                }
            }
        case .checking, .newerVersion, .unsupported:
            EmptyView()
        }
    }

    private var statusFooter: LocalizedStringKey {
        switch app.passkeyState {
        case .available:
            "换手机或重装后，用通行密钥即可恢复全部端到端加密聊天记录。"
        case .none:
            "聊天已经在加密备份，只是还没存通行密钥。"
        case .outdated:
            "备份换过钥匙，旧的通行密钥不能用了，请重新存一把。"
        case .newerVersion:
            "服务器上的通行密钥记录来自更新版本的 Beam，请更新 App 后再查看。"
        case .unreachable:
            "暂时连不上服务器，请稍后再试。"
        case .checking, .unsupported:
            "通行密钥只在你自己的设备上用，服务器看不到聊天内容。"
        }
    }

    private func waitingRow(_ text: String) -> some View {
        MeRow {
            HStack(spacing: 10) {
                WaitingDots()
                Text(text)
            }
            .foregroundStyle(.beamSecondary)
        } trailing: { EmptyView() }
    }

    // MARK: 操作

    private func enablePasskey() {
        guard !isBusy, app.chat != nil else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.enablePasskeyProtection()
                successMessage = String(localized: "已开启通行密钥，换设备时可直接恢复聊天记录。")
                successes += 1
            } catch PasskeyServiceError.cancelled {
                // 用户取消系统弹窗：静默留在当前页（内存里的 4S 密钥保留，可继续点保存）。
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func savePendingPasskey() {
        guard !isBusy, app.chat != nil else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.saveUnsavedWithPasskey()
                successMessage = String(localized: "已开启通行密钥，换设备时可直接恢复聊天记录。")
                successes += 1
            } catch PasskeyServiceError.cancelled {
                // 静默留在当前页，方便重试。
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func resetPasskey() {
        guard !isBusy, app.chat != nil else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.resetPasskeyProtection()
                successMessage = String(localized: "已重置并保存新的通行密钥。")
                successes += 1
            } catch PasskeyServiceError.cancelled {
                // 4S 密钥已轮换但未保存通行密钥：留在待保存页让用户点“保存通行密钥”。
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func removePasskeys() {
        guard !isRemovingPasskeys else { return }
        isRemovingPasskeys = true
        error = nil
        Task {
            defer { isRemovingPasskeys = false }
            do {
                try await app.removePasskeyRecoveryRecords()
            } catch {
                self.error = error.userMessage
            }
        }
    }
}

/// 再添一把通行密钥（两步独立手势，避免连续弹出两个系统通行密钥窗冲突，全程不展示 48 位明文）：
/// 1. 验证现有通行密钥（在内存中解出备份密钥）；
/// 2. 创建新通行密钥并封存写回。
private struct AddPasskeySheet: View {
    let existingRecords: [PasskeyRecoveryRecord]
    let onSaved: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var unlocked: UnlockedPasskeyRecovery?
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView(.vertical) {
                VStack(spacing: 16) {
                    stepCard
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.beamDanger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(16)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .background(Color.beamBackground)
            .navigationTitle("再添一把通行密钥")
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
            .safeAreaInset(edge: .bottom) {
                actionButton
            }
        }
        .interactiveDismissDisabled(isWorking)
        .onDisappear { unlocked = nil }
        #if os(iOS)
        .presentationDetents([.medium])
        #else
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }

    private var stepCard: some View {
        VStack(spacing: 10) {
            Image(systemName: unlocked == nil ? "person.badge.key.fill" : "checkmark.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(unlocked == nil ? Color.accentColor : StatusTone.success.color)
                .accessibilityHidden(true)
            Text(unlocked == nil ? String(localized: "第一步：验证现有通行密钥") : String(localized: "第二步：创建新通行密钥"))
                .font(.title3.weight(.semibold))
            Text(unlocked == nil
                 ? String(localized: "先用已保存的通行密钥验证身份，再添加新的一把。")
                 : String(localized: "已验证通过。现在可以存到另一个密码管理器或硬件钥匙作为备用。"))
                .font(.subheadline)
                .foregroundStyle(.beamSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(Color.beamSurface, in: .beamCard)
    }

    private var actionButton: some View {
        Button {
            if unlocked == nil { unlock() } else { createNew() }
        } label: {
            OnboardingButtonLabel(
                title: unlocked == nil ? String(localized: "开始验证") : String(localized: "开始创建"),
                isWorking: isWorking
            )
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .disabled(isWorking || app.chat == nil)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }

    private func unlock() {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                unlocked = try await app.unlockForAddingPasskey(records: existingRecords)
            } catch PasskeyServiceError.cancelled {
                // 静默留在第一步。
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func createNew() {
        guard !isWorking, let unlocked else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.saveAdditionalPasskey(unlocked)
                self.unlocked = nil
                onSaved()
                dismiss()
            } catch PasskeyServiceError.cancelled {
                // 静默留在第二步。
            } catch {
                self.error = error.userMessage
            }
        }
    }
}

/// 聊天页顶部的提醒：没开启通行密钥、待保存、或需要恢复时出现，点了打开 `RecoveryKeyView`。
struct RecoveryReminder: View {
    let status: RecoveryStatus
    /// 4S 密钥已建好、但还没完成通行密钥封存。
    var unsaved = false
    /// 账号开了 4S，但服务器上没有匹配的通行密钥记录。
    var missingPasskey = false
    var iconSize: CGFloat = 44
    let action: () -> Void

    var body: some View {
        DisclosureButtonRow(action: action) {
            if unsaved {
                IconRow(systemImage: "key.fill", tint: Color.beamDanger, title: String(localized: "保存通行密钥"), subtitle: String(localized: "还没保存，换设备会丢聊天记录"), iconSize: iconSize)
            } else if status == .needsRecoveryKey {
                IconRow(systemImage: "key.fill", title: String(localized: "恢复聊天记录"), subtitle: PasskeyService.isSupported ? String(localized: "用通行密钥恢复以前的消息") : String(localized: "用已登录的手机确认即可同步"), iconSize: iconSize)
            } else if missingPasskey {
                IconRow(systemImage: "key.fill", title: String(localized: "开启通行密钥"), subtitle: String(localized: "尚未绑定通行密钥，换设备会丢聊天记录"), iconSize: iconSize)
            } else {
                IconRow(systemImage: "key.fill", title: String(localized: "开启通行密钥"), subtitle: String(localized: "聊天记录还没备份，换设备会丢"), iconSize: iconSize)
            }
        }
        .accessibilityIdentifier("recovery-reminder")
    }
}
