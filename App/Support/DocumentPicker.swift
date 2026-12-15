#if os(iOS)
import UIKit
import UniformTypeIdentifiers

/// 从“文件”App 里选文件：直接用 UIKit 的 `UIDocumentPickerViewController`，不用 SwiftUI 的 `.fileImporter`。
///
/// `.fileImporter`（多选）在真机上选好点“打开”没反应：选择器不关、回调也不来，从 M1 起附件面板的“文件”
/// 就一直发不出去（用户 2026-12-15 录屏，旧版本也一样）。Apple 论坛上有一样的报告（thread 767937：
/// 多选后点 open 就卡住；thread 775056：真机上不关也不回调，换成 UIKit 的选择器就好了），都没有官方修复。
@MainActor
final class DocumentPicker: NSObject, UIDocumentPickerDelegate {
    /// 选择器开着时留住代理（UIKit 只弱引用它）。
    private static var current: DocumentPicker?

    private let onPick: ([URL]) -> Void

    private init(onPick: @escaping ([URL]) -> Void) {
        self.onPick = onPick
    }

    /// 从最上面的界面弹出来；选好了回调拷到本 App 临时目录里的副本（`asCopy`，不用再申请访问权限）。
    static func present(types: [UTType] = [.item], allowsMultipleSelection: Bool = true, onPick: @escaping ([URL]) -> Void) {
        guard let presenter = UIApplication.shared.topViewController else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        let delegate = DocumentPicker(onPick: onPick)
        picker.delegate = delegate
        current = delegate
        presenter.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Self.current = nil
        if !urls.isEmpty { onPick(urls) }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Self.current = nil
    }
}
#endif
