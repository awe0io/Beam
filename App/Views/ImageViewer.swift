#if os(iOS)
import BeamCore
import ImageIO
import QuickLook
import SwiftUI
import UIKit

/// 点开聊天里的图片：整张缩进一屏（和“照片”App 一样），双指放大、双击放大 / 还原，放大后拖着看，
/// 没放大时往下拉关掉；点一下藏起 / 露出顶上的按钮。左右滑看同一个聊天里的其他图片（每页先显示气泡里的
/// 小图，原图下好再换上）；右上角分享、存到相册（实况照片存进去还是实况照片）。
///
/// 不用快速查看（QuickLook）看图片：它把和屏幕差不多比例的图（比如手机截图）按宽度铺满，
/// 上下伸到顶栏、底栏下面，得上下滑才看得全（2026-12-15 用户录屏）。别的文件照旧用快速查看。
struct ImageViewer: View {
    let gallery: ImageGallery

    @Environment(\.dismiss) private var dismiss
    @State private var current: String?
    /// 下好了原文件的页（分享、存相册用）。
    @State private var files: [String: URL] = [:]
    @State private var showsChrome = true
    /// 等着弹分享面板的那一次（连点只弹一个；关掉查看器就取消，不会弹到底下的聊天页上，#67）。
    @State private var shareTask: Task<Void, Never>?
    @State private var isSaving = false
    @State private var quickLookURL: URL?
    @State private var saved: String?
    @State private var saveError: String?
    @State private var sensitive = SensitiveMedia.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(gallery: ImageGallery) {
        self.gallery = gallery
        _current = State(initialValue: gallery.startID)
        _files = State(initialValue: gallery.startURL.map { [gallery.startID: $0] } ?? [:])
    }

    private var currentPage: ImageGallery.Page? {
        gallery.pages.first { $0.id == current }
    }

    private var currentFile: URL? {
        current.flatMap { files[$0] }
    }

