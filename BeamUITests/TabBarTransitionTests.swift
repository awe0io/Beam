import XCTest

/// 底栏跟着转场淡入淡出（docs/DESIGN.md 硬规则 8）。
///
/// `scripts/record-tabbar.sh` 边录屏边跑它，录下来逐帧看：推入时底栏随推入进度淡出，
/// 返回时随返回进度淡入，右滑一半松手时跟着退回隐藏。动作之间停一下，方便在录屏里分段。
/// 同时检查结果：二级页面上底栏点不到，回到一级页面能点。
final class TabBarTransitionTests: XCTestCase {
    @MainActor
    func testTabBarFollowsTransitions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BEAM_UITEST_APPEARANCE"] = "light"
        app.launchEnvironment["BEAM_UITEST_SIGNED_IN"] = "1"
        // 动画放慢到 1/3：CI 模拟器录屏一秒只录几帧，不放慢的话一次转场只录到头尾两帧。
        app.launchEnvironment["BEAM_UITEST_ANIMATION_SPEED"] = "0.33"
        app.launch()
        XCTAssertTrue(app.navigationBars["聊天"].waitForExistence(timeout: 15), "the chats tab did not show up")
        pause(2)

        // 聊天 → 我的设备：返回按钮、右滑一半松手、完整右滑。
        backAndForth(app, open: app.staticTexts["我的设备"].firstMatch, page: "我的设备", root: "聊天")

        // 换到“我”，再对两个二级页面各来一遍。
        tab(app, "我")
        XCTAssertTrue(app.navigationBars["我"].waitForExistence(timeout: 10), "the me tab did not show up")
        pause()
        backAndForth(app, open: app.buttons["高级"].firstMatch, page: "高级", root: "我")
        push(app, app.buttons["已登录的设备"].firstMatch, page: "已登录的设备")
        tapBack(app, page: "已登录的设备", root: "我")

        // 换回“聊天”，再进出一次。
        tab(app, "聊天")
        XCTAssertTrue(app.navigationBars["聊天"].waitForExistence(timeout: 10), "the chats tab did not come back")
        pause()
        push(app, app.staticTexts["我的设备"].firstMatch, page: "我的设备")
        swipeBack(app, to: 0.9)
        expectRoot(app, "聊天")
    }

    /// 推入 → 返回按钮；再推入 → 右滑到 4 成停住松手（取消）→ 完整右滑返回。
    @MainActor
    private func backAndForth(_ app: XCUIApplication, open row: XCUIElement, page: String, root: String) {
        push(app, row, page: page)
        tapBack(app, page: page, root: root)

        push(app, row, page: page)
        swipeBack(app, to: 0.4)
        expectPage(app, page)

        swipeBack(app, to: 0.9)
        expectRoot(app, root)
    }

    @MainActor
    private func push(_ app: XCUIApplication, _ row: XCUIElement, page: String) {
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no row for \(page)")
        row.tap()
        expectPage(app, page)
    }

    @MainActor
    private func tapBack(_ app: XCUIApplication, page: String, root: String) {
        let back = app.navigationBars[page].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), "no back button on \(page)")
        back.tap()
        expectRoot(app, root)
    }

    /// 从左边缘慢慢往右拖到屏幕宽度的 `fraction`，停一秒再松手。
    /// 拖不到一半就松手是取消返回，拖过大半是返回。
    @MainActor
    private func swipeBack(_ app: XCUIApplication, to fraction: CGFloat) {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 4, dy: 0))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
        start.press(
            forDuration: 0.05,
            thenDragTo: end,
            withVelocity: XCUIGestureVelocity(rawValue: 220),
            thenHoldForDuration: 1
        )
    }

    @MainActor
    private func expectPage(_ app: XCUIApplication, _ page: String) {
        XCTAssertTrue(app.navigationBars[page].waitForExistence(timeout: 10), "\(page) did not show up")
        pause()
        let tab = app.tabBars.buttons["聊天"].firstMatch
        XCTAssertFalse(tab.exists && tab.isHittable, "the tab bar is still usable on \(page)")
    }

    @MainActor
    private func expectRoot(_ app: XCUIApplication, _ root: String) {
        XCTAssertTrue(app.navigationBars[root].waitForExistence(timeout: 10), "did not get back to \(root)")
        pause()
        XCTAssertTrue(app.tabBars.buttons["聊天"].firstMatch.isHittable, "the tab bar did not come back on \(root)")
    }

    @MainActor
    private func tab(_ app: XCUIApplication, _ name: String) {
        let button = app.tabBars.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no tab \(name)")
        button.tap()
    }

    /// 动作之间停一下，录屏里好分段。
    private func pause(_ seconds: TimeInterval = 1.2) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
