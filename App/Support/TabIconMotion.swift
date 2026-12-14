#if os(iOS)
import UIKit

/// 底栏“聊天”“文件”被选中时，图标的几个部件各自动一下（矢量逐帧，不是整个图标跳一下）。
///
/// 移植自用户自己的 Tempo（`apps/apple/iOS/TempoTabBarMotion.swift`）：线稿和动作写在
/// `BeamTab-<图标>.json` 里（24×24 画板，只描边），每帧画成模板图（颜色跟底栏走），
/// 直接塞进底栏里显示这个图标的 UIImageView。
///
/// 和 Tempo 不同，Beam 的底栏是 SwiftUI `TabView`（要它的随滚动收放），拿不到 `UITabBarItem`：
/// 在窗口里找到 UITabBar，再找正在显示这张静止图的 UIImageView。只换图片，不碰按钮本身
/// （iOS 26 玻璃选中块正在变形时让 UIKit 重建按钮，选中块会闪没几帧、图标和字会糊，Tempo 踩过）。
/// 找不到（系统改了底栏结构）就不播；UIKit 中途换掉了那张图，就不再往里写。
@MainActor
final class TabIconMotion {
    enum Icon: String, CaseIterable {
        case chats, files
    }

    private static let artboard = CGRect(x: 0, y: 0, width: 24, height: 24)
    private static let outlineScale: CGFloat = 1.06
    private static let framesPerSecond = 60.0
    private static let renderer: UIGraphicsImageRenderer = {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 3
        return UIGraphicsImageRenderer(size: artboard.size, format: format)
    }()
    private static let clips: [Icon: Clip] = Dictionary(uniqueKeysWithValues: Icon.allCases.compactMap { icon in
        Clip.load(icon).map { (icon, $0) }
    })
    private static var restImages: [Icon: UIImage] = [:]
    private static var frameCache: [Icon: [Int: UIImage]] = [:]

    private var displayLink: CADisplayLink?
    private var icon: Icon?
    /// 底栏里显示这个图标的图（选中块里可能还有一份），和它们原来的图，播完放回去。
    private var artwork: [(view: Weak<UIImageView>, original: UIImage)] = []
    private var shownFrame: UIImage?
    /// 0 表示还没开始（第一帧到了才定起点）。
    private var start: CFTimeInterval = 0
    private var lastFrame = -1

    /// 静止的图标（模板图）。JSON 读不出来时是 nil，底栏退回系统图标。
    static func image(for icon: Icon) -> UIImage? {
        if let image = restImages[icon] { return image }
        guard let clip = clips[icon] else { return nil }
        let image = render(clip, at: 0)
        restImages[icon] = image
        return image
    }

