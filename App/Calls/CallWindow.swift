#if os(iOS)
import SwiftUI
import UIKit

/// 通话页单独一个窗口：盖得住正开着的面板、全屏看图，在应用锁的窗口下面（锁着时先解锁）。
/// 收起来以后只有浮标那一小块接得到点按，别处照常用 App。
struct CallWindow: UIViewRepresentable {
    let center: CallCenter
    let isShown: Bool
    let app: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(center: center, app: app) }

    func makeUIView(context: Context) -> SceneProbe {
        let probe = SceneProbe()
        probe.onMove = { [weak coordinator = context.coordinator] in coordinator?.update(scene: $0) }
        return probe
    }

    func updateUIView(_ view: SceneProbe, context: Context) {
        context.coordinator.isShown = isShown
        context.coordinator.update(scene: view.window?.windowScene)
    }

    static func dismantleUIView(_ view: SceneProbe, coordinator: Coordinator) {
        coordinator.isShown = false
        coordinator.update(scene: nil)
    }

    /// 不画东西，只为了知道自己在哪个窗口场景里。
    final class SceneProbe: UIView {
        var onMove: ((UIWindowScene?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onMove?(window?.windowScene) }
        }
    }

    @MainActor final class Coordinator {
        private let center: CallCenter
        private let app: AppModel
        private var window: PassthroughWindow?
        var isShown = false

        init(center: CallCenter, app: AppModel) {
            self.center = center
            self.app = app
        }

        func update(scene: UIWindowScene?) {
            guard isShown else {
                // 等淡出做完再拿掉窗口。
                guard let window else { return }
                self.window = nil
                window.isUserInteractionEnabled = false
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    window.isHidden = true
                }
                return
            }
            guard window == nil, let scene else { return }
            let window = PassthroughWindow(windowScene: scene)
            window.windowLevel = .statusBar - 1
            window.callCenter = center
            let host = UIHostingController(rootView: CallRoot(center: center).environment(app))
            host.view.backgroundColor = .clear
            window.rootViewController = host
            window.isHidden = false
            self.window = window
        }
    }

    private final class PassthroughWindow: UIWindow {
        weak var callCenter: CallCenter?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let callCenter, callCenter.isExpanded || callCenter.bubbleFrame.contains(point) else { return nil }
            return super.hitTest(point, with: event)
        }
    }
}
#endif
