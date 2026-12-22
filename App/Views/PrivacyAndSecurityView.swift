import BeamCore
import SwiftUI

/// “隐私和安全”页（参考 Telegram 隐私和安全页结构与 docs/DESIGN.md 彩色图标块规范）：
/// 集中管理已屏蔽的用户、面容 ID 锁、通行密钥、登录密码、邮箱登录和 Apple 登录。
struct PrivacyAndSecurityView: View {
    var highlightAppLock = false
    let onExplainStoreEncryption: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blockedCount: Int?
    @State private var appLockProblem: String?
    @State private var isHighlightingAppLock = false

    private var showsApple: Bool { AppleSignIn.isSupported && app.appleLinked != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                securityGroup
                if app.boundEmail != nil || showsApple {
                    signInMethodsGroup
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 32)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color.beamBackground)
        .navigationTitle("隐私和安全")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .hidesTabBarWithTransition()
        .onAppear { Task { await refresh() } }
        .task(id: highlightAppLock) {
            guard highlightAppLock else { return }
            withAnimation(Motion.snappy(reduceMotion)) { isHighlightingAppLock = true }
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation(Motion.gentle(reduceMotion)) { isHighlightingAppLock = false }
        }
        .topNotice(String(localized: "没打开"), message: $appLockProblem)
    }

    private var securityGroup: some View {
        MeGroup {
            NavigationLink(value: MeRoute.blockedUsers) {
                MeRow {
                    ColoredIconRowLabel(String(localized: "已屏蔽的用户"), systemImage: "nosign", background: Color.beamDanger)
                } trailing: {
                    if let blockedCount {
                        Text(blockedCount == 0 ? String(localized: "无") : "\(blockedCount)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    MeChevron()
                }
            }
            .buttonStyle(MeRowButtonStyle())
            .accessibilityIdentifier("privacy-blocked-users")

            MeDivider()

            MeRow {
                ColoredIconRowLabel(AppLock.method.lockTitle, systemImage: AppLock.method.systemImage, background: .green)
            } trailing: {
                AppLockToggle(problem: $appLockProblem)
            }
            .background(isHighlightingAppLock ? Color.beamAccentSoft : .clear)
            .accessibilityIdentifier("privacy-app-lock")

            #if os(macOS)
            if AppLock.shared.isEnabled {
                MeDivider()
                MeRow {
                    ColoredIconRowLabel(String(localized: "自动锁定"), systemImage: "timer", background: .teal)
                } trailing: {
                    Picker("自动锁定", selection: Binding(
                        get: { AppLock.shared.macTimeout },
                        set: { AppLock.shared.macTimeout = $0 }
                    )) {
                        ForEach(MacLockTimeout.allCases) { option in
                            Text(option.title()).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("me-mac-lock-timeout")
                }
            }
            #endif

            MeDivider()

            NavigationLink(value: MeRoute.recoveryKey) {
                MeRow {
                    ColoredIconRowLabel(String(localized: "通行密钥"), systemImage: "key.fill", background: .indigo)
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
                    ColoredIconRowLabel(String(localized: "登录密码"), systemImage: "lock.fill", background: .orange)
                } trailing: {
                    MeChevron()
                }
            }
            .buttonStyle(MeRowButtonStyle())
            .accessibilityIdentifier("me-change-password")

            if app.storeUnencrypted {
                MeDivider()
                Button(action: onExplainStoreEncryption) {
                    MeRow {
                        ColoredIconRowLabel(String(localized: "本机数据加密"), systemImage: "lock.slash.fill", background: .gray)
                    } trailing: {
                        Text("未加密").foregroundStyle(Color.accentColor)
                        MeChevron()
                    }
                }
                .buttonStyle(MeRowButtonStyle())
                .accessibilityIdentifier("me-store-encryption")
            }
        }
    }

    private var signInMethodsGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            MeGroup {
                if let email = app.boundEmail {
                    NavigationLink(value: MeRoute.email) {
                        MeRow {
                            ColoredIconRowLabel(String(localized: "邮箱登录"), systemImage: "at", background: .blue)
                        } trailing: {
                            if let address = email.address {
                                Text(address)
                                    .foregroundStyle(.secondary)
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
                            ColoredIconRowLabel(String(localized: "Apple 登录"), systemImage: "apple.logo", background: Color(white: 0.35))
                        } trailing: {
                            if app.appleLinked == true {
                                Text("已关联").foregroundStyle(StatusTone.success.color)
                            } else {
                                Text("未关联").foregroundStyle(.secondary)
                            }
                            MeChevron()
                        }
                    }
                    .buttonStyle(MeRowButtonStyle())
                    .accessibilityIdentifier("me-apple")
                }
            }

            Text("登录和找回密码使用以上方式，其他用户看不到。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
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
                    Text("由 iPhone 管理").foregroundStyle(.secondary)
                }
            case .unknown:
                EmptyView()
            }
        }
    }

    private func refresh() async {
        if let chat = app.chat {
            blockedCount = await chat.blockedUsers().count
        }
        await app.refreshPasskeyStatus()
    }
}
