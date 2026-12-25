import GlassIntroKit
import SwiftUI

/// 第一次打开、还没登录时的欢迎页：开源的 GlassIntroKit（Jiaxu Li，Apache-2.0）画的液态玻璃开场
/// （用户 2026-12-25 定，换掉原来照 Apple 系统 App 的三行功能页）。看过或跳过一次就不再出现（`hasSeenWelcome`），
/// 退出登录后直接进登录页。
///
/// 七页是一条连着的玻璃，每一页都从上一页的画面直接长出来：标志收成笔写“hello” → 翻回标志 → 散开照片和文件 →
/// 收成一个立体方块 → 抽出线连起手机、锁、电脑 → 掉下来落稳 → 聚成一把锁，最后是玻璃大字，标志填回颜色化开。
/// 顺序是库定的，少一页或换个位置，前后两页之间就断开（2026-12-25 只留三页，用户一眼看出“不连贯”）。
///
/// 前后用同一颗标志接上，中间不跳：开屏 `LaunchSplash` 的气泡放大到它的大小，结束时底下露出的是同样大、
/// 同一个位置的标志，登录页从那里接手、点亮光束、滑到首屏上方（`SignInView.launchMarkSize`）。
struct WelcomeView: View {
    static let seenKey = "hasSeenWelcome"

