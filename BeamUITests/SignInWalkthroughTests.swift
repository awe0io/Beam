import XCTest

/// 登录 / 注册走查：连本机的假服务器（`scripts/fake-homeserver.py`），像用户一样一步步填，走到主界面。
/// `scripts/record-signin.sh` 跑它并全程录屏；截图那轮（`scripts/screenshots.sh`）不跑。
///
/// 每一步之间停一下，录屏里动画才看得完整。键盘从头到尾不能掉：每过一步都核对。
final class SignInWalkthroughTests: XCTestCase {
    private static let server = "http://127.0.0.1:18990"

    override func setUp() {
        continueAfterFailure = false
    }

    /// 注册：邮箱注册过、直接到密码，回去换一个 → 验证码错、改对 → 密码太短、改对 → 填姓名 → 退回邮箱再走回来 →
    /// 邀请码错 → 对 → 进主界面 → 编辑资料里改账户 ID（注册时随机给的）。
    @MainActor
    func testRegister() {
        let app = launch("light")
        chooseServer(app, "register")
        app.buttons["signin-mode-email"].tap()

        enter("used@example.com", into: "signin-email", app)
        capture("register-1-email", app)
        submitWithReturn(app)
        XCTAssertTrue(field("signin-password", app).waitForExistence(timeout: 10), "a registered email did not go to the password")
        settle(app)
        capture("register-2-email-used", app)
        app.buttons["邮箱：used@example.com"].tap()
        replace("signin-email", with: "lin@example.com", app)
        app.buttons["signin-submit"].tap()
        expectText("还没注册过", app)

        // 填满 6 位自动交，不按按钮。
        enter("111111", into: "signin-code", app)
        expectText("还能试 4 次", app)
        settle(app)
        capture("register-3-code-wrong", app)
        replace("signin-code", with: "246810", app)

        enter("123", into: "signin-password", app)
        submitWithReturn(app)
        expectText("密码至少 8 位", app)
        settle(app)
        capture("register-4-short", app)
        replace("signin-password", with: "password123", app)
        app.buttons["signin-submit"].tap()

        enter("Lin", into: "signin-name", app)
        capture("register-5-name", app)

        // 点顶部的邮箱小条回去，没改就直接往下走：不再收码。
        app.buttons["邮箱：lin@example.com"].tap()
        XCTAssertTrue(field("signin-email", app).waitForExistence(timeout: 5), "did not go back to the email")
        settle(app)
        submitWithReturn(app)
        XCTAssertTrue(field("signin-password", app).waitForExistence(timeout: 5), "did not skip the code")
        settle(app)
        submitWithReturn(app)
        XCTAssertTrue(field("signin-name", app).waitForExistence(timeout: 5), "did not get back to the name")
        settle(app)
        submitWithReturn(app)

        enter("wrong-code", into: "signin-invite", app)
        submitWithReturn(app)
        expectText("邀请码不对", app)
        settle(app)
        capture("register-6-invite", app)
        replace("signin-invite", with: "beam-dev-token", app)
        app.buttons["signin-submit"].tap()
        expectMain("register-7-main", app, keepsRunning: true)
        changeAccountID(app)
    }

