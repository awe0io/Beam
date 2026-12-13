import BeamCore
import SwiftUI
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#else
import AppKit
#endif

/// 聊天恢复密码（Matrix 的恢复密钥 + 服务器上的密钥备份）：
/// - 没开：说明一句，整行按钮“开启”，开好后把恢复密码给用户看一次，让他拷贝或存起来。
/// - 开了：绿色状态，可以换一个新的（旧的作废）。
/// - 这个账号开过、但这台设备还没拿到钥匙：让用户输入那时保存的恢复密码，找回以前的消息。
///
/// 只给系统生成的恢复密码（不让自设口令：弱口令容易被猜，也容易和登录密码搞混）。
/// “我 → 聊天恢复密码”推入它；聊天页顶部的提醒用 Sheet 打开它。
struct RecoveryKeyView: View {
    @Environment(AppModel.self) private var app
    @State private var isWorking = false
    @State private var error: String?
    @State private var input = ""
    @State private var isConfirmingReset = false
    @State private var copied = false

    var body: some View {
        Form {
            if let key = app.unsavedRecoveryKey {
                reveal(key)
            } else {
                switch app.recovery {
                case .unknown: checking
                case .disabled: disabled
                case .enabled: enabled
                case .needsRecoveryKey: needsKey
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("聊天恢复密码")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog("换一个新的恢复密码？", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("换新的", role: .destructive) { run { try await $0.resetRecoveryKey() } }
        } message: {
            Text("旧的恢复密码会作废。以前的消息还在，用新的恢复密码就能找回。")
        }
        .onChange(of: app.recovery) { error = nil }
    }

    /// 自己在做，或者注册后的自动设置正在开（这时点按钮会撞上）。
    private var isBusy: Bool { isWorking || app.isChangingRecovery }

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
            StatusCard(tone: .danger, title: "还没开启", detail: "现在换手机、重装或退出登录后，以前的消息就看不到了。")
        }
        Section {
            actionRow("开启聊天恢复密码") { try await $0.enableRecovery() }
        } footer: {
            footer("开启后会给你一串恢复密码，只显示这一次，记得存好。")
        }
    }

    @ViewBuilder private var enabled: some View {
        Section {
            StatusCard(tone: .success, title: "已开启", detail: "换手机或重装后，输入聊天恢复密码就能找回以前的消息。")
        }
        Section {
            Button {
                isConfirmingReset = true
            } label: {
                rowLabel("换一个新的恢复密码")
            }
            .disabled(isBusy || app.chat == nil)
        } footer: {
            footer("弄丢了恢复密码时用：旧的作废，给你一个新的。")
        }
    }

    @ViewBuilder private var needsKey: some View {
        Section {
            StatusCard(
                tone: .progress,
                title: "输入恢复密码，找回以前的消息",
                detail: "这个账号开过聊天恢复密码。输入那时保存的一串字符（不是登录密码），这台设备就能看到以前的消息。"
            )
        }
        Section {
            TextField("恢复密码", text: $input, axis: .vertical)
                .font(.body.monospaced())
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .lineLimit(2...4)
                .onSubmit(recover)
                .onChange(of: input) { error = nil }
                .accessibilityIdentifier("recovery-key-input")
        }
        Section {
            Button(action: recover) {
                rowLabel("找回以前的消息")
            }
            .disabled(isWorking || app.chat == nil || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } footer: {
            footer(nil)
        }
    }

    @ViewBuilder private func reveal(_ key: String) -> some View {
        Section {
            StatusCard(tone: .success, title: "已开启", detail: "下面是你的聊天恢复密码，只显示这一次。")
        }
        Section {
            Text(key)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("恢复密码 \(key)")
            Button {
                copy(key)
            } label: {
                Label(copied ? "已拷贝" : "拷贝", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            ShareLink(item: key) {
                Label("存储或打印", systemImage: "square.and.arrow.up")
            }
        } header: {
            Text("你的聊天恢复密码")
        } footer: {
            Text("存到安全的地方，比如“密码”App 的备注里，或者打印出来。Beam 和服务器都不保存它；弄丢了只能换一个新的。")
        }
        Section {
            Button {
                app.recoveryKeySaved()
            } label: {
                rowLabel("我已经存好了")
            }
        }
    }

    // MARK: 小零件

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
            Text(error).foregroundStyle(.red)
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
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func recover() {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chat = app.chat, !isWorking, !key.isEmpty else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await chat.recover(with: key)
                input = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// 只拷到本机剪贴板，两分钟后自动清掉（不经通用剪贴板同步到别的设备）。
    private func copy(_ key: String) {
        #if os(iOS)
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: key]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
        )
        #else
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(key, forType: .string)
        // Mac 的剪贴板没有过期时间：两分钟后还是这串恢复密码就清掉（用户又拷了别的就不动）。
        let change = pasteboard.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            if pasteboard.changeCount == change { pasteboard.clearContents() }
        }
        #endif
        copied = true
    }
}

/// 聊天页顶部的提醒：没开恢复密码、或这台设备还没输入时出现，点了打开 `RecoveryKeyView`。
struct RecoveryReminder: View {
    let status: RecoveryStatus
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(status == .needsRecoveryKey ? "输入恢复密码，找回以前的消息" : "聊天记录还没备份")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(status == .needsRecoveryKey ? Color.accentColor : Color.red)
                    Text(status == .needsRecoveryKey
                         ? "这个账号开过聊天恢复密码，这台设备还没输入。"
                         : "开启聊天恢复密码，换手机或重装也能找回以前的消息。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowBackground((status == .needsRecoveryKey ? Color.accentColor : Color.red).opacity(0.12))
        .accessibilityIdentifier("recovery-reminder")
    }
}
