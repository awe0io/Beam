import SwiftUI

// MARK: - Beam 品牌标志（气泡 + 25.6° 折射光束）

/// Beam 品牌标志：拆成“无光蓝宝石气泡”与“内部折射光束”两层，配合 25.6° 光轴上的入射细线与出射散射光。
///
/// 动画只表达真实状态，不做空闲常驻循环（`TimelineView` 在静止和减弱动态效果时完全暂停）：
/// - 开场 / 进首屏：一束细光从左下 25.6° 射入气泡左下亮点，点亮内部折射并从右上透出，气泡顺势轻弹。
/// - 过一步：一道短促脉冲沿光轴穿过顶栏信标。
/// - 等服务器：折射光束在气泡内平稳往返巡航，收到回应即填满停稳。
/// - 没过校验：光在入口边缘被挡回，气泡轻微摇头。
struct BrandMarkView: View {
    let size: CGFloat
    var isWorking = false
    var strikeTrigger = 0
    var deflectTrigger = 0
    /// 从系统开屏原位接手时，先把原有的静态光束往前收走再重新射入。
    var clearsBeforeFirstStrike = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private enum EventKind {
        case ignition(clearFirst: Bool)
        case pulse
        case deflect
    }

    private struct ActiveEvent {
        let kind: EventKind
        let start: Date
        let duration: TimeInterval
    }

    @State private var activeEvent: ActiveEvent?
    @State private var isAnimatingEvent = false
    @State private var stopTask: Task<Void, Never>?
    @State private var hasPlayedEntrance = false

