# GlassIntroKit（Beam 改过的一份）

来自 [Jiaxu-Li/GlassIntroKit](https://github.com/Jiaxu-Li/GlassIntroKit) 0.2.0（提交 `c09e068`），Copyright (c) 2026 Jiaxu Li，Apache License 2.0（`LICENSE`、`NOTICE`）。
没有收进来的：文档（`.docc`）、示例 App（里面的森林图没有授权）、测试。

原包的按钮位置和样子改不了，所以收进仓库自己改（用户 2026-12-25：“按钮位置是不是反人类了”）。改过的文件开头都写着 `Modified by Beam`：

- 按钮：每一页都在底部同一个位置（原来最后一页跳到屏幕中间），白底深字，不用玻璃和强调色。
- “跳过”：放在按钮正下方，单手够得着（原来在右上角）；最后一页和结尾不显示。由 App 用 `.glassIntroSkip(_:action:)` 给。
- 写“hello”：每一帧少描三分之二的点，看着一样，算得快。
- 读屏的页码等补了中文；整个开场是一个读屏容器，不然“跳过”的框会变成整块画面。
- 新增 `API/GlassGreeting.swift`：只放“hello”这一页，写完自己结束，把写出来的轮廓交给 App。Beam 现在只用它，七页的那套没在用。用到库里的 `GreetingPlan`、`GreetingMotion`、`IntroFrameView`、`WelcomeBackdrop`，升级时一起核对。

升级原包时把这几处重新合一遍。
