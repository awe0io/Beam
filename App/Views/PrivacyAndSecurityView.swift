import BeamCore
import SwiftUI

/// “隐私和安全”页（分组参考 Telegram 隐私和安全页，行和“我”首页一个样：单色线稿图标）：
/// 集中管理已屏蔽的用户、面容 ID 锁、通行密钥、登录密码、邮箱登录和 Apple 登录。
struct PrivacyAndSecurityView: View {
    var highlightAppLock = false

    @Environment(AppModel.self) private var app
    #if os(iOS)
    @AppStorage(CallCenter.relayOnlyKey) private var relaysCalls = false
    #endif
    @State private var blockedCount: Int?
    @State private var appLockProblem: String?
    @State private var highlightedRow: String?
    @State private var isExplainingStoreEncryption = false
    @State private var isSigningOut = false

    private var showsApple: Bool { AppleSignIn.isSupported && app.appleLinked != nil }

    var body: some View {
        MePage(String(localized: "隐私和安全")) {
            securityGroup
            #if os(iOS)
            callsGroup
            #endif
            if app.boundEmail != nil || showsApple {
                signInMethodsGroup
            }
        }
        .onAppear { Task { await refresh() } }
        .task(id: highlightAppLock) {
            guard highlightAppLock else { return }
            highlightedRow = "appLock"
            try? await Task.sleep(for: .seconds(1.2))
            if highlightedRow == "appLock" { highlightedRow = nil }
        }
        .topNotice(String(localized: "没打开"), message: $appLockProblem)
    }

    private var securityGroup: some View {
        MeGroup {
            NavigationLink(value: MeRoute.blockedUsers) {
                MeRow {
                    SettingsRowLabel(String(localized: "已屏蔽的用户"), systemImage: "nosign")
                } trailing: {
                    if let blockedCount {
                        Text(blockedCount == 0 ? String(localized: "无") : "\(blockedCount)")
                            .foregroundStyle(.beamSecondary)
                            .monospacedDigit()
                    }
                    MeChevron()
                }
            }
            .buttonStyle(MeRowButtonStyle())
            .accessibilityIdentifier("privacy-blocked-users")

            MeDivider()

            MeRow {
                SettingsRowLabel(AppLock.method.lockTitle, systemImage: AppLock.method.systemImage)
            } trailing: {
                AppLockToggle(problem: $appLockProblem)
            }
            .searchHighlight("appLock", highlightedRow)
            .accessibilityIdentifier("privacy-app-lock")

            #if os(macOS)
            if AppLock.shared.isEnabled {
                MeDivider()
                MeMenuRow(
                    title: String(localized: "自动锁定"), systemImage: "timer", value: AppLock.shared.macTimeout.title(),
                    selection: Binding(get: { AppLock.shared.macTimeout }, set: { AppLock.shared.macTimeout = $0 })
                ) {
                    ForEach(MacLockTimeout.allCases) { option in
                        Text(option.title()).tag(option)
                    }
                }
                .accessibilityIdentifier("me-mac-lock-timeout")
            }
            #endif

            MeDivider()

            NavigationLink(value: MeRoute.recoveryKey) {
                MeRow {
                    SettingsRowLabel(String(localized: "通行密钥"), systemImage: "key")
                } trailing: {
                    passkeyStatus
                    MeChevron()
                }
            }
            .buttonStyle(MeRowButtonStyle())
            .accessibilityIdentifier("privacy-passkey")

            MeDivider()

            NavigationLink(value: MeRoute.password) {
                MeRow {
                    SettingsRowLabel(String(localized: "登录密码"), systemImage: "lock.rotation")
                } trailing: {
                    MeChevron()
                }
            }
            .buttonStyle(MeRowButtonStyle())
            .accessibilityIdentifier("me-change-password")

            if app.storeUnencrypted {
                MeDivider()
                Button { isExplainingStoreEncryption = true } label: {
                    MeRow {
                        SettingsRowLabel(String(localized: "本机数据加密"), systemImage: "lock.slash")
                    } trailing: {
                        if isSigningOut {
                            WaitingDots().foregroundStyle(.beamSecondary)
                        } else {
                            Text("未加密").foregroundStyle(Color.accentColor)
                        }
                        MeChevron()
                    }
                }
                .buttonStyle(MeRowButtonStyle())
                .disabled(isSigningOut || app.isSigningOut || app.isChangingRecovery)
                .confirmationDialog("重新登录来加密本机数据？", isPresented: $isExplainingStoreEncryption, titleVisibility: .visible) {
                    Button("退出并重新登录") { isSigningOut = true }
                } message: {
                    Text("这台设备上的聊天数据是旧版本建的，存在本机时没有加密。退出后重新登录一次就会加密；以前的消息用通行密钥恢复。")
                }
                .signOut($isSigningOut)
                .accessibilityIdentifier("me-store-encryption")
            }
        }
    }

