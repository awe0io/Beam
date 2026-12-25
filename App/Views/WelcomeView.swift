import GlassIntroKit
import SwiftUI

/// 第一次打开、还没登录时的欢迎页：开屏那颗标志收成笔尖，用液态玻璃写一个“hello”，写完自己往下走
/// （开源的 GlassIntroKit，Jiaxu Li，Apache-2.0；库原来有七页介绍，用户 2026-12-25 定只留写字这一页）。
/// 没有按钮（用户 2026-12-25 定：“你好下面就不要跳过按钮了”），放过一次就不再出现（`hasSeenWelcome`），退出登录后直接进登录页。
///
/// 前后接得上：开屏 `LaunchSplash` 的气泡放大到这里那颗标志的大小；写好的字交给登录页，
/// 登录首屏的粒子就从这几笔的位置散开、聚成标志（`DustArrival.word`）。
struct WelcomeView: View {
    static let seenKey = "hasSeenWelcome"

    /// 放完了。带上这时写出来的字（整个窗口的坐标），减弱动态效果时也一样给。
    let onContinue: (_ word: Path) -> Void

    var body: some View {
        ZStack {
            Color.beamChatBackground
            if Self.playsGreeting {
                GlassGreeting(
                    mark: WelcomeMark.glass, label: Text("欢迎使用 Beam"), onFinish: onContinue)
            }
        }
        .ignoresSafeArea()
    }

    /// 跑单元测试时 App 只当宿主，不放开场，免得占着主线程和显卡。
    private static var playsGreeting: Bool {
        #if DEBUG
        !UITestLaunch.isUnitTest
        #else
        true
        #endif
    }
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
