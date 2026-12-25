import CoreGraphics
import SwiftUI

/// 一颗粒子，和 `DustShaders.metal` 的 `Grain` 逐个字段对应（都用 `SIMD4<Float>`，两边不会差对齐）。
struct DustGrain {
    /// 在标志里的位置（边长的比例，中心为 0）x、y、z；w 是种类。
    var home: SIMD4<Float>
    /// 直径（pt）、亮度、色阶（0 深 → 1 光束的颜色）、在光束上的位置。
    var look: SIMD4<Float>
    /// 两个 0–1 的随机数。
    var seed: SIMD4<Float>
    /// 位置、速度。
    var motion = SIMD4<Float>()
    /// 着色器写的：这一帧画在哪、多大、多亮。
    var shown = SIMD4<Float>()

    enum Kind: Float {
        case body = 0, ray, loose, star
    }
}

/// 粒子能拼成的图形：首屏是标志，填写页每一步一个（用户 2026-12-25 选的）。
enum DustForm: CaseIterable {
    case mark
    /// 信封、纸飞机、锁、钥匙、人像、票、地球。
    case email, code, password, newPassword, person, invite, server
}

/// 一颗粒子在某个图形里的位置和样子，和 `DustShaders.metal` 的 `Spot` 对应。
/// 换图形时粒子还是那些粒子，只是照着另一份 `DustSpot` 走。
struct DustSpot {
    /// 同 `DustGrain.home`、`DustGrain.look`。
    var home: SIMD4<Float>
    var look: SIMD4<Float>
}

/// 把图形拆成粒子：描边密、里面疏、光束（别的图形里是那几道亮线）最亮，外加一点飘散的尘和背景星星。
/// 坐标照标志方框 480×480 的图（`BrandBody`、`LaunchLogo` 同一裁切），粒子和图能叠上；换了图标要跟着改。
/// 每个图形里第几颗是什么种类都一样，换图形时描边的还是描边，光束的还是光束。
enum DustFigure {
    static let edge = 3600, fill = 8200, ray = 1900, loose = 420, stars = 220
    static let count = edge + fill + ray + loose + stars

    /// 标志图形的高（气泡顶到尾巴尖）占方框边长的多少，别的图形也差不多高。
    static let heightRatio: CGFloat = 0.7

    /// 标志的一份粒子，还没摆到屏幕上。
    static func grains() -> [DustGrain] {
        spots(.mark, stars: sky()).map {
            DustGrain(home: $0.home, look: $0.look, seed: SIMD4(random(), random(), 0, 0))
        }
    }

    /// `form` 的每颗粒子该在哪。`stars` 是背景星星，换图形时它们不动，每个图形用同一批。
    static func spots(_ form: DustForm, stars: [DustSpot]) -> [DustSpot] {
        let drawing = DustDrawing(form)
        let mask = DustMask(width: 480, height: 480, draw: drawing.body)
        let inside = mask.pixels(), rim = mask.rim(3)
        let lines = form == .mark ? [] : DustMask(width: 480, height: 480, draw: drawing.light).pixels()
        guard !inside.isEmpty, !rim.isEmpty, form == .mark || !lines.isEmpty else { return [] }

        func grain(from pixels: [SIMD2<Float>], glow: Float, kind: DustGrain.Kind) -> DustSpot {
            let at = pixels[Int.random(in: 0..<pixels.count)] + SIMD2(random(), random())
            let z: Float
            if form == .mark {
                let rx = (at.x - 242) / 181, ry = (at.y - 222) / 153
                let r = min(1, rx * rx + ry * ry)
                // 中间厚、边上薄，转起来才有立体感。
                z = (Bool.random() ? 1 : -1) * (1 - r).squareRoot() * 95 + random(-8...8)
            } else {
                // 别的图形是一块厚片，转起来看得出是什么。
                z = random(-22...22)
            }
            let dx = at.x - 196, dy = at.y - 160
            let lit = max(0, 1 - (dx * dx + dy * dy).squareRoot() / 210)
            return DustSpot(
                home: home(at.x, at.y, z, kind),
                look: SIMD4(0.95 + cube(random()) * 1.1, glow * random(0.55...1.35), min(0.62, 0.1 + 0.5 * lit + random(0...0.16)), -9))
        }

        /// 标志：左下一根细针射进气泡，进来以后散开、变淡。
        func beam() -> DustSpot {
            let t = pow(random(), 0.82)
            let along = -78 + t * 330
            let width: Float = along < 0 ? 1.2 : 2.5 + 19 * along / 252
            let off = (random() + random() + random() - 1.5) / 1.5 * width
            let angle: Float = 25.6 * .pi / 180
            let glow: Float = along < 0 ? 0.8 : 1.2 * pow(1 - t, 0.8) + 0.04
            return DustSpot(
                home: home(84 + cos(angle) * along + sin(angle) * off, 292 - sin(angle) * along + cos(angle) * off, random(-7...7), .ray),
                look: SIMD4(1 + cube(random()) * 1.3, glow * random(0.6...1.3), random(0.8...1), t))
        }

        /// 别的图形：浮在表面的几道亮线，光从左跑到右。
        let left = lines.map(\.x).min() ?? 0, right = lines.map(\.x).max() ?? 1
        func line() -> DustSpot {
            let at = lines[Int.random(in: 0..<lines.count)] + SIMD2(random(), random())
            return DustSpot(
                home: home(at.x, at.y, random(26...34), .ray),
                look: SIMD4(1 + cube(random()) * 1.2, 0.95 * random(0.6...1.3), random(0.8...1), (at.x - left) / max(right - left, 1)))
        }

        let glow: Float = form == .mark ? 0.62 : 0.5
        var spots: [DustSpot] = []
        spots.reserveCapacity(count)
        for _ in 0..<edge { spots.append(grain(from: rim, glow: 0.8, kind: .body)) }
        for _ in 0..<fill { spots.append(grain(from: inside, glow: glow, kind: .body)) }
        for _ in 0..<ray { spots.append(form == .mark ? beam() : line()) }
        for _ in 0..<loose { spots.append(grain(from: inside, glow: 0.62, kind: .loose)) }
        return spots + stars
    }

