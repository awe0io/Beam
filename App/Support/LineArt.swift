import CoreGraphics
import Foundation
import SwiftUI

/// 自己画的线稿和它的动作（JSON，24×24 画板，只描边）：底栏图标（`TabIconMotion`）和空白页的大图标
/// （`LineArtView`）共用。格式和插值移植自用户自己的 Tempo（`apps/apple/iOS/TempoTabBarMotion.swift`）。
struct LineClip: Sendable {
    private struct Source: Decodable {
        let duration: Double
        let motion: Motion.Source?
        let parts: [Part.Source]
    }

    static let artboard: CGFloat = 24

    let duration: Double
    let parts: [Part]
    private let motion: Motion?

    /// 文件读不出来、格式不对时是 nil。
    static func load(_ resource: String) -> LineClip? {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "json"),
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
        return LineClip(duration: source.duration, parts: parts, motion: motion)
    }

    /// 某个部件在这一刻的路径（画板坐标）。变换路径而不是画布：部件放大缩小、转动时线宽不变。
    func path(of part: Part, at progress: Double) -> CGPath {
        var transform = (part.motion?.transform(at: progress) ?? .identity)
            .concatenating(motion?.transform(at: progress) ?? .identity)
        let path = part.path(at: progress)
        return path.copy(using: &transform) ?? path
    }

    struct Part: Sendable {
        fileprivate struct Source: Decodable {
            struct Pose: Decodable {
                let at: Double
                let path: String
            }

            let stroke: CGFloat
            let rest: String
            let poses: [Pose]?
            let motion: Motion.Source?
        }

        private let rest: VectorPath
        let stroke: CGFloat
        fileprivate let motion: Motion?
        private let keyframes: [(time: Double, path: VectorPath)]

        fileprivate init?(_ source: Source) {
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

        fileprivate func path(at progress: Double) -> CGPath {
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
    fileprivate struct Motion: Sendable {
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
        private struct Track: Sendable {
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
    fileprivate struct VectorPath: Sendable {
        enum Verb: String, Sendable {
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

/// 空白页的大图标：线稿出现时动一次，然后静止（减弱动态效果时不动）。
struct LineArtView: View {
    enum Art: String {
        case chats, message, devices, media, notices
    }

    let art: Art
    var size: CGFloat = 64

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 0.0
    @MainActor private static var clips: [Art: LineClip] = [:]

    private var clip: LineClip? {
        if let clip = Self.clips[art] { return clip }
        let clip = LineClip.load("BeamEmpty-\(art.rawValue)")
        Self.clips[art] = clip
        return clip
    }

    var body: some View {
        ZStack {
            if let clip {
                ForEach(clip.parts.indices, id: \.self) { index in
                    LinePartShape(clip: clip, part: clip.parts[index], progress: progress)
                        .stroke(style: StrokeStyle(
                            lineWidth: clip.parts[index].stroke * size / LineClip.artboard, lineCap: .round, lineJoin: .round))
                }
                .onAppear {
                    guard !reduceMotion else { return }
                    // 等页面转场差不多停下再动，不然看不到。
                    withAnimation(.linear(duration: clip.duration).delay(0.2)) { progress = 1 }
                }
            }
        }
        .frame(width: size, height: size)
        // 先合成再调淡：线相接的地方不会叠深。
        .foregroundStyle(.primary)
        .compositingGroup()
        .opacity(0.45)
        .accessibilityHidden(true)
    }
}

/// 一个部件。`progress` 从 0 匀速走到 1，快慢写在关键帧里；两头都是静止的样子。
private struct LinePartShape: Shape {
    let clip: LineClip
    let part: LineClip.Part
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / LineClip.artboard
        return Path(clip.path(of: part, at: progress))
            .applying(CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}