    /// 25.6° 光轴在标志方框 [0, 1]×[0, 1] 里的投影区间 s ∈ [-0.15, 0.85]（跨度恰好为 1）。
    private static let maskStart = UnitPoint(x: 0.0472, y: 0.6711)
    private static let maskEnd = UnitPoint(x: 0.9490, y: 0.2390)

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || (!isWorking && !isAnimatingEvent))) { context in
            let sample = evaluate(at: context.date)
            ZStack {
                Image("BrandBody")
                    .resizable()
                    .scaledToFit()
                beamLayer(for: sample)
            }
            .frame(width: size, height: size)
            .scaleEffect(x: sample.scaleX, y: sample.scaleY)
            .rotationEffect(.degrees(sample.rotation))
            .offset(x: sample.offsetX, y: sample.offsetY)
            .overlay {
                if size >= 80, !reduceMotion, sample.hasExteriorRays {
                    exteriorRays(for: sample)
                        .frame(width: size * 2.5, height: size * 2.5)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onAppear {
            guard !hasPlayedEntrance else { return }
            hasPlayedEntrance = true
            trigger(.ignition(clearFirst: clearsBeforeFirstStrike), duration: clearsBeforeFirstStrike ? 0.95 : 0.72)
        }
        .onChange(of: strikeTrigger) { old, new in
            guard new > old else { return }
            trigger(.pulse, duration: 0.44)
        }
        .onChange(of: deflectTrigger) { old, new in
            guard new > old else { return }
            trigger(.deflect, duration: 0.52)
        }
        .onDisappear {
            stopTask?.cancel()
            stopTask = nil
        }
    }

    @ViewBuilder
    private func beamLayer(for sample: Sample) -> some View {
        if sample.innerOpacity <= 0.005 {
            EmptyView()
        } else if sample.isFullBeam {
            Image("BrandBeam")
                .resizable()
                .scaledToFit()
                .opacity(min(1, sample.innerOpacity))
                .brightness(sample.extraBrightness)
        } else {
            Image("BrandBeam")
                .resizable()
                .scaledToFit()
                .brightness(sample.extraBrightness)
                .opacity(min(1, sample.innerOpacity))
                .mask {
                    LinearGradient(
                        stops: Self.maskStops(tail: sample.tail, head: sample.head),
                        startPoint: Self.maskStart,
                        endPoint: Self.maskEnd
                    )
                }
        }
    }

    private func trigger(_ kind: EventKind, duration: TimeInterval) {
        guard !reduceMotion else {
            stopTask?.cancel()
            activeEvent = nil
            isAnimatingEvent = false
            return
        }
        stopTask?.cancel()
        activeEvent = ActiveEvent(kind: kind, start: .now, duration: duration)
        isAnimatingEvent = true
        stopTask = Task {
            try? await Task.sleep(for: .seconds(duration + 0.05))
            guard !Task.isCancelled else { return }
            isAnimatingEvent = false
            activeEvent = nil
        }
    }

    // MARK: 采样曲线

    private struct Sample {
        var tail: Double = -0.35
        var head: Double = 1.15
        var innerOpacity: Double = 1
        var extraBrightness: Double = 0
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        var offsetX: CGFloat = 0
        var offsetY: CGFloat = 0
        var rotation: Double = 0

        // 外部光线（单位：size 的倍数，沿 25.6° 光轴，左下入射点为 0）
        var inTail: Double = 0
        var inHead: Double = 0
        var inPower: Double = 0
        var outTail: Double = 0
        var outHead: Double = 0
        var outPower: Double = 0
        var flashPower: Double = 0

        var isFullBeam: Bool { tail <= -0.25 && head >= 1.0 }
        var hasExteriorRays: Bool { inPower > 0.01 || outPower > 0.01 || flashPower > 0.01 }
    }

    private func evaluate(at date: Date) -> Sample {
        var s = Sample()
        guard !reduceMotion else { return s }

        if isWorking {
            // 等服务器：光束包在气泡内部沿光轴平稳巡航（0.82 秒一趟）
            let t = date.timeIntervalSinceReferenceDate
            let phase = (t.truncatingRemainder(dividingBy: 0.82)) / 0.82
            let center = -0.22 + 1.14 * phase
            s.tail = center - 0.24
            s.head = center + 0.16
            s.innerOpacity = 0.92
            s.extraBrightness = 0.05
            return s
        }

        guard let event = activeEvent else { return s }
        let elapsed = date.timeIntervalSince(event.start)
        guard elapsed >= 0, elapsed <= event.duration + 0.04 else { return s }

        switch event.kind {
        case .ignition(let clearFirst):
            let hit: Double = clearFirst ? 0.34 : 0.14
            if clearFirst, elapsed < hit {
                // 先把开屏原有的静态光束顺着光轴收出去
                let p = Self.smooth(elapsed, from: 0.04, duration: 0.22)
                s.tail = -0.25 + 1.25 * p
                s.head = 1.10
            } else if elapsed < hit {
                s.innerOpacity = 0
            }

            let u = elapsed - hit
            // 左下射入的细光线
            let lead = 0.20
            if u > -lead, u < 0.24 {
                if u < 0 {
                    let k = pow(Self.clamp((u + lead) / lead), 1.25)
                    s.inHead = -1.15 * (1 - k)
                    s.inTail = -1.95 + 0.95 * Self.clamp((u + lead) / lead)
                } else {
                    s.inHead = 0
                    s.inTail = -1.0 * (1 - Self.easeOut(u, from: 0, duration: 0.22))
                }
                s.inPower = 1 - Self.smooth(u, from: 0.12, duration: 0.12)
            }

            // 命中亮点：内部折射铺开 + 气泡沿光轴微弹 + 右上透出散射光
            if u >= 0 {
                s.tail = -0.35
                s.head = -0.02 + 1.12 * Self.easeOut(u, from: 0, duration: 0.18)
                s.innerOpacity = 1
                let kick = CGFloat(exp(-u * 8.5) * sin(u * 25))
                let scaleAmp: CGFloat = size >= 80 ? 0.048 : 0.03
                s.scaleX = 1 + scaleAmp * kick
                s.scaleY = 1 - scaleAmp * 0.88 * kick
                let shift: CGFloat = (size >= 80 ? 4.2 : 1.5) * kick
                s.offsetX = shift * 0.90
                s.offsetY = -shift * 0.43
                s.extraBrightness = 0.16 * exp(-u * 5.5)
                s.flashPower = exp(-u * 11) * (u < 0.28 ? 1 : 0)

                if u > 0.05, u < 0.52 {
                    s.outHead = 0.60 + 1.25 * Self.easeOut(u, from: 0.05, duration: 0.26)
                    s.outTail = 0.58 + 1.30 * Self.smooth(u, from: 0.14, duration: 0.34)
                    s.outPower = (1 - Self.smooth(u, from: 0.28, duration: 0.24)) * 0.95
                }
            }

        case .pulse:
            // 过一步：一道高亮光脉冲穿过气泡后回到常亮
            let p = Self.easeOut(elapsed, from: 0, duration: 0.26)
            s.tail = -0.35
            s.head = 0.05 + 1.10 * p
            let kick = CGFloat(exp(-elapsed * 10) * sin(elapsed * 26))
            s.scaleX = 1 + 0.032 * kick
            s.scaleY = 1 - 0.028 * kick
            s.extraBrightness = 0.18 * exp(-elapsed * 6)

        case .deflect:
            // 校验没过：光在左下入口边缘闪一下被挡回，气泡轻晃
            let u = elapsed
            if u < 0.26 {
                s.tail = -0.20
                s.head = -0.02 + 0.18 * Self.easeOut(u, from: 0, duration: 0.08)
                    - 0.24 * Self.smooth(u, from: 0.10, duration: 0.16)
            } else {
                s.tail = -0.35
                s.head = -0.15 + 1.30 * Self.smooth(u, from: 0.24, duration: 0.24)
            }
            let shake = exp(-u * 7.5) * sin(u * 34)
            s.offsetX = -(size >= 80 ? 6 : 3) * CGFloat(shake)
            s.rotation = 3.6 * shake
        }

        return s
    }

    // MARK: 外部光束绘制

    private func exteriorRays(for sample: Sample) -> some View {
        let isDark = colorScheme == .dark
        return Canvas { context, canvasSize in
            let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let node = CGPoint(
                x: center.x + (0.1825 - 0.5) * size,
                y: center.y + (0.60625 - 0.5) * size
            )
            context.translateBy(x: node.x, y: node.y)
            context.rotate(by: .degrees(-25.6))

            let coreColor = isDark
                ? Color(red: 0.84, green: 0.96, blue: 1.0)
                : Color(red: 0.10, green: 0.52, blue: 1.0)
            let glowColor = isDark
                ? Color(red: 0.20, green: 0.58, blue: 1.0)
                : Color(red: 0.38, green: 0.72, blue: 1.0)

            // 1. 左下射入的细光束（x: inTail*size ... inHead*size <= 0）
            if sample.inPower > 0.01, sample.inHead > sample.inTail {
                let x0 = CGFloat(sample.inTail) * size
                let x1 = min(0, CGFloat(sample.inHead) * size)
                if x1 > x0 + 1 {
                    let glowPath = Self.taperedBeam(x0: x0, x1: x1, halfStart: 1.5, halfEnd: 5.5)
                    context.fill(
                        glowPath,
                        with: .linearGradient(
                            Gradient(colors: [.clear, glowColor.opacity(0.36 * sample.inPower)]),
                            startPoint: CGPoint(x: x0, y: 0),
                            endPoint: CGPoint(x: x1, y: 0)
                        )
                    )
                    let corePath = Self.taperedBeam(x0: x0, x1: x1, halfStart: 0.4, halfEnd: 1.45)
                    context.fill(
                        corePath,
                        with: .linearGradient(
                            Gradient(colors: [.clear, coreColor.opacity(0.95 * sample.inPower)]),
                            startPoint: CGPoint(x: x0, y: 0),
                            endPoint: CGPoint(x: x1, y: 0)
                        )
                    )
                }
            }

            // 2. 入口亮点微闪
            if sample.flashPower > 0.01 {
                let r = size * 0.11
                let rect = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
                context.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(
                        Gradient(colors: [
                            coreColor.opacity((isDark ? 0.75 : 0.55) * sample.flashPower),
                            glowColor.opacity(0.22 * sample.flashPower),
                            .clear,
                        ]),
                        center: .zero,
                        startRadius: 0,
                        endRadius: r
                    )
                )
            }

            // 3. 右上穿出散开的折射光（x: outTail*size ... outHead*size >= 0.58*size）
            if sample.outPower > 0.01, sample.outHead > sample.outTail {
                let exitX = 0.59 * size
                let x0 = max(exitX, CGFloat(sample.outTail) * size)
                let x1 = CGFloat(sample.outHead) * size
                if x1 > x0 + 2 {
                    let h0 = size * 0.036 + (x0 - exitX) * 0.06
                    let h1 = size * 0.036 + (x1 - exitX) * 0.095
                    let cone = Self.taperedBeam(x0: x0, x1: x1, halfStart: h0, halfEnd: h1)
                    context.fill(
                        cone,
                        with: .linearGradient(
                            Gradient(stops: [
                                .init(color: glowColor.opacity(0.0), location: 0),
                                .init(color: coreColor.opacity((isDark ? 0.52 : 0.40) * sample.outPower), location: 0.25),
                                .init(color: glowColor.opacity((isDark ? 0.22 : 0.18) * sample.outPower), location: 0.7),
                                .init(color: .clear, location: 1),
                            ]),
                            startPoint: CGPoint(x: x0, y: 0),
                            endPoint: CGPoint(x: x1, y: 0)
                        )
                    )
                }
            }
        }
        .blendMode(isDark ? .plusLighter : .normal)
    }

    private static func taperedBeam(x0: CGFloat, x1: CGFloat, halfStart: CGFloat, halfEnd: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: x0, y: -halfStart))
        path.addLine(to: CGPoint(x: x1, y: -halfEnd))
        path.addQuadCurve(to: CGPoint(x: x1, y: halfEnd), control: CGPoint(x: x1 + halfEnd * 0.8, y: 0))
        path.addLine(to: CGPoint(x: x0, y: halfStart))
        path.addQuadCurve(to: CGPoint(x: x0, y: -halfStart), control: CGPoint(x: x0 - halfStart * 0.6, y: 0))
        path.closeSubpath()
        return path
    }

    /// 均匀采样 16 个单调递增的渐变节点，避免重合节点在 CoreAnimation 下的边界抖动。
    private static func maskStops(tail: Double, head: Double) -> [Gradient.Stop] {
        let gTail = tail + 0.15
        let gHead = head + 0.15
        let steps = 15
        return (0...steps).map { index in
            let g = Double(index) / Double(steps)
            let rise = smooth(g, from: gTail, duration: 0.15)
            let fall = 1 - smooth(g, from: gHead - 0.10, duration: 0.10)
            let alpha = max(0, min(1, rise * fall))
            return Gradient.Stop(color: .white.opacity(alpha), location: g)
        }
    }

    fileprivate static func clamp(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double {
        max(a, min(b, x))
    }

    fileprivate static func smooth(_ t: Double, from t0: Double, duration: Double) -> Double {
        let x = clamp((t - t0) / max(duration, 1e-4))
        return x * x * (3 - 2 * x)
    }

    fileprivate static func easeOut(_ t: Double, from t0: Double, duration: Double) -> Double {
        let x = clamp((t - t0) / max(duration, 1e-4))
        return 1 - pow(1 - x, 3)
    }
}

