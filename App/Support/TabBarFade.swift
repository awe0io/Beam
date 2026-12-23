import SwiftUI

extension View {
    /// 二级页面隐藏底栏，底栏的透明度跟着推入、返回的转场进度走（docs/DESIGN.md 硬规则 8）：
    /// 推入时随推入进度淡出，返回时随返回进度淡入，右滑返回拖到一半就是半透明，松手取消就退回隐藏。
    ///
    /// 不用系统的 `.toolbarVisibility(.hidden, for: .tabBar)`：它让底栏一下子没、一下子冒出来。
    /// 这里底栏一直留在布局里（安全区不变，页面内容不跳），只改它的透明度和能不能点；
    /// 页面底部的安全区换成只留主屏幕指示条那一截，和系统隐藏底栏时一样。macOS 上什么都不做。
    @ViewBuilder func hidesTabBarWithTransition() -> some View {
        #if os(iOS)
        modifier(TabBarFadeModifier())
        #else
        self
        #endif
    }
}

#if os(iOS)
import UIKit

private struct TabBarFadeModifier: ViewModifier {
    /// 窗口底部的安全区（主屏幕指示条），探针拿到窗口后报上来；之前先用当前窗口的。
    @State private var windowBottomInset: CGFloat?

    func body(content: Content) -> some View {
        content
            // 底栏还在布局里，系统给的底部安全区含着它的高度；换成只留指示条那一截。
            .safeAreaPadding(.bottom, windowBottomInset ?? Self.keyWindowBottomInset)
            .ignoresSafeArea(.container, edges: .bottom)
            .background {
                TabBarFadeProbe { inset in
                    if windowBottomInset != inset { windowBottomInset = inset }
                }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }
    }

    private static var keyWindowBottomInset: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?
            .safeAreaInsets.bottom ?? 0
    }
}

/// 放在二级页面里的探针：页面出现、离开时拿 UINavigationController 的 transitionCoordinator，
/// 让底栏的透明度跟着这次转场走。不碰导航控制器的 delegate（那是 SwiftUI 自己的）。
private struct TabBarFadeProbe: UIViewControllerRepresentable {
    let onWindowBottomInset: (CGFloat) -> Void

    func makeUIViewController(context: Context) -> TabBarFadeController {
        let controller = TabBarFadeController()
        controller.onWindowBottomInset = onWindowBottomInset
        return controller
    }

    func updateUIViewController(_ controller: TabBarFadeController, context: Context) {
        controller.onWindowBottomInset = onWindowBottomInset
    }
}

private final class TabBarFadeController: UIViewController {
    var onWindowBottomInset: ((CGFloat) -> Void)?
    private var reportedInset: CGFloat?

    override func loadView() {
        let view = UIView()
        view.isUserInteractionEnabled = false
        self.view = view
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reportWindowBottomInset()
        followTransition()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        followTransition()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        reportWindowBottomInset()
    }

    private func reportWindowBottomInset() {
        guard let inset = view.window?.safeAreaInsets.bottom, inset != reportedInset else { return }
        reportedInset = inset
        // 不在 UIKit 布局当中改 SwiftUI 的状态。
        Task { @MainActor [weak self] in self?.onWindowBottomInset?(inset) }
    }

    /// 这一页要出现或离开：有导航转场就让底栏透明度跟着它走（交互式返回时 UIKit 让它跟手），
    /// 转场结束时按最后停在哪一页摆正（取消了就是原来那页）。没有转场就按现在的样子直接摆正。
    private func followTransition() {
        guard let navigation = navigationController, let tabBar = tabBarController?.tabBar else { return }

        if let coordinator = navigation.transitionCoordinator,
           // 只管这个导航栈里的推入、返回；盖在上面弹出的页面（Sheet、全屏）不算。
           coordinator.viewController(forKey: .to)?.parent === navigation {
            let queued = coordinator.animate(alongsideTransition: { context in
                // 到动画开始时，目标页面的 SwiftUI 内容（和它的探针）已经建好了。
                let visible = !Self.hidesTabBar(context.viewController(forKey: .to))
                TabBarKeeper.shared.set(tabBar, visible: visible)
                // 要隐藏时一开始就不让点；要出现时等转场真的完成再让点。
                if !visible { Self.setInteractive(tabBar, false) }
            }, completion: { context in
                let landed = context.viewController(forKey: context.isCancelled ? .from : .to)
                Self.settle(tabBar, visible: !Self.hidesTabBar(landed))
            })
            if queued { return }
        }

        // 换到别的栏时这一页还在自己那一栏的顶上，但底栏要给别的栏用。
        let onSelectedTab = sequence(first: navigation as UIViewController) { $0.parent }
            .contains { $0 === tabBarController?.selectedViewController }
        Self.settle(tabBar, visible: !(onSelectedTab && Self.hidesTabBar(navigation.topViewController)))
    }

    private static func settle(_ tabBar: UITabBar, visible: Bool) {
        TabBarKeeper.shared.set(tabBar, visible: visible)
        setInteractive(tabBar, visible)
    }

    private static func setInteractive(_ tabBar: UITabBar, _ interactive: Bool) {
        tabBar.isUserInteractionEnabled = interactive
        // 看不见时读屏也不读它。
        tabBar.accessibilityElementsHidden = !interactive
    }

    /// 这个页面里有没有放探针（`hidesTabBarWithTransition()`）。
    private static func hidesTabBar(_ controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        return controller is TabBarFadeController || controller.children.contains { hidesTabBar($0) }
    }
}

/// 该藏着的时候看住底栏的透明度：二级页面弹确认框时系统会把它恢复成 1，底栏就冒出来、关掉也不回去
/// （2026-12-23 登录走查录屏，iOS 27 模拟器）。别处改了就立刻改回 0。
@MainActor
private final class TabBarKeeper {
    static let shared = TabBarKeeper()

    private weak var tabBar: UITabBar?
    private var isVisible = true
    private var observation: NSKeyValueObservation?

    /// 先记下要什么样，再改：在转场的动画块里调也行，透明度照样跟着转场走。
    func set(_ tabBar: UITabBar, visible: Bool) {
        isVisible = visible
        if self.tabBar !== tabBar {
            self.tabBar = tabBar
            observation = tabBar.observe(\.alpha) { [weak self] tabBar, _ in
                MainActor.assumeIsolated { self?.keepHidden(tabBar) }
            }
        }
        tabBar.alpha = visible ? 1 : 0
    }

    private func keepHidden(_ tabBar: UITabBar) {
        guard !isVisible, tabBar.alpha != 0 else { return }
        UIView.performWithoutAnimation { tabBar.alpha = 0 }
    }
}
#endif
