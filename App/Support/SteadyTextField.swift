#if os(iOS)
import os
import SwiftUI
import UIKit

/// 登录 / 注册用的输入框：换步骤、等服务器、出错时键盘从头到尾不掉下去。
///
/// 系统的 `TextField` 按回车会先收键盘，等服务器时 `.disabled` 也会丢焦点，键盘掉下去又弹回来。这里直接包 `UITextField`：
/// 回车不交出焦点；锁住时（`isLocked`）只是不收新的字，文字留在框里变淡一点，焦点还在；
/// 换步骤是一个新的框，进了窗口就把焦点从旧的那个直接接过来（旧框还在淡出，没离开窗口）；
/// 登录成功或退回首屏时（`isActive == false`）立即收起键盘，不挡后面的转场。
struct SteadyTextField: UIViewRepresentable {
    struct Traits: Equatable {
        var keyboard: UIKeyboardType = .default
        var contentType: UITextContentType?
        var isSecure = false
        /// 姓名每个词首字母大写。
        var capitalizesWords = false
        var returnKey: UIReturnKeyType = .next
    }

    @Binding var text: String
    let traits: Traits
    let isLocked: Bool
    var isActive = true
    /// 字和光标都不画：验证码的格子自己画，这个框只管收字、粘贴和系统自动填。
    var isConcealed = false
    /// 加一就把焦点放回来（没过校验、点了输入框）。
    let focusRequest: Int
    let label: String
    let identifier: String
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.text = text
        field.canTakeFocus = isActive
        apply(to: field)
        context.coordinator.focusRequest = focusRequest
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.canTakeFocus = isActive
        if !isActive {
            if field.isFirstResponder {
                field.resignFirstResponder()
            }
            return
        }
        // 只在真的不一样时写回去：每次都写会打断输入法组字和自动填充。
        if field.text != text, field.markedTextRange == nil { field.text = text }
        apply(to: field)
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            field.becomeFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Field, context: Context) -> CGSize? {
        let ideal = uiView.intrinsicContentSize
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal.width
        return CGSize(width: width, height: max(44, ideal.height))
    }

    private func apply(to field: Field) {
        field.keepsCaretAtEnd = isConcealed
        field.accessibilityLabel = label
        field.accessibilityIdentifier = identifier
        field.textColor = isConcealed ? .clear : isLocked ? .secondaryLabel : .label
        field.tintColor = isLocked || isConcealed ? .clear : nil
        let capitalization: UITextAutocapitalizationType = traits.capitalizesWords ? .words : .none
        if field.autocapitalizationType != capitalization { field.autocapitalizationType = capitalization }
        if field.textContentType != traits.contentType { field.textContentType = traits.contentType }
        if field.keyboardType != traits.keyboard { field.keyboardType = traits.keyboard }
        if field.returnKeyType != traits.returnKey { field.returnKeyType = traits.returnKey }
        if field.isSecureTextEntry != traits.isSecure { field.setSecure(traits.isSecure) }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SteadyTextField
        var focusRequest = 0

        init(_ parent: SteadyTextField) { self.parent = parent }

        @objc func changed(_ field: UITextField) {
            let text = field.text ?? ""
            if parent.text != text { parent.text = text }
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            guard !parent.isLocked else { return false }
            // 整段粘贴（邀请文字）：系统会把换行变成空格，邀请码就拆不出来了，所以原样交给模型。
            if string.count > 1, string.contains(where: \.isNewline), let range = Range(range, in: textField.text ?? "") {
                parent.text = (textField.text ?? "").replacingCharacters(in: range, with: string)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return false
            }
            return true
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if !parent.isLocked { parent.onSubmit() }
            return false
        }
    }

    /// 用户自己要收键盘（点空白处、退回首屏）：不再把焦点抢回来。
    static func dismissKeyboard() {
        Field.holder = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    final class Field: UITextField {
        /// 现在该拿着焦点的框。换步骤时新框接过去，用户收键盘时清空。
        fileprivate static weak var holder: Field?

        private var tookFocusAt: CFTimeInterval?
        private var hasRecovered = false
        /// 拿着焦点时被搬出了窗口（SwiftUI 重排层级）：回来接着拿。
        private var lostWithWindow = false
        var canTakeFocus = true
        /// 光标看不见的框（验证码）：点哪儿都落在最后。原来点第一个格子光标就到了最前面，删不掉也填不进。
        var keepsCaretAtEnd = false

        override func closestPosition(to point: CGPoint) -> UITextPosition? {
            keepsCaretAtEnd ? endOfDocument : super.closestPosition(to: point)
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow == nil, Self.holder === self { lostWithWindow = true }
            log("move, window: \(newWindow != nil)")
            super.willMove(toWindow: newWindow)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, canTakeFocus, tookFocusAt == nil || (lostWithWindow && Self.holder === self) else { return }
            lostWithWindow = false
            if !becomeFirstResponder() {
                // 窗口刚建好时可能还不肯给，下一轮再要一次。
                Task { [weak self] in
                    guard let self, self.canTakeFocus else { return }
                    self.becomeFirstResponder()
                }
            }
        }

        @discardableResult
        override func becomeFirstResponder() -> Bool {
            let took = super.becomeFirstResponder()
            log("become: \(took)")
            if took {
                Self.holder = self
                if tookFocusAt == nil { tookFocusAt = CACurrentMediaTime() }
            }
            return took
        }

        @discardableResult
        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            log("resign: \(resigned)\n" + Thread.callStackSymbols.prefix(40).joined(separator: "\n"))
            recoverIfTaken()
            return resigned
        }

        /// 填写页刚出来时键盘弹起又自己收回去（2026-12-25 走查录到的），不是用户收的：拿回来一次。
        private func recoverIfTaken() {
            guard Self.holder === self, !hasRecovered, let tookFocusAt, CACurrentMediaTime() - tookFocusAt < 8 else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, Self.holder === self, !self.isFirstResponder, self.canTakeFocus, let window = self.window,
                      window.rootViewController?.presentedViewController == nil else { return }
                self.hasRecovered = true
                self.becomeFirstResponder()
            }
        }

        /// 只在 UI 测试里记，走查完导出来看是谁动了焦点。
        private func log(_ message: @autoclosure () -> String) {
            #if DEBUG
            guard UITestLaunch.isActive else { return }
            let text = "\(accessibilityIdentifier ?? "?") \(message())"
            Logger(subsystem: "io.awe0.beam", category: "focus").notice("\(text, privacy: .public)")
            #endif
        }

        /// 切回密文后系统会在下一次输入时清空整个框：重新填一遍，它就不清了。
        func setSecure(_ secure: Bool) {
            isSecureTextEntry = secure
            guard secure, isFirstResponder, let current = text, !current.isEmpty else { return }
            text = nil
            insertText(current)
        }
    }
}
#endif