// MARK: - 输入框底部的光束导轨

/// 嵌在输入框底边的光束导轨：把品牌标志里的那束光拉平，跟着输入和校验状态实时响应。
///
/// - 输入时：光束按进度铺展，每次按键前端微亮一下；格式合格即铺满锁定。
/// - 等服务器：一团聚焦光束在导轨里平稳往返（不循环空转，一有结果即停）。
/// - 报错时：光束染成危险红并弹回，用户一改字马上恢复蓝色。
struct BeamConduitBar: View {
    let progress: Double
    let isValid: Bool
    let isWorking: Bool
    let hasError: Bool
    let typingTrigger: Int
    let advanceTrigger: Int
    let errorTrigger: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private enum BurstKind { case keystroke, advance, rebound }

    @State private var burst: (kind: BurstKind, start: Date, duration: TimeInterval)?
    @State private var isBursting = false
    @State private var burstTask: Task<Void, Never>?
    @State private var displayedProgress: Double = 0

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || (!isWorking && !isBursting))) { context in
            Canvas { graphics, size in
                drawConduit(in: &graphics, size: size, date: context.date)
            }
        }
        .frame(height: 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { displayedProgress = progress }
        .onChange(of: progress) { _, newValue in
            withAnimation(Motion.snappy(reduceMotion)) {
                displayedProgress = newValue
            }
        }
        .onChange(of: typingTrigger) { old, new in
            guard new > old else { return }
            startBurst(.keystroke, duration: 0.28)
        }
        .onChange(of: advanceTrigger) { old, new in
            guard new > old else { return }
            startBurst(.advance, duration: 0.36)
        }
        .onChange(of: errorTrigger) { old, new in
            guard new > old else { return }
            startBurst(.rebound, duration: 0.42)
        }
        .onDisappear {
            burstTask?.cancel()
            burstTask = nil
        }
    }

    private func startBurst(_ kind: BurstKind, duration: TimeInterval) {
        guard !reduceMotion else { return }
        burstTask?.cancel()
        burst = (kind, .now, duration)
        isBursting = true
        burstTask = Task {
            try? await Task.sleep(for: .seconds(duration + 0.04))
            guard !Task.isCancelled else { return }
            isBursting = false
            burst = nil
        }
    }

    private func drawConduit(in context: inout GraphicsContext, size: CGSize, date: Date) {
        let width = size.width
        guard width > 4 else { return }
        let isDark = colorScheme == .dark
        let barHeight: CGFloat = 2.5
        let y = size.height - barHeight

        // 底轨
        let trackRect = CGRect(x: 0, y: size.height - 1.5, width: width, height: 1.5)
        context.fill(Path(trackRect), with: .color(Color.beamSeparator.opacity(isDark ? 0.85 : 1)))

        let coreBlue = isDark
            ? Color(red: 0.32, green: 0.72, blue: 1.0)
            : Color(red: 0.04, green: 0.48, blue: 1.0)
        let tipBlue = isDark
            ? Color(red: 0.86, green: 0.96, blue: 1.0)
            : Color(red: 0.38, green: 0.74, blue: 1.0)
        let danger = Color.beamDanger

        // 减弱动态效果：只画静态进度或状态色，不跑动、不闪烁
        if reduceMotion {
            let fillRatio = hasError ? 1.0 : (isWorking ? 1.0 : max(0, min(1, displayedProgress)))
            guard fillRatio > 0.01 else { return }
            let tone = hasError ? danger : Color.accentColor
            let rect = CGRect(x: 0, y: y, width: width * CGFloat(fillRatio), height: barHeight)
            context.fill(Path(rect), with: .color(tone))
            return
        }

        // 1. 等服务器：聚焦光团在导轨里往返巡航
        if isWorking {
            let t = date.timeIntervalSinceReferenceDate
            let phase = CGFloat(0.5 - 0.5 * cos(t * .pi / 0.52))
            let span = max(64, width * 0.36)
            let center = span * 0.35 + (width - span * 0.7) * phase
            let x0 = max(0, center - span * 0.5)
            let x1 = min(width, center + span * 0.5)
            guard x1 > x0 + 2 else { return }

            let glowRect = CGRect(x: x0, y: size.height - 8, width: x1 - x0, height: 8)
            context.fill(
                Path(glowRect),
                with: .linearGradient(
                    Gradient(colors: [.clear, coreBlue.opacity(isDark ? 0.34 : 0.22), .clear]),
                    startPoint: CGPoint(x: x0, y: y),
                    endPoint: CGPoint(x: x1, y: y)
                )
            )
            let barRect = CGRect(x: x0, y: y, width: x1 - x0, height: barHeight)
            context.fill(
                Path(barRect),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: coreBlue, location: 0.3),
                        .init(color: tipBlue, location: 0.5),
                        .init(color: coreBlue, location: 0.7),
                        .init(color: .clear, location: 1),
                    ]),
                    startPoint: CGPoint(x: x0, y: y),
                    endPoint: CGPoint(x: x1, y: y)
                )
            )
            return
        }

        // 2. 报错回弹：整条染成红色，亮点弹回左端后保持清晰红线提醒
        if hasError {
            var rebound: CGFloat = 1.0
            if let burst, burst.kind == .rebound {
                let u = max(0, date.timeIntervalSince(burst.start))
                rebound = CGFloat(1 - 0.12 * exp(-u * 6) * sin(u * 20))
            }
            let w = min(width, max(24, width * rebound))
            let glowRect = CGRect(x: 0, y: size.height - 7, width: w, height: 7)
            // 底晕往上化开，不留一条硬边。
            context.fill(
                Path(glowRect),
                with: .linearGradient(
                    Gradient(colors: [.clear, danger.opacity(isDark ? 0.4 : 0.26)]),
                    startPoint: CGPoint(x: 0, y: glowRect.minY),
                    endPoint: CGPoint(x: 0, y: glowRect.maxY)
                )
            )
            let barRect = CGRect(x: 0, y: y, width: w, height: barHeight)
            context.fill(Path(barRect), with: .color(danger))
            return
        }

        // 3. 过一步发射脉冲或正常输入充能
        var spark: Double = 0
        if let burst {
            let u = max(0, date.timeIntervalSince(burst.start))
            switch burst.kind {
            case .keystroke:
                spark = exp(-u * 10)
            case .advance:
                let sweep = BrandMarkView.easeOut(u, from: 0, duration: 0.26)
                let head = width * CGFloat(0.25 + 0.9 * sweep)
                let tail = width * CGFloat(max(0, sweep - 0.35))
                if head > tail + 2, tail < width {
                    let x0 = max(0, tail)
                    let x1 = min(width, head)
                    let rect = CGRect(x: x0, y: y, width: x1 - x0, height: barHeight + 0.5)
                    context.fill(
                        Path(rect),
                        with: .linearGradient(
                            Gradient(colors: [.clear, coreBlue, tipBlue]),
                            startPoint: CGPoint(x: x0, y: y),
                            endPoint: CGPoint(x: x1, y: y)
                        )
                    )
                    return
                }
            case .rebound:
                break
            }
        }

        let clamped = CGFloat(max(0, min(1, displayedProgress)))
        guard clamped > 0.005 else { return }
        let litWidth = max(8, width * clamped)

        // 柔和底晕
        let glowAlpha = (isDark ? 0.24 : 0.15) + 0.16 * spark
        let glowRect = CGRect(x: 0, y: size.height - 7, width: litWidth, height: 7)
        context.fill(
            Path(glowRect),
            with: .linearGradient(
                Gradient(colors: [.clear, coreBlue.opacity(glowAlpha * 1.5)]),
                startPoint: CGPoint(x: 0, y: glowRect.minY),
                endPoint: CGPoint(x: 0, y: glowRect.maxY)
            )
        )

        // 主光芯
        let barRect = CGRect(x: 0, y: y, width: litWidth, height: barHeight)
        context.fill(
            Path(barRect),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: coreBlue.opacity(isValid ? 0.92 : 0.72), location: 0),
                    .init(color: coreBlue, location: 0.78),
                    .init(color: spark > 0.05 ? tipBlue : coreBlue, location: 1),
                ]),
                startPoint: CGPoint(x: 0, y: y),
                endPoint: CGPoint(x: litWidth, y: y)
            )
        )

        // 前端焦点亮斑
        if !isValid || spark > 0.05 {
            let radius: CGFloat = 14 + CGFloat(spark) * 12
            let x0 = max(0, litWidth - radius)
            let x1 = min(width, litWidth + 4)
            if x1 > x0 {
                let tipRect = CGRect(x: x0, y: y - 0.5, width: x1 - x0, height: barHeight + 1)
                context.fill(
                    Path(tipRect),
                    with: .linearGradient(
                        Gradient(colors: [.clear, tipBlue.opacity(0.65 + 0.35 * spark)]),
                        startPoint: CGPoint(x: x0, y: y),
                        endPoint: CGPoint(x: litWidth, y: y)
                    )
                )
            }
        }
    }
}
