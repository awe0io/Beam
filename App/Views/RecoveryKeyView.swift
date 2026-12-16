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
/// - 没开：说明一句，整行按钮“开启”，开好后把恢复密码给用户看一次，让他拷贝或存起来。
/// - 开了：绿色状态，可以换一个新的（旧的作废）。
/// - 这个账号开过、但这台设备还没拿到钥匙：让用户输入那时保存的恢复密码，找回以前的消息。
///
/// 只给系统生成的恢复密码（不让自设口令：弱口令容易被猜，也容易和登录密码搞混）。
/// “我 → 聊天恢复密码”推入它；聊天页顶部的提醒用 Sheet 打开它。
struct RecoveryKeyView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 嵌在“验证这台设备”里时用那边的标题，不让标题跳。
    var title = "聊天恢复密码"
    /// 刚找回来：输入页多停一会儿，让用户看到绿勾（见 `RecoveryKeyEntry`）。
    @State private var justRecovered = false
    @State private var isWorking = false
    @State private var error: String?
    @State private var isConfirmingReset = false
    @State private var copied = false
    /// 恢复密码展示页上核对过（点过）的组。
    @State private var checkedGroups: Set<Int> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if app.unsavedRecoveryKey == nil, app.recovery == .needsRecoveryKey || justRecovered {
                RecoveryKeyEntry(succeeded: $justRecovered)
            } else {
                Form {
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
            Text("旧的恢复密码会作废。以前的消息还在，用新的恢复密码就能找回。")
        }
        .onChange(of: app.recovery) { error = nil }
        .onChange(of: justRecovered) { _, done in
            guard done else { return }
            Task {
                try? await Task.sleep(for: .seconds(0.8))
                justRecovered = false
            }
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .onDisappear { RecoveryKeyExport.cleanUp() }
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
            StatusValueRow(title: "状态", value: "未开启", tone: .danger)
        } footer: {
            Text("现在换手机、重装或退出登录后，以前的消息就看不到了。")
        }
        Section {
            actionRow("开启聊天恢复密码") { try await $0.enableRecovery() }
        } footer: {
            footer("开启后会给你一串恢复密码，只显示这一次，记得存好。")
        }
    }

    @ViewBuilder private var enabled: some View {
        Section {
            StatusValueRow(title: "状态", value: "已开启", tone: .success)
        } footer: {
            Text("换手机或重装后，输入聊天恢复密码就能找回以前的消息。")
        }
        Section {
            Button {
                isConfirmingReset = true
            } label: {
                rowLabel("换一个新的恢复密码")
            }
            .disabled(isBusy || app.chat == nil)
        } footer: {
            footer("忘了恢复密码时用：旧的作废，给你一个新的。")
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
                    .accessibilityValue(checked ? "已核对" : "未核对")
                    .accessibilityHint(checked ? "取消核对标记" : "标为已核对")
                }
            }
            .padding(.vertical, 8)
            .animation(Motion.snappy(reduceMotion), value: checkedGroups)
            .sensoryFeedback(.selection, trigger: checkedGroups)
            .onChange(of: key) { checkedGroups = [] }
        } header: {
            Text("你的聊天恢复密码")
        } footer: {
            Text("抄写或核对时点一组打一个勾。只显示这一次。存到安全的地方，比如“密码”App 的备注里，或者打印出来。Beam 和服务器都不保存它。忘了的话，在还登录着的设备上换一个新的；设备都退出了又忘了它，以前的消息就找不回了。")
        }
        // 三个按钮一样高；放在同一个定宽容器里撑满，上面两个合起来和下面一个严格一样宽，大字号也不会截断。
        Section {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        copy(key)
                    } label: {
                        ButtonLabel(title: copied ? "已拷贝" : "拷贝", systemImage: copied ? "checkmark" : "doc.on.doc", width: nil)
                    }
                    ShareLink(item: export(key), preview: SharePreview("Beam 聊天恢复密码")) {
                        ButtonLabel(title: "存成文件", systemImage: "square.and.arrow.up", width: nil)
                    }
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                Button {
                    RecoveryKeyExport.cleanUp()
                    app.recoveryKeySaved()
                } label: {
                    ButtonLabel(title: "我已经存好了", width: nil)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
            }
            .frame(maxWidth: 300)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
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
                self.error = error.userMessage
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
        // Mac 的剪贴板没有过期时间：两分钟后、或者在那之前退出 App 时，还是这串恢复密码就清掉
        // （用户又拷了别的就不动）。
        let change = pasteboard.changeCount
        SecretClipboard.remember(change)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            // 只清自己这次拷的：两分钟内又拷了一次，由那次的定时去清，不提前清掉。
            SecretClipboard.clearIfUnchanged(expected: change)
        }
        #endif
        copied = true
        // 过一会儿变回“拷贝”，想再拷一次也看得出能点。
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// 聊天页顶部的提醒：没开恢复密码、或这台设备还没输入时出现，点了打开 `RecoveryKeyView`。
struct RecoveryReminder: View {
    let status: RecoveryStatus
    /// 给了恢复密码、用户点了“稍后”还没存。
    var unsaved = false
    let action: () -> Void

    var body: some View {
        DisclosureButtonRow(action: action) {
            if unsaved {
                IconRow(systemImage: "key.fill", tint: .red, title: "存好聊天恢复密码", subtitle: "还没存，换手机会丢聊天记录")
            } else if status == .needsRecoveryKey {
                IconRow(systemImage: "key.fill", title: "输入恢复密码", subtitle: "找回以前的消息")
            } else {
                IconRow(systemImage: "key.fill", tint: .red, title: "开启聊天恢复密码", subtitle: "聊天记录还没备份，换手机会丢")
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

#if os(macOS)
/// 拷到剪贴板的恢复密码：到时间或者退出 App 时清掉，期间用户又拷了别的就不动。
@MainActor
private enum SecretClipboard {
    private static var change: Int?
    private static var observer: NSObjectProtocol?

    static func remember(_ change: Int) {
        self.change = change
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { clearIfUnchanged() }
        }
    }

    /// - Parameter expected: 定时清理传自己那次拷贝的编号；退出时不传，清最近那次。
    static func clearIfUnchanged(expected: Int? = nil) {
        guard let change, expected == nil || expected == change, NSPasteboard.general.changeCount == change else { return }
        NSPasteboard.general.clearContents()
        self.change = nil
    }
}
#endif
