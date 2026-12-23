#if os(iOS)
import UIKit

/// 底栏“聊天”“文件”被选中时，图标的几个部件各自动一下（矢量逐帧，不是整个图标跳一下）。
///
/// 移植自用户自己的 Tempo（`apps/apple/iOS/TempoTabBarMotion.swift`）：线稿和动作写在
/// `BeamTab-<图标>.json` 里（24×24 画板，只描边，解析见 `LineClip`），每帧画成模板图（颜色跟底栏走），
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
    private static let clips: [Icon: LineClip] = Dictionary(uniqueKeysWithValues: Icon.allCases.compactMap { icon in
        LineClip.load("BeamTab-\(icon.rawValue)").map { (icon, $0) }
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

    private static func render(_ clip: LineClip, at progress: Double) -> UIImage {
        renderer.image { canvas in
            let context = canvas.cgContext
            context.translateBy(x: artboard.midX, y: artboard.midY)
            context.scaleBy(x: outlineScale, y: outlineScale)
            context.translateBy(x: -artboard.midX, y: -artboard.midY)
            context.setStrokeColor(UIColor.black.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for part in clip.parts {
                context.setLineWidth(part.stroke)
                context.addPath(clip.path(of: part, at: progress))
                context.strokePath()
            }
        }.withRenderingMode(.alwaysTemplate)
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