    /// 提前把每一帧画好，一个图标让一次主线程，第一次点的时候不用边播边画。
    static func prewarm() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            for icon in Icon.allCases {
                guard let clip = clips[icon] else { continue }
                let count = Int(clip.duration * framesPerSecond)
                for frame in 0...count where frameCache[icon]?[frame] == nil {
                    frameCache[icon, default: [:]][frame] = render(clip, at: Double(frame) / framesPerSecond / clip.duration)
                }
                await Task.yield()
            }
        }
    }

    /// - Parameter column: 这一格在底栏里从左数第几格（只在按图认不出来时用来按位置找）。
    func play(_ icon: Icon, column: Int, in window: UIWindow) {
        stop()
        guard !UIAccessibility.isReduceMotionEnabled, Self.clips[icon] != nil,
              let rest = Self.image(for: icon), let bar = Self.tabBar(in: window) else { return }
        let views = Self.artworkViews(showing: rest, column: column, in: bar)
        guard !views.isEmpty else { return }
        self.icon = icon
        artwork = views.compactMap { view in view.image.map { (Weak(view), $0) } }
        shownFrame = nil
        start = 0
        lastFrame = -1

        let link = CADisplayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        for (view, original) in liveArtwork() { view.image = original }
        artwork = []
        shownFrame = nil
        icon = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard let icon, let clip = Self.clips[icon], !UIAccessibility.isReduceMotionEnabled else {
            stop()
            return
        }
        let live = liveArtwork()
        guard !live.isEmpty else {
            stop()
            return
        }
        if start == 0 { start = link.targetTimestamp }
        let elapsed = max(0, link.targetTimestamp - start)
        if elapsed >= clip.duration {
            stop()
            return
        }
        let frame = Int(elapsed * Self.framesPerSecond)
        guard frame != lastFrame else { return }
        lastFrame = frame
        let image: UIImage
        if let cached = Self.frameCache[icon]?[frame] {
            image = cached
        } else {
            image = Self.render(clip, at: Double(frame) / Self.framesPerSecond / clip.duration)
            Self.frameCache[icon, default: [:]][frame] = image
        }
        for (view, _) in live { view.image = image }
        shownFrame = image
    }

    /// UIKit 还没换掉、还在窗口里的那几张图。
    private func liveArtwork() -> [(UIImageView, UIImage)] {
        artwork.compactMap { entry in
            guard let view = entry.view.value, view.window != nil,
                  view.image === entry.original || (shownFrame != nil && view.image === shownFrame) else { return nil }
            return (view, entry.original)
        }
    }

    /// 先按图认（同一张图，或同一份位图）；认不出来（SwiftUI 转手时换了一份）就按位置：
    /// 底栏里和静止图一样大、不是符号的图按横向位置分格，取第 `column` 格（“我”的头像更大，不算在内）。
    private static func artworkViews(showing rest: UIImage, column: Int, in bar: UITabBar) -> [UIImageView] {
        let all = imageViews(in: bar)
        let same = all.filter { view in
            guard let image = view.image else { return false }
            return image === rest || (image.cgImage != nil && image.cgImage === rest.cgImage)
        }
        if !same.isEmpty { return same }
        let candidates = all.filter { view in
            guard let image = view.image, !image.isSymbolImage else { return false }
            return abs(image.size.width - rest.size.width) < 0.5 && abs(image.size.height - rest.size.height) < 0.5
        }
        var columns: [(x: CGFloat, views: [UIImageView])] = []
        for view in candidates {
            let x = view.convert(view.bounds, to: bar).midX
            if let index = columns.firstIndex(where: { abs($0.x - x) < 12 }) {
                columns[index].views.append(view)
            } else {
                columns.append((x, [view]))
            }
        }
        columns.sort { $0.x < $1.x }
        return columns.indices.contains(column) ? columns[column].views : []
    }

    private static func imageViews(in view: UIView) -> [UIImageView] {
        var found: [UIImageView] = []
        if let imageView = view as? UIImageView { found.append(imageView) }
        for subview in view.subviews { found += imageViews(in: subview) }
        return found
    }

    private static func tabBar(in view: UIView) -> UITabBar? {
        if let tabBar = view as? UITabBar, !tabBar.isHidden { return tabBar }
        for subview in view.subviews {
            if let found = tabBar(in: subview) { return found }
        }
        return nil
    }

    private static func render(_ clip: Clip, at progress: Double) -> UIImage {
        renderer.image { canvas in
            let context = canvas.cgContext
            context.translateBy(x: artboard.midX, y: artboard.midY)
            context.scaleBy(x: outlineScale, y: outlineScale)
            context.translateBy(x: -artboard.midX, y: -artboard.midY)
            context.setStrokeColor(UIColor.black.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            let whole = clip.motion?.transform(at: progress) ?? .identity
            for part in clip.parts {
                // 变换路径而不是画布：部件放大缩小、转动时线宽不变。
                var transform = (part.motion?.transform(at: progress) ?? .identity).concatenating(whole)
                let path = part.path(at: progress)
                context.setLineWidth(part.stroke)
                context.addPath(path.copy(using: &transform) ?? path)
                context.strokePath()
            }
        }.withRenderingMode(.alwaysTemplate)
    }

    private struct Clip {
        private struct Source: Decodable {
            let duration: Double
            let motion: Motion.Source?
            let parts: [Part.Source]
        }

        let duration: Double
        let motion: Motion?
        let parts: [Part]

        @MainActor
        static func load(_ icon: Icon) -> Clip? {
            guard let url = Bundle.main.url(forResource: "BeamTab-\(icon.rawValue)", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let source = try? JSONDecoder().decode(Source.self, from: data),
                  (0.2...0.8).contains(source.duration), !source.parts.isEmpty else { return nil }
            let parts = source.parts.compactMap(Part.init)
            guard parts.count == source.parts.count else { return nil }
            var motion: Motion?
            if let wholeMotion = source.motion {
                guard let parsed = Motion(wholeMotion) else { return nil }
                motion = parsed
            }
            return Clip(duration: source.duration, motion: motion, parts: parts)
        }
    }

    private struct Part {
        struct Source: Decodable {
            struct Pose: Decodable {
                let at: Double
                let path: String
            }

            let stroke: CGFloat
            let rest: String
            let poses: [Pose]?
            let motion: Motion.Source?
        }

        let rest: VectorPath
        let stroke: CGFloat
        let motion: Motion?
        private let keyframes: [(time: Double, path: VectorPath)]

        init?(_ source: Source) {
            guard let rest = VectorPath(source.rest) else { return nil }
            var motion: Motion?
            if let partMotion = source.motion {
                guard let parsed = Motion(partMotion) else { return nil }
                motion = parsed
            }
            self.rest = rest
            self.motion = motion
            stroke = source.stroke
            var keyframes = [(time: 0.0, path: rest)]
            for pose in source.poses ?? [] {
                guard let previous = keyframes.last, pose.at > previous.time, pose.at < 1,
                            let path = VectorPath(pose.path), rest.verbs == path.verbs else { return nil }
                keyframes.append((pose.at, path))
            }
            keyframes.append((1, rest))
            self.keyframes = keyframes
        }

        func path(at progress: Double) -> CGPath {
            guard progress > 0, progress < 1,
                        let next = keyframes.firstIndex(where: { $0.time > progress }), next > 0 else {
                return rest.cgPath()
            }
            let from = keyframes[next - 1]
            let to = keyframes[next]
            let t = CGFloat((progress - from.time) / (to.time - from.time))
            let eased = t * t * (3 - 2 * t)
            return from.path.cgPath(toward: to.path, fraction: eased)
        }
    }

    /// Turning, scaling and moving a whole shape about an origin. Each channel
    /// has its own keys and runs through them on a monotone cubic, so the
    /// velocity is continuous through every key and never overshoots one; an
    /// overshoot is drawn as a key of its own. Every channel starts at rest and
    /// ends at rest unless its last key sits at 1 (a gear may end whole teeth
    /// further on, which looks the same as where it started).
    private struct Motion {
        struct Source: Decodable {
            struct Key: Decodable {
                let at: Double
                let rotate: Double?
                let scale: Double?
                let scaleX: Double?
                let scaleY: Double?
                let x: Double?
                let y: Double?
            }

            let origin: [Double]
            let keys: [Key]
        }

        private let origin: CGPoint
        private let rotate: Track
        private let scale: Track
        private let scaleX: Track
        private let scaleY: Track
        private let x: Track
        private let y: Track

        init?(_ source: Source) {
            guard source.origin.count == 2, !source.keys.isEmpty else { return nil }
            var previous = 0.0
            for key in source.keys {
                guard key.at > previous, key.at <= 1 else { return nil }
                previous = key.at
            }
            func track(rest: Double, _ value: (Source.Key) -> Double?) -> Track {
                Track(rest: rest, keys: source.keys.compactMap { key in value(key).map { (key.at, $0) } })
            }
            origin = CGPoint(x: source.origin[0], y: source.origin[1])
            rotate = track(rest: 0) { $0.rotate }
            scale = track(rest: 1) { $0.scale }
            scaleX = track(rest: 1) { $0.scaleX }
            scaleY = track(rest: 1) { $0.scaleY }
            x = track(rest: 0) { $0.x }
            y = track(rest: 0) { $0.y }
        }

        func transform(at progress: Double) -> CGAffineTransform {
            let uniform = scale.value(at: progress)
            return CGAffineTransform(translationX: -origin.x, y: -origin.y)
                .concatenating(CGAffineTransform(
                    scaleX: CGFloat(uniform * scaleX.value(at: progress)),
                    y: CGFloat(uniform * scaleY.value(at: progress))
                ))
                .concatenating(CGAffineTransform(rotationAngle: CGFloat(rotate.value(at: progress) * .pi / 180)))
                .concatenating(CGAffineTransform(
                    translationX: origin.x + CGFloat(x.value(at: progress)),
                    y: origin.y + CGFloat(y.value(at: progress))
                ))
        }

        /// Monotone cubic Hermite (Fritsch–Carlson) with zero slope at both ends.
        private struct Track {
            private let times: [Double]
            private let values: [Double]
            private let slopes: [Double]

            init(rest: Double, keys: [(Double, Double)]) {
                var points = [(0.0, rest)] + keys
                if let last = points.last, last.0 < 1 { points.append((1, rest)) }
                let times = points.map { $0.0 }
                let values = points.map { $0.1 }
                let count = points.count
                var secants: [Double] = []
                for index in 0..<(count - 1) {
                    secants.append((values[index + 1] - values[index]) / (times[index + 1] - times[index]))
                }
                var slopes = [Double](repeating: 0, count: count)
                if count > 2 {
                    for index in 1..<(count - 1) {
                        let before = secants[index - 1]
                        let after = secants[index]
                        slopes[index] = before * after <= 0 ? 0 : (before + after) / 2
                    }
                }
                for index in 0..<(count - 1) {
                    let secant = secants[index]
                    guard secant != 0 else {
                        slopes[index] = 0
                        slopes[index + 1] = 0
                        continue
                    }
                    let a = slopes[index] / secant
                    let b = slopes[index + 1] / secant
                    let length = a * a + b * b
                    if length > 9 {
                        let tau = 3 / length.squareRoot()
                        slopes[index] = tau * a * secant
                        slopes[index + 1] = tau * b * secant
                    }
                }
                self.times = times
                self.values = values
                self.slopes = slopes
            }

            func value(at progress: Double) -> Double {
                guard let lastTime = times.last, let lastValue = values.last else { return 0 }
                if progress <= times[0] { return values[0] }
                if progress >= lastTime { return lastValue }
                var index = 0
                while progress > times[index + 1] { index += 1 }
                let span = times[index + 1] - times[index]
                let t = (progress - times[index]) / span
                let t2 = t * t
                let t3 = t2 * t
                return (2 * t3 - 3 * t2 + 1) * values[index]
                    + (t3 - 2 * t2 + t) * span * slopes[index]
                    + (-2 * t3 + 3 * t2) * values[index + 1]
                    + (t3 - t2) * span * slopes[index + 1]
            }
        }
    }

    /// Restricted absolute SVG path syntax. Matching verb sequences let each
    /// track interpolate its own endpoints and Bézier handles continuously.
    private struct VectorPath {
        enum Verb: String {
            case move = "M", line = "L", quad = "Q", cubic = "C", close = "Z"

            var count: Int {
                switch self {
                case .move, .line: return 2
                case .quad: return 4
                case .cubic: return 6
                case .close: return 0
                }
            }
        }

        let verbs: [Verb]
        private let coordinates: [CGFloat]

        init?(_ value: String) {
            var verbs: [Verb] = []
            var coordinates: [CGFloat] = []
            var tokens = value.split(whereSeparator: { $0.isWhitespace }).makeIterator()
            while let token = tokens.next() {
                guard let verb = Verb(rawValue: String(token)) else { return nil }
                verbs.append(verb)
                for _ in 0..<verb.count {
                    guard let token = tokens.next(), let number = Double(token), number.isFinite else { return nil }
                    coordinates.append(CGFloat(number))
                }
            }
            guard verbs.first == .move else { return nil }
            self.verbs = verbs
            self.coordinates = coordinates
        }

        func cgPath(toward other: VectorPath? = nil, fraction: CGFloat = 0) -> CGPath {
            let result = CGMutablePath()
            var index = 0
            func coordinate(_ position: Int) -> CGFloat {
                let a = coordinates[position]
                guard let other else { return a }
                return a + (other.coordinates[position] - a) * fraction
            }
            func point(_ offset: Int = 0) -> CGPoint {
                CGPoint(x: coordinate(index + offset), y: coordinate(index + offset + 1))
            }
            for verb in verbs {
                switch verb {
                case .move: result.move(to: point())
                case .line: result.addLine(to: point())
                case .quad: result.addQuadCurve(to: point(2), control: point())
                case .cubic: result.addCurve(to: point(4), control1: point(), control2: point(2))
                case .close: result.closeSubpath()
                }
                index += verb.count
            }
            return result
        }
    }
}

/// CADisplayLink 会强引用 target：用一个弱引用的中间人，不让它把 `TabIconMotion` 留住。
@MainActor
private final class DisplayLinkTarget: NSObject {
    private weak var motion: TabIconMotion?

    init(_ motion: TabIconMotion) {
        self.motion = motion
    }

    @objc func tick(_ link: CADisplayLink) {
        guard let motion else {
            link.invalidate()
            return
        }
        motion.tick(link)
    }
}

private struct Weak<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value) { self.value = value }
}
#endif
