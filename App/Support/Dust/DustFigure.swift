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

/// 把 Beam 的标志拆成粒子：描边密、里面疏、25.6° 的光束最亮，外加一点飘散的尘和背景星星。
/// 坐标照标志方框 480×480 的图（`BrandBody`、`LaunchLogo` 同一裁切），粒子和图能叠上；换了图标要跟着改。
enum DustFigure {
    static let edge = 3600, fill = 8200, ray = 1900, loose = 420, stars = 220
    static let count = edge + fill + ray + loose + stars

    /// 标志图形的高（气泡顶到尾巴尖）占方框边长的多少。
    static let heightRatio: CGFloat = 0.7

    static func grains() -> [DustGrain] {
        let side = 480
        let mask = DustMask(width: side, height: side) { context in
            context.fillEllipse(in: CGRect(x: 61, y: 69, width: 362, height: 306))
            let tail = CGMutablePath()
            tail.move(to: CGPoint(x: 92, y: 316))
            tail.addQuadCurve(to: CGPoint(x: 59, y: 393), control: CGPoint(x: 88, y: 360))
            tail.addQuadCurve(to: CGPoint(x: 67, y: 403), control: CGPoint(x: 55, y: 405))
            tail.addQuadCurve(to: CGPoint(x: 152, y: 348), control: CGPoint(x: 118, y: 392))
            tail.closeSubpath()
            context.addPath(tail)
            context.fillPath()
        }
        let inside = mask.pixels()
        let rim = mask.rim(3)
        guard !inside.isEmpty, !rim.isEmpty else { return [] }

        func random(_ range: ClosedRange<Float> = 0...1) -> Float { .random(in: range) }
        func cube(_ x: Float) -> Float { x * x * x }
        func home(_ x: Float, _ y: Float, _ z: Float, _ kind: DustGrain.Kind) -> SIMD4<Float> {
            SIMD4((x - 240) / 480, (y - 240) / 480, z / 480, kind.rawValue)
        }

        func body(from pixels: [SIMD2<Float>], glow: Float, kind: DustGrain.Kind) -> DustGrain {
            let at = pixels[Int.random(in: 0..<pixels.count)] + SIMD2(random(), random())
            let rx = (at.x - 242) / 181, ry = (at.y - 222) / 153
            let r = min(1, rx * rx + ry * ry)
            // 中间厚、边上薄，转起来才有立体感。
            let z = (Bool.random() ? 1 : -1) * (1 - r).squareRoot() * 95 + random(-8...8)
            let dx = at.x - 196, dy = at.y - 160
            let lit = max(0, 1 - (dx * dx + dy * dy).squareRoot() / 210)
            return DustGrain(
                home: home(at.x, at.y, z, kind),
                look: SIMD4(0.95 + cube(random()) * 1.1, glow * random(0.55...1.35), min(0.62, 0.1 + 0.5 * lit + random(0...0.16)), -9),
                seed: SIMD4(random(), random(), 0, 0))
        }

        /// 左下一根细针射进气泡，进来以后散开、变淡。
        func beam() -> DustGrain {
            let t = pow(random(), 0.82)
            let along = -78 + t * 330
            let width: Float = along < 0 ? 1.2 : 2.5 + 19 * along / 252
            let off = (random() + random() + random() - 1.5) / 1.5 * width
            let angle: Float = 25.6 * .pi / 180
            let glow: Float = along < 0 ? 0.8 : 1.2 * pow(1 - t, 0.8) + 0.04
            return DustGrain(
                home: home(84 + cos(angle) * along + sin(angle) * off, 292 - sin(angle) * along + cos(angle) * off, random(-7...7), .ray),
                look: SIMD4(1 + cube(random()) * 1.3, glow * random(0.6...1.3), random(0.8...1), t),
                seed: SIMD4(random(), random(), 0, 0))
        }

        func star() -> DustGrain {
            let near = pow(random(), 2.2)
            return DustGrain(
                home: SIMD4(random(), random(), near, DustGrain.Kind.star.rawValue),
                look: SIMD4(0.9 + 1.7 * near, 0.22 + 0.5 * near, 0.55 + 0.4 * near, -9),
                seed: SIMD4(random(), random(), 0, 0))
        }

        var grains: [DustGrain] = []
        grains.reserveCapacity(count)
        for _ in 0..<edge { grains.append(body(from: rim, glow: 0.8, kind: .body)) }
        for _ in 0..<fill { grains.append(body(from: inside, glow: 0.62, kind: .body)) }
        for _ in 0..<ray { grains.append(beam()) }
        for _ in 0..<loose { grains.append(body(from: inside, glow: 0.62, kind: .loose)) }
        for _ in 0..<stars { grains.append(star()) }
        return grains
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