    static func sky() -> [DustSpot] {
        (0..<stars).map { _ in
            let near = pow(random(), 2.2)
            return DustSpot(
                home: SIMD4(random(), random(), near, DustGrain.Kind.star.rawValue),
                look: SIMD4(0.9 + 1.7 * near, 0.22 + 0.5 * near, 0.55 + 0.4 * near, -9))
        }
    }

    private static func random(_ range: ClosedRange<Float> = 0...1) -> Float { .random(in: range) }
    private static func cube(_ x: Float) -> Float { x * x * x }
    private static func home(_ x: Float, _ y: Float, _ z: Float, _ kind: DustGrain.Kind) -> SIMD4<Float> {
        SIMD4((x - 240) / 480, (y - 240) / 480, z / 480, kind.rawValue)
    }

    /// 一段轮廓里随机撒 `count` 个点：玻璃写的字化成粒子时，粒子从这些位置出发。
    static func points(in path: Path, count: Int) -> [SIMD2<Float>] {
        let box = path.boundingRect.insetBy(dx: -2, dy: -2)
        guard !path.isEmpty, box.width.isFinite, box.height.isFinite, box.width < 4000, box.height < 4000 else { return [] }
        let scale: CGFloat = 2
        let mask = DustMask(width: Int(box.width * scale), height: Int(box.height * scale)) { context in
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.addPath(path.cgPath)
            context.fillPath()
        }
        let pixels = mask.pixels()
        guard !pixels.isEmpty else { return [] }
        let origin = SIMD2(Float(box.minX), Float(box.minY))
        return (0..<count).map { _ in
            let pixel = pixels[Int.random(in: 0..<pixels.count)] + SIMD2(.random(in: 0...1), .random(in: 0...1))
            return origin + pixel / Float(scale)
        }
    }
}

/// 每个图形怎么画：`body` 是整块，`light` 是上面几道亮线（标志的光束另外算，没有）。480×480，从左上角往下数。
struct DustDrawing {
    let form: DustForm

    init(_ form: DustForm) { self.form = form }

    func body(_ context: CGContext) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch form {
        case .mark:
            context.fillEllipse(in: CGRect(x: 61, y: 69, width: 362, height: 306))
            let tail = CGMutablePath()
            tail.move(to: CGPoint(x: 92, y: 316))
            tail.addQuadCurve(to: CGPoint(x: 59, y: 393), control: CGPoint(x: 88, y: 360))
            tail.addQuadCurve(to: CGPoint(x: 67, y: 403), control: CGPoint(x: 55, y: 405))
            tail.addQuadCurve(to: CGPoint(x: 152, y: 348), control: CGPoint(x: 118, y: 392))
            tail.closeSubpath()
            fill(tail, context)
        case .email:
            fill(rounded(56, 118, 368, 250, 46), context)
        case .code:
            let plane = path([(424, 76), (56, 226), (196, 282), (262, 408)], closed: true)
            fill(plane, context)
            stroke(plane, 22, context)
        case .password:
            fill(rounded(102, 214, 276, 200, 46), context)
            let shackle = path([(158, 220), (158, 158)])
            shackle.addArc(center: CGPoint(x: 240, y: 158), radius: 82, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            shackle.addLine(to: CGPoint(x: 322, y: 220))
            stroke(shackle, 34, context)
        case .newPassword:
            tilt(context)
            context.setLineWidth(44)
            context.strokeEllipse(in: CGRect(x: 76, y: 156, width: 168, height: 168))
            stroke(path([(240, 240), (424, 240)]), 40, context)
            stroke(path([(356, 240), (356, 306)]), 36, context)
            stroke(path([(416, 240), (416, 316)]), 36, context)
        case .person:
            context.fillEllipse(in: CGRect(x: 156, y: 74, width: 168, height: 168))
            let shoulders = path([(84, 408)])
            shoulders.addCurve(to: CGPoint(x: 240, y: 268), control1: CGPoint(x: 84, y: 300), control2: CGPoint(x: 160, y: 268))
            shoulders.addCurve(to: CGPoint(x: 396, y: 408), control1: CGPoint(x: 320, y: 268), control2: CGPoint(x: 396, y: 300))
            shoulders.closeSubpath()
            fill(shoulders, context)
        case .invite:
            fill(rounded(48, 140, 384, 200, 36), context)
            context.setFillColor(gray: 0, alpha: 1)
            context.fillEllipse(in: CGRect(x: 18, y: 210, width: 60, height: 60))
            context.fillEllipse(in: CGRect(x: 402, y: 210, width: 60, height: 60))
        case .server:
            context.fillEllipse(in: CGRect(x: 72, y: 72, width: 336, height: 336))
        }
    }