    #if os(iOS)
    private var callsGroup: some View {
        MeSection {
            MeRow {
                SettingsRowLabel(String(localized: "通话经服务器转发"), systemImage: "phone.connection")
            } trailing: {
                Toggle("通话经服务器转发", isOn: $relaysCalls).labelsHidden()
            }
            .accessibilityIdentifier("privacy-relay-calls")
        } footer: {
            Text("平时两台手机直接连，对方能看到你的 IP 地址。打开后都从 Beam 的服务器转，对方看不到，延迟会高一点。通话内容始终端到端加密。")
        }
    }
    #endif

    private var signInMethodsGroup: some View {
        MeSection {
            if let email = app.boundEmail {
                NavigationLink(value: MeRoute.email) {
                    MeRow {
                        SettingsRowLabel(String(localized: "邮箱登录"), systemImage: "envelope")
                    } trailing: {
                        if let address = email.address {
                            Text(address)
                                .foregroundStyle(.beamSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("未绑定").foregroundStyle(StatusTone.progress.color)
                        }
                        MeChevron()
                    }
                }
                .buttonStyle(MeRowButtonStyle())
                .accessibilityIdentifier("me-email")
            }

            if app.boundEmail != nil, showsApple {
                MeDivider()
            }

            if showsApple {
                NavigationLink(value: MeRoute.apple) {
                    MeRow {
                        SettingsRowLabel(String(localized: "Apple 登录"), systemImage: "apple.logo")
                    } trailing: {
                        if app.appleLinked == true {
                            Text("已关联").foregroundStyle(StatusTone.success.color)
                        } else {
                            Text("未关联").foregroundStyle(.beamSecondary)
                        }
                        MeChevron()
                    }
                }
                .buttonStyle(MeRowButtonStyle())
                .accessibilityIdentifier("me-apple")
            }
        } footer: {
            Text("登录和找回密码使用以上方式，其他用户看不到。")
        }
    }

    @ViewBuilder private var passkeyStatus: some View {
        if app.unsavedRecoveryKey != nil {
            Text("待保存").foregroundStyle(Color.beamDanger)
        } else {
            switch app.recovery {
            case .disabled:
                Text("未开启").foregroundStyle(StatusTone.progress.color)
            case .needsRecoveryKey:
                Text("待恢复").foregroundStyle(StatusTone.progress.color)
            case .enabled:
                if PasskeyService.isSupported {
                    switch app.passkeyState {
                    case .available:
                        Text("已开启").foregroundStyle(StatusTone.success.color)
                    case .none:
                        Text("未开启").foregroundStyle(StatusTone.progress.color)
                    case .outdated:
                        Text("已过期").foregroundStyle(Color.beamDanger)
                    case .newerVersion:
                        Text("版本较新").foregroundStyle(StatusTone.progress.color)
                    case .checking, .unreachable, .unsupported:
                        EmptyView()
                    }
                } else {
                    Text("由 iPhone 管理").foregroundStyle(.beamSecondary)
                }
            case .unknown:
                EmptyView()
            }
        }
    }

    private func refresh() async {
        // 问不到就不写人数，不写成“无”。
        if let users = try? await app.chat?.blockedUsers() { blockedCount = users.count }
        await app.refreshPasskeyStatus()
    }
}
