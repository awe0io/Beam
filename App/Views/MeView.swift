import BeamCore
import SwiftUI
#if os(iOS)
// 官方预编译的 Matrix SDK 只有 iOS 版本，只有 iOS 目标链接 BeamMatrix。
import BeamMatrix
#endif

/// 自动下载别人发来的文件的时机。
enum AutoDownload: String, CaseIterable, Identifiable {
    case wifi, always, never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wifi: "仅无线局域网"
        case .always: "总是"
        case .never: "从不"
        }
    }
}

/// “我”：顶部状态卡片（聊天记录备份），下面是分组列表。
struct MeView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("autoDownload") private var autoDownload: AutoDownload = .wifi

    var body: some View {
        Form {
            Section {
                backupCard
            }

            Section {
                if let session = app.session {
                    LabeledContent("账号", value: session.userID.description)
                        .textSelection(.enabled)
                }
            }

            Section {
                NavigationLink(value: MeRoute.devices) {
                    Text("已登录的设备")
                }
                NavigationLink(value: MeRoute.recoveryKey) {
                    Text("聊天恢复密码")
                }
            }

            Section("存储与自动下载") {
                // 单选用系统菜单，改了就生效（硬规则 1、10）。
                Picker("自动下载文件", selection: $autoDownload) {
                    ForEach(AutoDownload.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
            }

            Section {
                NavigationLink(value: MeRoute.advanced) {
                    Text("高级")
                }
            }

            Section {
                // 先让服务器作废这台设备的令牌，再清钥匙串；等服务器时就地转圈。
                Button(role: .destructive) {
                    Task { await app.signOut() }
                } label: {
                    HStack {
                        Text("退出登录")
                        Spacer()
                        if app.isSigningOut {
                            ProgressView()
                        }
                    }
                }
                .disabled(app.isSigningOut)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("我")
        .beamLargeTitle()
        .navigationDestination(for: MeRoute.self) { route in
            switch route {
            case .devices:
                MePlaceholderPage(
                    title: "已登录的设备",
                    systemImage: "laptopcomputer.and.iphone",
                    message: "登录了这个账号的手机和电脑会列在这里，可以确认是本人设备，或让丢失的设备退出。"
                )
            case .recoveryKey:
                MePlaceholderPage(
                    title: "聊天恢复密码",
                    systemImage: "key",
                    message: "换手机或重装后，用它找回以前的聊天记录。登录后会引导你保存。"
                )
            case .advanced:
                AdvancedView()
            }
        }
    }

    @ViewBuilder private var backupCard: some View {
        switch app.keyBackup {
        case .enabled:
            StatusCard(tone: .success, title: "聊天记录已备份", detail: "换手机或重装后，用聊天恢复密码就能找回。")
        case .disabled:
            StatusCard(tone: .danger, title: "聊天记录未备份", detail: "换手机或重装后会看不到以前的消息，去设置聊天恢复密码。")
        case .unknown:
            StatusCard(tone: .neutral, title: "聊天记录备份还没接入", detail: "账号已经登录到服务器，聊天、备份和传文件下个版本接入。")
        }
    }
}

enum MeRoute: Hashable {
    case devices, recoveryKey, advanced
}

private struct MePlaceholderPage: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        EmptyState(title: title, systemImage: systemImage, message: message)
            .background(Color.beamBackground)
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .hidesTabBarWithTransition()
    }
}

/// 服务器地址、版本这类懂的人才看的东西。
private struct AdvancedView: View {
    @Environment(AppModel.self) private var app

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version)（\(build)）"
    }

    var body: some View {
        Form {
            Section {
                if let session = app.session {
                    LabeledContent("服务器", value: session.homeserver.absoluteString)
                        .textSelection(.enabled)
                }
                LabeledContent("版本", value: appVersion)
                    .monospacedDigit()
                #if os(iOS)
                LabeledContent("Matrix SDK", value: String(MatrixSDKInfo.gitSHA.prefix(7)))
                    .monospaced()
                #endif
            }
        }
        .formStyle(.grouped)
        .navigationTitle("高级")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .hidesTabBarWithTransition()
    }
}