    func light(_ context: CGContext) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch form {
        case .mark:
            break
        case .email:
            stroke(path([(78, 150), (240, 268), (402, 150)]), 11, context)
        case .code:
            stroke(path([(420, 80), (198, 282)]), 9, context)
        case .password:
            context.fillEllipse(in: CGRect(x: 220, y: 278, width: 40, height: 40))
            stroke(path([(240, 298), (240, 350)]), 15, context)
        case .newPassword:
            tilt(context)
            context.setLineWidth(9)
            context.strokeEllipse(in: CGRect(x: 76, y: 156, width: 168, height: 168))
            stroke(path([(244, 240), (424, 240)]), 9, context)
        case .person:
            let glint = CGMutablePath()
            glint.addArc(center: CGPoint(x: 240, y: 158), radius: 82, startAngle: 1.08 * .pi, endAngle: 1.62 * .pi, clockwise: false)
            stroke(glint, 9, context)
        case .invite:
            context.setLineDash(phase: 0, lengths: [14, 18])
            stroke(path([(300, 164), (300, 316)]), 8, context)
        case .server:
            context.setLineWidth(7)
            context.strokeEllipse(in: CGRect(x: 72, y: 72, width: 336, height: 336))
            context.strokeEllipse(in: CGRect(x: 168, y: 72, width: 144, height: 336))
            stroke(path([(72, 240), (408, 240)]), 7, context)
            stroke(path([(96, 156), (384, 156)]), 7, context)
            stroke(path([(96, 324), (384, 324)]), 7, context)
        }
    }

    /// 钥匙斜着放。
    private func tilt(_ context: CGContext) {
        context.translateBy(x: 240, y: 240)
        context.rotate(by: -0.5)
        context.translateBy(x: -250, y: -250)
    }

    private func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private func path(_ points: [(CGFloat, CGFloat)], closed: Bool = false) -> CGMutablePath {
        let path = CGMutablePath()
        path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
        if closed { path.closeSubpath() }
        return path
    }

    private func fill(_ path: CGPath, _ context: CGContext) {
        context.addPath(path)
        context.fillPath()
    }

    private func stroke(_ path: CGPath, _ width: CGFloat, _ context: CGContext) {
        context.setLineWidth(width)
        context.addPath(path)
        context.strokePath()
    }
}

/// 把图形画成一张黑白图，好知道哪些像素在里面。坐标从左上角往下数，和界面一样。
struct DustMask {
    let width: Int, height: Int
    private var bytes: [UInt8]

    init(width: Int, height: Int, draw: (CGContext) -> Void) {
        self.width = max(width, 1)
        self.height = max(height, 1)
        bytes = [UInt8](repeating: 0, count: self.width * self.height)
        let (w, h) = (self.width, self.height)
        bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return }
            context.translateBy(x: 0, y: CGFloat(h))
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(gray: 1, alpha: 1)
            context.setStrokeColor(gray: 1, alpha: 1)
            draw(context)
        }
    }

    private func isInside(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height && bytes[y * width + x] > 127
    }

    func pixels() -> [SIMD2<Float>] {
        bytes.indices.lazy.filter { bytes[$0] > 127 }.map { SIMD2(Float($0 % width), Float($0 / width)) }
    }

    /// 贴着边、最多 `depth` 个像素厚的一圈。
    func rim(_ depth: Int) -> [SIMD2<Float>] {
        bytes.indices.lazy.filter { index in
            guard bytes[index] > 127 else { return false }
            let x = index % width, y = index / width
            return !(isInside(x - depth, y) && isInside(x + depth, y) && isInside(x, y - depth) && isInside(x, y + depth))
        }.map { SIMD2(Float($0 % width), Float($0 / width)) }
    }
}