    /// 我 → 编辑资料 → 账户 ID：有人用的说一声，换一个改成。
    @MainActor
    private func changeAccountID(_ app: XCUIApplication) {
        app.tabBars.buttons["我"].firstMatch.tap()
        let edit = app.buttons["me-edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10), "no edit button")
        Thread.sleep(forTimeInterval: 1)
        capture("account-1-me", app)
        edit.tap()
        let row = app.descendants(matching: .any).matching(identifier: "profile-account-id").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no account ID row")
        Thread.sleep(forTimeInterval: 1)
        capture("account-2-profile", app)
        row.tap()
        let input = field("account-id-new", app)
        if !input.waitForExistence(timeout: 10) {
            capture("failed-account-id", app)
            XCTFail("the account ID can't be changed")
        }
        input.tap()
        enter("taken", into: "account-id-new", app)
        expectText("已经有人用了", app)
        capture("account-3-taken", app)
        replace("account-id-new", with: "linlin", app)
        Thread.sleep(forTimeInterval: 2)
        capture("account-4-available", app)
        app.buttons["account-id-submit"].tap()
        expectText("才能再改", app)
        Thread.sleep(forTimeInterval: 1)
        capture("account-5-confirm", app)
        app.buttons["确认修改"].firstMatch.tap()
        expectText("下次能改是", app)
        Thread.sleep(forTimeInterval: 1)
        capture("account-6-changed", app)
        app.terminate()
    }

    /// 登录：密码错 → 忘了密码 → 验证码 → 设新密码 → 进主界面。
    @MainActor
    func testSignIn() {
        let app = launch("dark")
        chooseServer(app, "signin")
        app.buttons["signin-mode-email"].tap()

        enter("alice@example.com", into: "signin-email", app)
        submitWithReturn(app)
        enter("wrong-password", into: "signin-password", app)
        submitWithReturn(app)
        expectText("邮箱或密码不对", app)
        settle(app)
        capture("signin-1-wrong", app)
        app.buttons["signin-forgot"].tap()
        enter("246810", into: "signin-code", app)
        enter("new-password1", into: "signin-new-password", app)
        capture("signin-2-new-password", app)
        app.buttons["signin-submit"].tap()
        expectMain("signin-3-main", app)
    }

    /// 首屏带“通过 Apple 继续”的排版（真的苹果登录模拟器上走不了，只看样子）。
    @MainActor
    func testAppleButton() {
        for appearance in ["light", "dark"] {
            let app = launch(appearance, apple: true)
            skipWelcome(app, byTouch: true)
            XCTAssertTrue(app.descendants(matching: .any)["apple-continue"].firstMatch.waitForExistence(timeout: 10), "no Apple button")
            Thread.sleep(forTimeInterval: 1)
            capture("apple-\(appearance)", app)
            app.terminate()
        }
    }

    // MARK: 步骤

    @MainActor
    private func launch(_ appearance: String, apple: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["BEAM_UITEST_APPEARANCE"] = appearance
        if apple { app.launchEnvironment["BEAM_UITEST_APPLE"] = "1" }
        app.launch()
        return app
    }

    /// 欢迎页从头看到尾，每页停一会儿，录屏里看前后接不接得上，最后落到登录首屏。
    @MainActor
    func testWelcome() {
        let app = launch("light")
        for (index, page) in [
            ("欢迎使用 Beam", "继续"), ("端到端加密", "继续"), ("什么都能发", "继续"), ("原画质，不压缩", "继续"),
            ("手机电脑互通", "继续"), ("消息稳稳送到", "继续"), ("聊天可以上锁", "继续"), ("准备好了", "开始"),
        ].enumerated() {
            XCTAssertTrue(app.staticTexts[page.0].waitForExistence(timeout: 20), "no welcome page \(index + 1)")
            Thread.sleep(forTimeInterval: 5)
            capture("welcome-\(index + 1)", app)
            app.buttons[page.1].firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["signin-mode-email"].waitForExistence(timeout: 30), "the welcome did not end at sign-in")
        Thread.sleep(forTimeInterval: 1)
        capture("welcome-9-signin", app)
    }

    /// 欢迎页底部“跳过”，直接到登录首屏。
    @MainActor
    private func skipWelcome(_ app: XCUIApplication, byTouch: Bool = false) {
        let skip = app.buttons["welcome-skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 40), "no welcome page")
        // 开头一直在但没显示、点不了，等它亮出来。
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: skip)
        XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 40), .completed, "skip never came up")
        // 手指按看到的位置点（底部往上 34 + 22），不看系统报的框。
        if byTouch {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(CGVector(dx: 0, dy: -56)).tap()
            return
        }
        // 旁白和测试按这个框点：要在屏幕底部，拇指够得着的地方。
        XCTAssertGreaterThan(skip.frame.minY, app.frame.height * 0.8, "skip is not at the bottom: \(skip.frame)")
        skip.tap()
    }

    /// 欢迎页 → 跳过 → 用自己的服务器，填假服务器的地址，回到首屏。
    @MainActor
    private func chooseServer(_ app: XCUIApplication, _ name: String) {
        skipWelcome(app)
        let own = app.buttons["signin-mode-own-server"]
        XCTAssertTrue(own.waitForExistence(timeout: 10), "no sign-in page")
        Thread.sleep(forTimeInterval: 1)
        capture("\(name)-00-landing", app)
        own.tap()
        enter(Self.server, into: "signin-server", app)
        // 停下来 0.5 秒才去找，找到了出绿勾。
        Thread.sleep(forTimeInterval: 2.5)
        capture("\(name)-0-server", app)
        submitWithReturn(app, keepsKeyboard: false)
        XCTAssertTrue(app.buttons["signin-mode-email"].waitForExistence(timeout: 10), "the server was not found")
        Thread.sleep(forTimeInterval: 1)
    }

    // MARK: 输入

    @MainActor
    private func field(_ identifier: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// 等这一步的框出来、键盘在，一个字一个字打。
    @MainActor
    private func enter(_ text: String, into identifier: String, _ app: XCUIApplication) {
        let field = field(identifier, app)
        if !field.waitForExistence(timeout: 10) {
            capture("failed-\(identifier)", app)
            XCTFail("no field \(identifier)")
        }
        settle(app)
        app.typeText(text)
        Thread.sleep(forTimeInterval: 0.5)
    }

    @MainActor
    private func replace(_ identifier: String, with text: String, _ app: XCUIApplication) {
        let field = field(identifier, app)
        XCTAssertTrue(field.waitForExistence(timeout: 10), "no field \(identifier)")
        settle(app)
        // 密码框读出来是一串点，长度一样；占位字也会当成值读出来，多删几下没关系。
        let count = (field.value as? String)?.count ?? 0
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count) + text)
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// 按回车交出去，紧接着连看几次键盘还在不在。
    @MainActor
    private func submitWithReturn(_ app: XCUIApplication, keepsKeyboard: Bool = true) {
        app.typeText("\n")
        guard keepsKeyboard else { return }
        for _ in 0..<4 {
            XCTAssertTrue(app.keyboards.firstMatch.exists, "the keyboard went away after submitting")
        }
    }

    /// 等动画停下，键盘应该还在。
    @MainActor
    private func settle(_ app: XCUIApplication) {
        Thread.sleep(forTimeInterval: 1)
        if !app.keyboards.firstMatch.waitForExistence(timeout: 5) {
            capture("failed-keyboard", app)
            XCTFail("no keyboard")
        }
    }

    // MARK: 核对

    @MainActor
    private func expectText(_ text: String, _ app: XCUIApplication) {
        // 报错或提示文字在元素的 label 里。
        let match = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        if !match.waitForExistence(timeout: 10) {
            capture("failed-text", app)
            XCTFail("“\(text)” did not show up")
        }
    }

    @MainActor
    private func expectMain(_ name: String, _ app: XCUIApplication, keepsRunning: Bool = false) {
        if !app.tabBars.buttons["聊天"].firstMatch.waitForExistence(timeout: 20) {
            capture("failed-main", app)
            XCTFail("did not get to the main screen")
        }
        Thread.sleep(forTimeInterval: 2)
        capture(name, app)
        if !keepsRunning { app.terminate() }
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "iphone-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        if name.hasPrefix("failed") {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "\(name)-tree"
            tree.lifetime = .keepAlways
            add(tree)
        }
    }
}