    private var isCurrentCovered: Bool {
        guard let page = currentPage else { return false }
        // 存相册、分享、快速查看都要求原文件完成检查（缩略图安全但原文件还在查时先禁用，Codex 审查）。
        return sensitive.isFileCovered(source: page.attachment.source, kind: .image, isOwn: page.isOwn)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            pager.ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            if showsChrome {
                HStack(spacing: 12) {
                    // 全屏、往下拉才能关，不是人人知道：留一个关闭（硬规则 14 的例外）。
                    chromeButton(String(localized: "关闭"), systemImage: "xmark", action: close)
                    Spacer()
                    // 实况照片要先把视频那一半下好，要等一会：存的时候换成三个小点，不只是按钮变灰（第二轮审查）。
                    if isSaving {
                        WaitingDots()
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .glassEffect(.regular, in: .circle)
                            .accessibilityLabel("正在存到相册")
                    } else {
                        chromeButton(String(localized: "存到相册"), systemImage: "square.and.arrow.down", action: save)
                            .disabled(currentFile == nil || isCurrentCovered)
                    }
                    chromeButton(String(localized: "分享"), systemImage: "square.and.arrow.up", action: share)
                        .disabled(currentFile == nil || isCurrentCovered)
                }
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .topNotice(String(localized: "已存到相册"), message: $saved, tone: .success)
        .topNotice(String(localized: "没存进相册"), message: $saveError)
        .statusBarHidden(!showsChrome)
        .quickLookPreview($quickLookURL)
        .onChange(of: sensitive.revealGeneration) {
            if isCurrentCovered { quickLookURL = nil }
        }
        .onDisappear { shareTask?.cancel() }
    }

    /// 一页一张，横着翻（没放大时横滑交给这里，放大了先在图里拖）。
    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(gallery.pages) { page in
                    GalleryPageView(
                        page: page, gallery: gallery, knownFile: files[page.id],
                        onLoaded: { files[page.id] = $0 },
                        onTap: { withAnimation(Motion.snappy(reduceMotion)) { showsChrome.toggle() } },
                        onDismiss: close,
                        onQuickLook: { quickLookURL = $0 })
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(page.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
    }

    private func chromeButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
    }

    /// 等按钮按下后的回弹做完再弹分享面板：系统分享面板弹出时主线程会停约 140ms（2026-12-15 用户录屏逐帧量的），
    /// 用 ShareLink 时正好停在按钮回弹的半路，看着一卡。
    private func share() {
        guard shareTask == nil, !isCurrentCovered, let url = currentFile else { return }
        shareTask = Task { @MainActor in
            defer { shareTask = nil }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let presenter = UIApplication.shared.topViewController else { return }
            let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            // iPad（以后开了 iPad，或 iPhone 版在 iPad 上跑）上分享面板是弹出框，要有锚点，不然会崩：锚在右上角按钮那一带。
            if let popover = controller.popoverPresentationController {
                popover.sourceView = presenter.view
                let bounds = presenter.view.bounds
                popover.sourceRect = CGRect(x: bounds.maxX - 60, y: presenter.view.safeAreaInsets.top + 24, width: 1, height: 1)
                popover.permittedArrowDirections = .up
            }
            presenter.present(controller, animated: true)
        }
    }

    /// 原文件原样存进相册（不转码）；实况照片把视频一起下好、存成实况照片。
    private func save() {
        guard !isSaving, !isCurrentCovered, let page = currentPage, let photo = currentFile else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                var video: URL?
                if let paired = page.attachment.livePhotoVideoAttachment {
                    let videoURL = try await gallery.file(paired)
                    // 滑到实况照片时只检过静态图：存相册前把配套视频一起查完，查出敏感或没法检查就停住并盖上遮罩（Codex 审查）。
                    if sensitive.shouldCheck(kind: .image, isOwn: page.isOwn) {
                        let combined = await sensitive.checkLivePhoto(
                            photo: photo, video: videoURL, for: page.attachment.source)
                        if combined != .safe, !sensitive.isRevealed(page.attachment.source) {
                            return
                        }
                    }
                    video = videoURL
                }
                try await LivePhotos.save(photo: photo, video: video)
                saved = video == nil ? String(localized: "原图原样存进去了") : String(localized: "存成了实况照片")
            } catch {
                saveError = error.userMessage
            }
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

/// 要全屏看的一组图：同一个聊天里的图片，从点的那张开始。原文件和小图都由打开它的会话页去拿。
struct ImageGallery: Identifiable {
    struct Page: Identifiable {
        /// 消息 ID。
        let id: String
        let attachment: Attachment
        let isOwn: Bool
    }

    let pages: [Page]
    let startID: String
    /// 点的那张已经下好的原文件。
    let startURL: URL?
    /// 下原文件（下过的直接给本机的）。
    let file: @MainActor (Attachment) async throws -> URL
    /// 气泡里那张小图，原图下好之前先显示它。
    let thumbnail: @MainActor (Attachment) async -> CGImage?

    var id: String { startID }
}

/// 一页：先显示小图，原文件下好、解码好换成能缩放的大图。只在出现时才下（左右滑到了才下）。
private struct GalleryPageView: View {
    let page: ImageGallery.Page
    let gallery: ImageGallery
    let knownFile: URL?
    let onLoaded: (URL) -> Void
    let onTap: () -> Void
    let onDismiss: () -> Void
    /// 这里画不了的（动图、SVG）：交给快速查看，和直接点开时一样。
    let onQuickLook: (URL) -> Void

    @State private var image: UIImage?
    @State private var placeholder: CGImage?
    @State private var failed = false
    /// 点“重试”加一，重新跑下载（`.task(id:)`）。
    @State private var attempt = 0
    /// 下好了但这里画不了的原文件。
    @State private var unsupported: URL?
    @State private var sensitive = SensitiveMedia.shared

    private struct PageLoadKey: Equatable {
        let attempt: Int
        let enabled: Bool
    }

    private var needsCheck: Bool { sensitive.shouldCheck(kind: .image, isOwn: page.isOwn) }
    private var fileVerdict: SensitiveVerdict? { sensitive.verdict(forFile: page.attachment.source) }
    private var thumbVerdict: SensitiveVerdict? { sensitive.verdict(forThumbnail: page.attachment.source) }
    private var coverVerdict: SensitiveVerdict? {
        sensitive.coverVerdict(source: page.attachment.source, kind: .image, isOwn: page.isOwn)
    }
    private var canShowFullImage: Bool { image != nil && (!needsCheck || fileVerdict != nil) }
    private var canShowPlaceholder: Bool { placeholder != nil && (!needsCheck || (fileVerdict ?? thumbVerdict) != nil) }

    var body: some View {
        ZStack {
            if let image, canShowFullImage {
                if let coverVerdict {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .blur(radius: 32)
                        .clipped()
                        .overlay {
                            SensitiveMediaCover(verdict: coverVerdict, compact: false) {
                                sensitive.reveal(page.attachment.source)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onTap)
                } else {
                    ZoomableImage(image: image, onTap: onTap, onDismiss: onDismiss)
                        .accessibilityLabel("图片 \(page.attachment.filename)")
                }
            } else {
                // 还没出大图时点一下照样藏起 / 露出按钮（大图的点按由 ZoomableImage 自己认）。
                Group {
                    if let unsupported, (!needsCheck || fileVerdict != nil) {
                        if let coverVerdict {
                            SensitiveMediaCover(verdict: coverVerdict, compact: false) {
                                sensitive.reveal(page.attachment.source)
                            }
                        } else {
                            ContentUnavailableView {
                                Label("动图和这种格式在这里看不了", systemImage: "photo")
                            } actions: {
                                Button("用快速查看打开") { onQuickLook(unsupported) }
                                    .buttonStyle(.glass)
                                    .buttonBorderShape(.capsule)
                            }
                            .foregroundStyle(.white)
                        }
                    } else if failed {
                        ContentUnavailableView {
                            Label("打不开这张图片", systemImage: "photo")
                        } description: {
                            Text("下载没成功。")
                        } actions: {
                            Button("重试") { attempt += 1 }
                                .buttonStyle(.glass)
                                .buttonBorderShape(.capsule)
                        }
                        .foregroundStyle(.white)
                    } else {
                        ZStack {
                            if let placeholder, canShowPlaceholder {
                                Image(decorative: placeholder, scale: 1)
                                    .resizable()
                                    .scaledToFit()
                                    .blur(radius: coverVerdict == nil ? 0 : 28)
                                    .clipped()
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // 不挡着图：小图先看着，等久了底下才出小点。
                        .overlay(alignment: .bottom) {
                            Delayed { WaitingDots(size: 7) }
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.bottom, 64)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 每次滑到这页都跑一次（滑走时大图已经放掉了，见下面），点“重试”也再跑；原文件下过的直接用本机的。
        .task(id: PageLoadKey(attempt: attempt, enabled: sensitive.isEnabled)) {
            failed = false
            if knownFile == nil, placeholder == nil, let thumb = await gallery.thumbnail(page.attachment) {
                if needsCheck, sensitive.verdict(forThumbnail: page.attachment.source) == nil {
                    await sensitive.checkThumbnail(thumb, for: page.attachment.source)
                }
                guard !Task.isCancelled else { return }
                placeholder = thumb
            }
            do {
                let url: URL
                if let knownFile { url = knownFile } else { url = try await gallery.file(page.attachment) }
                guard !Task.isCancelled else { return }
                if needsCheck, sensitive.verdict(forFile: page.attachment.source) == nil {
                    await sensitive.checkImageFile(url, for: page.attachment.source)
                }
                guard !Task.isCancelled else { return }
                onLoaded(url)
                let (showable, loaded) = await Task.detached(priority: .userInitiated) { () -> (Bool, UIImage?) in
                    let showable = ImageViewer.canShow(url)
                    return (showable, showable ? ImageViewer.load(url) : nil)
                }.value
                guard !Task.isCancelled else { return }
                if let loaded {
                    image = loaded
                } else if !showable {
                    unsupported = url
                } else {
                    failed = true
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        // 滑出屏幕就放掉解码好的大图（最长边 4096 一张就几十 MB，连着翻几十张会把内存撑爆）；小图留着，滑回来先显示它。
        .onDisappear { image = nil }
    }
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
        // 没放大时横着滑交给外面翻页。
        scrollView.isDirectionalLockEnabled = true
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
