import SwiftUI
import Testing
@testable import Beam

/// 欢迎页（GlassIntroKit）：许可带没带，标志的玻璃轮廓对不对。
extension AppTests {
    @Suite struct WelcomeTests {
        /// 许可全文要随 App 带着（“我 → 高级 → 开源致谢 → 许可全文”）。
        @Test func licenseTextIsBundled() throws {
            let url = try #require(Bundle.main.url(forResource: "ThirdPartyLicenses", withExtension: "txt"))
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text.contains("Copyright (c) 2026 Jiaxu Li"))
            #expect(text.contains("END OF TERMS AND CONDITIONS"))
        }

        /// 库从一个正圆开始长；轮廓一开始不是这个圆，画面就会跳。
        @Test func markGrowsFromItsRoundBody() {
            let rect = CGRect(x: 0, y: 0, width: 200, height: 200)
            let diameter = 200 * WelcomeMark.bodyRatio
            let start = WelcomeMark.outline(in: rect, opening: 0).boundingRect
            #expect(abs(start.width - diameter) < 0.5 && abs(start.height - diameter) < 0.5)
            #expect(abs(start.midX - 100) < 0.5 && abs(start.midY - 100) < 0.5)

            var previous = start
            for step in 1...100 {
                let bounds = WelcomeMark.outline(in: rect, opening: CGFloat(step) / 100).boundingRect
                #expect(abs(bounds.minX - previous.minX) < 3 && abs(bounds.maxY - previous.maxY) < 3, "第 \(step) 步跳了")
                previous = bounds
            }
        }

        /// 展开后：气泡里是实的，小尾巴连着，光束那道是空的。
        @Test func openMarkHasTailAndBeam() {
            let mark = WelcomeMark.outline(in: CGRect(x: 0, y: 0, width: 200, height: 200), opening: 1)
            #expect(mark.contains(CGPoint(x: 100, y: 60)))
            #expect(mark.contains(CGPoint(x: 32, y: 155)))
            #expect(!mark.contains(CGPoint(x: 78, y: 101)))
        }
    }
}
