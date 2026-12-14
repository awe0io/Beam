import BeamCore
import SwiftUI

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
    @State private var rejections = 0
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("输入开启聊天恢复密码时保存的那串字符（不是登录密码），这台设备就能看到以前的消息。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                field
                status
            }
            .padding(16)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.beamBackground)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            submit
                .padding(.vertical, 12)
        }
        .animation(Motion.snappy(reduceMotion), value: error)
        .animation(Motion.standard(reduceMotion), value: succeeded)
        .sensoryFeedback(.error, trigger: rejections)
        .sensoryFeedback(.success, trigger: succeeded) { _, new in new }
        .onAppear { if !succeeded { focused = true } }
    }

    private var field: some View {
        TextField("EsTc LW2K PGiF …", text: $input, axis: .vertical)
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
            .background(Color.beamSurface, in: RoundedRectangle(cornerRadius: 26))
            .overlay {
                RoundedRectangle(cornerRadius: 26)
                    .strokeBorder(Color.red, lineWidth: 1)
                    .opacity(error == nil && invalid.isEmpty ? 0 : 1)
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
                        .foregroundStyle(.red)
                } else if !invalid.isEmpty {
                    Text("恢复密码里没有“\(String(invalid))”，看看是不是看错了")
                        .foregroundStyle(.red)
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

    private var submit: some View {
        Button(action: recover) {
            OnboardingButtonLabel(title: succeeded ? "找回来了" : "找回以前的消息", isWorking: isWorking)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .disabled(!canSubmit)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("recovery-key-submit")
    }

    private var invalid: [Character] { RecoveryKeyFormat.invalidCharacters(input) }

    /// 不强求 48 位才让点：万一 SDK 换了格式也不会把人卡死，对不对交给服务器上的备份判断。
    private var canSubmit: Bool {
        !isWorking && !succeeded && app.chat != nil && RecoveryKeyFormat.count(input) > 0 && invalid.isEmpty
    }

    private func inputChanged(_ new: String) {
        error = nil
        // 多行输入框的回车是换行：当成“提交”。
        let submitted = new.contains("\n")
        let formatted = RecoveryKeyFormat.grouped(new)
        if formatted != new { input = formatted }
        if submitted, canSubmit { recover() }
    }

    private func pasted(_ text: String) {
        input = RecoveryKeyFormat.grouped(text)
        if RecoveryKeyFormat.isComplete(input), canSubmit { recover() }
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
                self.error = error.localizedDescription
                rejections += 1
            }
        }
    }
}
