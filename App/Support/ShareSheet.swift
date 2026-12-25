#if os(iOS)
import UIKit

/// 系统分享面板，分享一个本机文件。
@MainActor
enum ShareSheet {
    static func present(_ url: URL) {
        guard let presenter = UIApplication.shared.topViewController else { return }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // iPad（以后开了 iPad，或 iPhone 版在 iPad 上跑）上分享面板是弹出框，要有锚点，不然会崩：锚在右上角按钮那一带。
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            let bounds = presenter.view.bounds
            popover.sourceRect = CGRect(x: bounds.maxX - 60, y: presenter.view.safeAreaInsets.top + 24, width: 1, height: 1)
            popover.permittedArrowDirections = .up
        }
        presenter.present(controller, animated: true)
    }
}
#endif
