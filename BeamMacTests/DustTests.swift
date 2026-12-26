import Metal
import SwiftUI
import Testing
@testable import Beam

/// 登录首屏的粒子：和着色器的内存布局对不对得上，粒子撒得对不对，真跑一遍会不会聚成标志。
extension AppTests {
    @MainActor
    @Suite struct DustTests {
        /// `DustShaders.metal` 里三个结构是 5 个、2 个、17 个 float4。
        @Test func layoutMatchesShader() {
            #expect(MemoryLayout<DustGrain>.stride == 80)
            #expect(MemoryLayout<DustSpot>.stride == 32)
            #expect(MemoryLayout<DustStage>.stride == 272)
        }

        @Test func grainsFillTheMark() {
            let grains = DustFigure.grains()
            #expect(grains.count == DustFigure.count)
            let body = grains.filter { $0.home.w == DustGrain.Kind.body.rawValue }
            #expect(body.allSatisfy { abs($0.home.x) < 0.5 && abs($0.home.y) < 0.5 })
            let ys = body.map(\.home.y)
            let height = CGFloat((ys.max() ?? 0) - (ys.min() ?? 0))
            #expect(abs(height - DustFigure.heightRatio) < 0.03)
        }

        /// 换图形时第几颗是什么种类不变，都在方框里，上下大致居中。
        @Test(arguments: DustForm.allCases)
        func everyFormUsesTheSameGrains(form: DustForm) {
            let stars = DustFigure.sky()
            let mark = DustFigure.spots(.mark, stars: stars), spots = DustFigure.spots(form, stars: stars)
            #expect(spots.count == DustFigure.count)
            #expect(spots.map(\.home.w) == mark.map(\.home.w))
            let drawn = spots.filter { $0.home.w != DustGrain.Kind.star.rawValue && $0.home.w != DustGrain.Kind.ray.rawValue }
            #expect(drawn.allSatisfy { abs($0.home.x) < 0.5 && abs($0.home.y) < 0.5 })
            let ys = drawn.map(\.home.y)
            #expect(abs((ys.max() ?? 0) + (ys.min() ?? 0)) < 0.1)
        }

        /// 信封是横的：真的画出来了，不是一块方的。
        @Test func theEnvelopeIsWide() {
            let body = DustFigure.spots(.email, stars: DustFigure.sky()).filter { $0.home.w == DustGrain.Kind.body.rawValue }
            let xs = body.map(\.home.x), ys = body.map(\.home.y)
            #expect(abs((xs.max() ?? 0) - 0.383) < 0.01)
            #expect(abs((ys.max() ?? 0) - 0.267) < 0.01)
        }

        /// 上下不能颠倒，也不能撒到轮廓外面。
        @Test func pointsStayInsideTheWord() {
            var path = Path()
            path.addRect(CGRect(x: 100, y: 200, width: 80, height: 10))
            path.addRect(CGRect(x: 100, y: 200, width: 10, height: 60))
            let points = DustFigure.points(in: path, count: 2000)
            #expect(points.count == 2000)
            let near = path.strokedPath(StrokeStyle(lineWidth: 2)).union(path)
            #expect(points.allSatisfy { near.contains(CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))) })
            #expect(DustFigure.points(in: Path(), count: 10).isEmpty)
        }

        /// 从写好的字出发，几秒后每颗都到了自己在标志里的位置附近。
        @Test func gathersIntoTheMark() async throws {
            guard MTLCreateSystemDefaultDevice() != nil else { return }
            let kit = try #require(DustKit.shared)
            let word = Path(CGRect(x: 60, y: 400, width: 280, height: 80))
            let simulation = try #require(DustSimulation(kit: kit, arrival: .word(word)))
            simulation.size = CGSize(width: 402, height: 874)
            let center = CGPoint(x: 201, y: 312), side: CGFloat = 320
            simulation.aim(at: center, side: side)

            func run(_ frames: Int) throws {
                for _ in 0..<frames {
                    let commands = try #require(kit.queue.makeCommandBuffer())
                    simulation.advance(by: 1 / 60, pixelsPerPoint: 3, palette: DustPalette(), into: commands)
                    commands.commit()
                    commands.waitUntilCompleted()
                    #expect(commands.error == nil)
                }
            }
            func body() -> [DustGrain] {
                let all = simulation.grains.contents().bindMemory(to: DustGrain.self, capacity: simulation.count)
                return (0..<simulation.count).map { all[$0] }.filter { $0.home.w == DustGrain.Kind.body.rawValue }
            }

            try run(1)
            #expect(body().allSatisfy { word.boundingRect.insetBy(dx: -6, dy: -6).contains(CGPoint(x: CGFloat($0.motion.x), y: CGFloat($0.motion.y))) })
            try run(300)
            let frame = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side).insetBy(dx: -20, dy: -20)
            let settled = body()
            #expect(settled.allSatisfy { $0.motion.x.isFinite && $0.motion.y.isFinite })
            #expect(settled.filter { frame.contains(CGPoint(x: CGFloat($0.motion.x), y: CGFloat($0.motion.y))) }.count > settled.count * 98 / 100)

            // 换成信封：同一批粒子流过去，上下各空出一截。
            await simulation.show(.email)
            simulation.nudge()
            simulation.alarm()
            try run(300)
            let half = 0.267 * side + 24
            let moved = body()
            #expect(moved.filter { abs(CGFloat($0.motion.y) - center.y) < half }.count > moved.count * 98 / 100)
        }
    }
}
