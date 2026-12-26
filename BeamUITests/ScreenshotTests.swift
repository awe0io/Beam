import XCTest

/// 截图：iPhone 上浅色、深色各截一套 聊天 / 我 两页和“我的设备”的照片和文件，外加欢迎页和登录第一步。
/// `scripts/screenshots.sh` 跑它，把附件按名字导出来（`iphone-light-1-chats.png`）。
/// 同时是冒烟测试：两个标签页、照片和文件、欢迎页和登录页都得出来。
///
/// 主界面用 `BEAM_UITEST_SIGNED_IN` 直接以演示账号进去（App 的 UITestLaunch，只在 Debug 里）。
final class ScreenshotTests: XCTestCase {
    private let appearances = ["light", "dark"]

    @MainActor
    func testScreens() {
        continueAfterFailure = false
        for appearance in appearances {
            tabs(appearance)
            signIn(appearance)
        }
    }

    @MainActor
    private func tabs(_ appearance: String) {
        let app = launch(appearance, signedIn: true)

        wait(for: app.navigationBars["聊天"], "the chats tab", in: appearance)
        XCTAssertTrue(app.staticTexts["我的设备"].exists)
        capture("1-chats", appearance)
        // 空列表上的“添加好友”：点了弹出面板，左上角有“取消”。
        let add = app.buttons["empty-action"]
        if add.waitForExistence(timeout: 5) {
            add.tap()
            let cancel = app.buttons["取消"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 10), "no cancel button on the add-friend sheet")
            capture("1-chats-add", appearance)
            cancel.tap()
        }

        tab(app, "我")
        // “我”页的导航栏不写标题（名字在头像下面），等列表里的一行出现。
        wait(for: app.staticTexts["已登录的设备"], "the me tab", in: appearance)
        capture("3-me", appearance)
        // 往上滚：头像收进灵动岛，名字停在顶上，卡片不能冒到状态栏那一条。
        app.swipeUp()
        capture("3-me-scrolled", appearance)

        // 文件不占一栏：“我的设备”里点顶上的头像进它的照片和文件。
        tab(app, "聊天")
        app.staticTexts["我的设备"].firstMatch.tap()
        let details = app.buttons["conversation-details"].firstMatch
        wait(for: details, "the my devices chat", in: appearance)
        details.tap()
        wait(for: app.navigationBars["照片和文件"], "the media page", in: appearance)
        capture("2-media", appearance)
        app.terminate()
    }

    @MainActor
    private func signIn(_ appearance: String) {
        let app = launch(appearance, signedIn: false)
        // 欢迎页一页页走完：每页等字出来、画面停稳再截（写字、散开那两页要 4 秒多）。
        for (index, page) in [
            ("欢迎使用 Beam", "继续"), ("端到端加密", "继续"), ("什么都能发", "继续"), ("原画质，不压缩", "继续"),
            ("手机电脑互通", "继续"), ("消息稳稳送到", "继续"), ("聊天可以上锁", "继续"), ("准备好了", "开始"),
        ].enumerated() {
            wait(for: app.staticTexts[page.0], "welcome page \(index + 1)", in: appearance)
            Thread.sleep(forTimeInterval: 4)
            capture("4-welcome-\(index + 1)", appearance)
            app.buttons[page.1].firstMatch.tap()
        }
        // 默认用 Beam 的服务器、不提服务器，首屏是“登录或注册”一个入口。
        wait(for: app.buttons["signin-mode-email"], "the sign-in mode step", in: appearance)
        // 等品牌光束开场动画播完停稳。
        Thread.sleep(forTimeInterval: 1)
        capture("5-signin", appearance)
        app.terminate()
    }

    // MARK: Helpers

    @MainActor
    private func launch(_ appearance: String, signedIn: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        // 截中文界面（下面按中文标题找元素）；模拟器默认英文，开发语言也是英文，不指定就是英文界面。
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["BEAM_UITEST_APPEARANCE"] = appearance
        if signedIn { app.launchEnvironment["BEAM_UITEST_SIGNED_IN"] = "1" }
        app.launch()
        return app
    }

    @MainActor
    private func tab(_ app: XCUIApplication, _ name: String) {
        let button = app.tabBars.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no tab \(name)")
        button.tap()
    }

    @MainActor
    private func wait(for element: XCUIElement, _ what: String, in appearance: String) {
        if !element.waitForExistence(timeout: 15) {
            capture("failed-\(what.replacingOccurrences(of: " ", with: "-"))", appearance)
            XCTFail("\(appearance): \(what) did not show up")
        }
    }

    /// 等动画停下再截。
    @MainActor
    private func capture(_ name: String, _ appearance: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "iphone-\(appearance)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