    /// 看完或跳过。带上这时屏幕正中标志的边长，登录页从这么大接手。
    let onContinue: (_ markSize: CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(WelcomeView.playedKey) private var hasPlayed = false
    @State private var isPlaying = WelcomeView.playsIntro
    @State private var isOnScreen = false
    @State private var showsSkip = false
    /// 开场的画面已经盖满窗口。
    @State private var isCovered = false
    @State private var isLeaving = false
    @State private var hasContinued = false
    @State private var windowSize = CGSize.zero

    /// 深色画面正在放：出“跳过”，收起状态栏（浅色外观下状态栏是黑字，压在深底上看不见）。
    private var isDark: Bool { showsSkip && !hasPlayed && !isLeaving }

    var body: some View {
        // 开头一段隔着毛玻璃能看到底下，标志先不放，不然会在上面那颗后面糊出一圈蓝影。
        resting(showsMark: isCovered || !isPlaying)
            .glassIntro(Self.intro, isPresented: $isPlaying)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
            .overlay {
                // 跳过：库自带的跳过是一帧硬切（深蓝直接变白），自己盖上底色和标志，淡过去再走。
                if isLeaving { resting(showsMark: true).transition(.opacity) }
            }
            .ignoresSafeArea()
            .overlay(alignment: .topTrailing) {
                if isDark {
                    skipButton.transition(.opacity)
                }
            }
            .animation(Motion.standard(reduceMotion), value: isDark)
            // 库的标题是固定字号，说明跟着系统字号走又不能滚动，再大就把按钮挤出屏幕。
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            #if os(iOS)
            .statusBarHidden(isDark)
            #endif
            .sensoryFeedback(.selection, trigger: isLeaving)
            .sensoryFeedback(.success, trigger: hasPlayed) { _, played in played }
            .onAppear {
                isOnScreen = true
                Self.storage.hasSeenWelcome = false
                if !isPlaying { isPlaying = Self.playsIntro }
            }
            .onDisappear { isOnScreen = false }
            .onChange(of: isPlaying) { _, playing in
                // 看完、按 Esc、旁白的退出手势都算过了；窗口中途关掉不算，下次从头放。
                // 不看库记没记“看过”：开头 1.5 秒里按 Esc 它停了却不记，会卡在这一页。
                if !playing, isOnScreen { finish() }
            }
            .task {
                // 前面 1.5 秒是标志在开屏底色上，等画面转暗了再出“跳过”。
                try? await Task.sleep(for: .seconds(reduceMotion ? 0.3 : 1.9))
                showsSkip = true
                try? await Task.sleep(for: .seconds(1.6))
                isCovered = true
            }
    }

    /// 开场底下垫的一层：页面底色，正中一颗静止的标志，和登录页接手的第一帧一样。
    /// 减弱动态效果时登录页不从正中接手，这里也就不放标志。
    private func resting(showsMark: Bool) -> some View {
        ZStack {
            Color.beamChatBackground
            if showsMark, !reduceMotion {
                let side = WelcomeMark.side(in: windowSize)
                Image("WelcomeMark")
                    .resizable()
                    .frame(width: side, height: side)
            }
        }
        .accessibilityHidden(true)
    }

    private var skipButton: some View {
        Button("跳过") { skip() }
            .foregroundStyle(.white)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            // 欢迎页一直是深色画面，不跟系统外观走。
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .accessibilityIdentifier("welcome-skip")
    }

    private func skip() {
        guard !isLeaving else { return }
        withAnimation(Motion.launch(reduceMotion)) {
            isLeaving = true
        } completion: {
            finish()
        }
    }

    private func finish() {
        guard !hasContinued else { return }
        hasContinued = true
        onContinue(WelcomeMark.side(in: windowSize))
    }

    // MARK: 内容

    /// 库在标志化开之前就记“看过”，所以不能和 `seenKey` 用同一个，不然最后一段还没放完就切走了。
    private static let playedKey = "welcomeIntroPlayed"
    private static let storage = GlassIntroStorage(key: playedKey)

    /// 跑单元测试时 App 只当宿主，不放开场，免得占着主线程和显卡。
    private static var playsIntro: Bool {
        #if DEBUG
        !UITestLaunch.isUnitTest
        #else
        true
        #endif
    }

    /// 散开的符号会被描成玻璃，等于改了形状：只能用苹果没有限制用途的（`WelcomeTests` 对着系统名单核对）。
    static let fileSymbols = [
        "photo.fill", "doc.fill", "music.note", "film.fill", "folder.fill",
        "waveform", "paperclip", "camera.fill", "doc.text.fill", "play.rectangle.fill",
        "archivebox.fill", "mic.fill", "bubble.left.fill", "person.2.fill", "heart.fill", "star.fill",
    ]
    /// 手机 → 加密 → 电脑。这几个原样画在玻璃上，不改形状。下一页掉下来的也是它们。
    static let deviceSymbols = ["iphone", "lock.fill", "laptopcomputer"]
    static let lockSymbols = ["lock.fill", "checkmark"]

    /// 每页的光用库给这一页配的，跟着画面一起变。
    private static let intro = GlassIntro(
        appName: "Beam",
        mark: WelcomeMark.glass,
        pages: [
            .greeting("欢迎使用 Beam", message: "和在意的人安心聊天。"),
            .mark("端到端加密", message: "消息和文件，只有你和对方能看到。"),
            .symbols("什么都能发", message: "照片、视频、文件，选好就发。", symbols: fileSymbols),
            .scene("原画质，不压缩", message: "收到的和你发的一模一样。拖一下，转着看看。"),
            .graph("手机电脑互通", message: "自己的手机和电脑之间，随手互传。", graph: .chain(deviceSymbols)),
            .physics("消息稳稳送到", message: "对方不在线也没关系，上线就能收到。", nodes: deviceSymbols),
            .icon("聊天可以上锁", message: "在“我”里打开，看聊天前先验证面容或指纹。",
                  symbol: lockSymbols[0], badge: lockSymbols[1]),
        ],
        finale: [String(localized: "欢迎来到"), "Beam"],
        startTitle: Text("准备好了"),
        startButton: Text("开始"),
        continueButton: Text("继续"),
        showsSkipButton: false,
        background: .beamChatBackground,
        welcome: .everyLaunch,
        storage: storage
    )
}

/// 欢迎页用的 Beam 标志：彩色的是从图标抠出来的 `WelcomeMark`（和开屏标志同一裁切，`scripts/launch-logo.py`），
/// 玻璃的是下面照着它描的轮廓。坐标都是标志方框里的比例，换了图标要跟着改。
enum WelcomeMark {
    /// 标志方框的边长。和 GlassIntroKit 0.2.0 的 `OpeningStage.markDimension` 一样算，升级时核对。
    static func side(in window: CGSize) -> CGFloat {
        min(200, max(min(window.width, window.height), 1) * 0.45)
    }

