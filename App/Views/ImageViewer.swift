#if os(iOS)
import ImageIO
import SwiftUI
import UIKit

/// 点开聊天里的图片：整张缩进一屏（和“照片”App 一样），双指放大、双击放大 / 还原，放大后拖着看，
/// 没放大时往下拉关掉；点一下藏起 / 露出顶上的按钮。
///
/// 不用快速查看（QuickLook）看图片：它把和屏幕差不多比例的图（比如手机截图）按宽度铺满，
/// 上下伸到顶栏、底栏下面，得上下滑才看得全（2026-12-15 用户录屏）。别的文件照旧用快速查看。
struct ImageViewer: View {
    let file: ViewedImage

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failed = false
    @State private var showsChrome = true
    /// 等着弹分享面板的那一次（连点只弹一个；关掉查看器就取消，不会弹到底下的聊天页上，#67）。
    @State private var shareTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                ZoomableImage(image: image, onTap: { withAnimation(Motion.snappy(reduceMotion)) { showsChrome.toggle() } }, onDismiss: close)
                    .ignoresSafeArea()
                    .accessibilityLabel("图片 \(file.url.lastPathComponent)")
            } else if failed {
                ContentUnavailableView("打不开这张图片", systemImage: "photo", description: Text("可以点右上角分享，用别的 App 打开。"))
                    .foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .overlay(alignment: .top) {
            if showsChrome {
                HStack {
                    // 全屏、往下拉才能关，不是人人知道：留一个关闭（硬规则 14 的例外）。
                    Button("关闭", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                    Spacer()
                    Button("分享", systemImage: "square.and.arrow.up", action: share)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                }
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showsChrome)
        .onDisappear { shareTask?.cancel() }
        .task {
            let url = file.url
            let loaded = await Task.detached(priority: .userInitiated) { ImageViewer.load(url) }.value
            if let loaded { image = loaded } else { failed = true }
        }
    }

    /// 等按钮按下后的回弹做完再弹分享面板：系统分享面板弹出时主线程会停约 140ms（2026-12-15 用户录屏逐帧量的），
    /// 用 ShareLink 时正好停在按钮回弹的半路，看着一卡。
    private func share() {
        guard shareTask == nil else { return }
        let url = file.url
        shareTask = Task { @MainActor in
            defer { shareTask = nil }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let presenter = UIApplication.shared.topViewController else { return }
            let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            presenter.present(controller, animated: true)
        }
    }

    private func close() {
        shareTask?.cancel()
        dismiss()
    }

    /// 这里能看的：ImageIO 读得出、只有一帧的静态图。动图（GIF、动态 PNG / HEIC，多帧）这里只画一帧，
    /// SVG 这类 ImageIO 读不了的（0 帧），都交给快速查看。
    nonisolated static func canShow(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) == 1
    }

    /// 读出来按方向转好；特别大的（几千万像素）缩到最长边 4096，放大看也够清楚，内存不会爆。
    nonisolated static func load(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// 要全屏看的一张图（下载好的原文件）。
struct ViewedImage: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
}

/// UIScrollView 做缩放：双指缩放、放大后拖动、边缘回弹都是系统的，手感和“照片”一样。
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let onTap: () -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap, onDismiss: onDismiss) }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = CenteringScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.alwaysBounceVertical = true
        scrollView.backgroundColor = .clear

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)
        scrollView.imageView = imageView
        context.coordinator.scrollView = scrollView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(tap)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onDismiss = onDismiss
    }

    /// 图片按“整张缩进一屏”摆好，比屏幕小的那一边居中。
    final class CenteringScrollView: UIScrollView {
        weak var imageView: UIImageView?
        private var laidOutSize: CGSize = .zero

        override func accessibilityPerformEscape() -> Bool {
            guard let coordinator = delegate as? Coordinator else { return false }
            coordinator.onDismiss()
            return true
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let imageView, let image = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
            if laidOutSize != bounds.size {
                // 第一次、转屏：按新尺寸重新算“整张放下”的大小，缩放回到 1。
                laidOutSize = bounds.size
                zoomScale = 1
                let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
                imageView.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * scale, height: image.size.height * scale))
                contentSize = imageView.frame.size
            }
            let offsetX = max((bounds.width - contentSize.width) / 2, 0)
            let offsetY = max((bounds.height - contentSize.height) / 2, 0)
            imageView.center = CGPoint(x: contentSize.width / 2 + offsetX, y: contentSize.height / 2 + offsetY)
        }
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate {
        var onTap: () -> Void
        var onDismiss: () -> Void
        weak var scrollView: CenteringScrollView?

        init(onTap: @escaping () -> Void, onDismiss: @escaping () -> Void) {
            self.onTap = onTap
            self.onDismiss = onDismiss
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? CenteringScrollView)?.imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { scrollView.setNeedsLayout() }

        /// 没放大时往下拉一段松手就关掉。
        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard scrollView.zoomScale <= scrollView.minimumZoomScale + 0.01 else { return }
            if scrollView.contentOffset.y < -90 || (scrollView.contentOffset.y < -20 && velocity.y < -1.2) {
                onDismiss()
            }
        }

        @objc func tapped() { onTap() }

        /// 双击：没放大就放大到点的地方，放大了就还原。
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView = scrollView.imageView else { return }
            if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let scale: CGFloat = 2.5
                let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
                scrollView.zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size), animated: true)
            }
        }
    }
}
#endif