    /// 库要一个圆的主体（写字、收成一滴玻璃都用它）：取整个落在气泡里面的最大的正中圆，彩色时被气泡盖住看不见。
    static let bodyRatio: CGFloat = 0.565

    @MainActor static var glass: GlassIntroMark {
        .custom(
            bodyDiameterRatio: bodyRatio,
            bodyColor: Color(red: 0.105, green: 0.526, blue: 0.963),
            light: UnitPoint(x: 0.1825, y: 0.606),
            outline: { rect, opening in outline(in: rect, opening: opening) }
        ) {
            Image("WelcomeMark").resizable()
        }
    }

    /// 玻璃轮廓：`opening` 从 0 到 1，正中的圆舒展成气泡、长出小尾巴，再沿 25.6° 光轴挖出那道光。
    static func outline(in rect: CGRect, opening: CGFloat) -> Path {
        let side = min(rect.width, rect.height)
        let opening = min(max(opening, 0), 1)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (x - 0.5) * side, y: rect.midY + (y - 0.5) * side)
        }
        func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * opening }

        let center = point(mix(0.5, 0.504), mix(0.5, 0.4625))
        let width = mix(bodyRatio, 0.754) * side
        let height = mix(bodyRatio, 0.64) * side
        let bubble = Path(ellipseIn: CGRect(
            x: center.x - width / 2, y: center.y - height / 2, width: width, height: height))
        guard opening > 0.001 else { return bubble }

        // 小尾巴：从气泡里面的一点长出来，一路都连着。
        var tail = Path()
        tail.move(to: point(0.30, 0.62))
        tail.addLine(to: point(0.140, 0.570))
        tail.addLine(to: point(0.192, 0.678))
        tail.addQuadCurve(to: point(0.1235, 0.812), control: point(0.172, 0.762))
        tail.addQuadCurve(to: point(0.140, 0.838), control: point(0.108, 0.840))
        tail.addQuadCurve(to: point(0.310, 0.736), control: point(0.232, 0.822))
        tail.closeSubpath()

        // 光束：从左下的亮点往右上收尖。
        let entry = point(0.1825, 0.606)
        let tip = point(0.80, 0.310)
        let length = hypot(tip.x - entry.x, tip.y - entry.y)
        let along = CGVector(dx: (tip.x - entry.x) / length, dy: (tip.y - entry.y) / length)
        func beamPoint(_ distance: CGFloat, _ offset: CGFloat) -> CGPoint {
            CGPoint(
                x: entry.x + along.dx * length * distance - along.dy * side * offset,
                y: entry.y + along.dy * length * distance + along.dx * side * offset
            )
        }
        var beam = Path()
        beam.move(to: entry)
        beam.addQuadCurve(to: beamPoint(0.34, 0.0285), control: beamPoint(0.05, 0.030))
        beam.addQuadCurve(to: tip, control: beamPoint(0.62, 0.024))
        beam.addQuadCurve(to: beamPoint(0.34, -0.0285), control: beamPoint(0.62, -0.024))
        beam.addQuadCurve(to: entry, control: beamPoint(0.05, -0.030))
        beam.closeSubpath()

        return bubble
            .union(tail.applying(scaling(opening, around: point(0.30, 0.62))))
            .subtracting(beam.applying(scaling(opening, around: entry)))
    }

    private static func scaling(_ scale: CGFloat, around anchor: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: anchor.x, y: anchor.y)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -anchor.x, y: -anchor.y)
    }
}
