#if os(iOS)
import Observation
import Photos
import SwiftUI
import Synchronization
import UIKit

/// 附件面板里自己画的相册网格的数据（`PhotoGrid`）。
///
/// 为什么不用系统的 `PhotosPicker(.inline)`：它是另一个进程画的，面板半屏 ↔ 全屏一变尺寸它就停下来重排，
/// 面板半路卡住（2026-12-14 用户录屏逐帧量出约 230ms）。2026-12-15 用诊断包（#59）对比：同样的面板换成
/// 自己画的网格就不卡，所以换成 PhotoKit 自己画。代价是要申请相册权限（可以只给部分照片）；没给权限时
/// 退回系统的照片选择器（全屏弹出，不嵌在面板里）。
@MainActor @Observable
final class PhotoGridModel {
    enum Access: Equatable {
        /// 还没问过。
        case unknown
        case full
        /// 只给了部分照片：网格上面提示一句，能去加照片。
        case limited
        case denied
    }

    private(set) var access: Access = PhotoGridModel.currentAccess()
    /// 照片和视频，新的在前。PHFetchResult 是懒的，几万张也不会一下全读出来。
    private(set) var assets: PHFetchResult<PHAsset>?
    @ObservationIgnored let imageManager = PHCachingImageManager()
    @ObservationIgnored private var relay: ChangeRelay?
    /// 面板开着（start 之后、stop 之前）。等授权弹窗的时候面板关了，回来就不再登记监听（#67）。
    @ObservationIgnored private var isActive = false
    /// 每次重新取相册加一：网格据此剔掉已经不在了的已选项。
    private(set) var revision = 0

    /// 打开面板时调用：没问过就问，有权限就读相册、开始盯相册的变化。
    func start() async {
        isActive = true
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard isActive, !Task.isCancelled else { return }
        refresh()
        guard access == .full || access == .limited, relay == nil else { return }
        let relay = ChangeRelay { [weak self] in
            guard let self else { return }
            Task { @MainActor in self.refresh() }
        }
        PHPhotoLibrary.shared().register(relay)
        self.relay = relay
    }

    func stop() {
        isActive = false
        if let relay { PHPhotoLibrary.shared().unregisterChangeObserver(relay) }
        relay = nil
        imageManager.stopCachingImagesForAllAssets()
    }

    /// 相册变了（拍了新照片、删了、改了“部分照片”的范围）就重新取。
    private func refresh() {
        access = Self.currentAccess()
        guard access == .full || access == .limited else {
            assets = nil
            return
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(
            format: "mediaType == %d || mediaType == %d",
            PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        assets = PHAsset.fetchAssets(with: options)
        revision += 1
    }

    /// 已选的里面还在相册里（还看得到）的那些，顺序不变。
    func existing(_ identifiers: [String]) -> [String] {
        guard !identifiers.isEmpty else { return identifiers }
        let found = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var present = Set<String>()
        found.enumerateObjects { asset, _, _ in present.insert(asset.localIdentifier) }
        return identifiers.filter(present.contains)
    }

    isolated deinit {
        if let relay { PHPhotoLibrary.shared().unregisterChangeObserver(relay) }
    }

    private nonisolated static func currentAccess() -> Access {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined: .unknown
        case .authorized: .full
        case .limited: .limited
        default: .denied
        }
    }

    /// 一格的小图：先来一张糊的（很快），再来清楚的；格子滚出去（任务取消）就不要了。
    func thumbnails(for asset: PHAsset, side: CGFloat) -> AsyncStream<UIImage> {
        Self.requestThumbnails(asset, side: side, manager: imageManager)
    }

    /// 不在主线程隔离里建回调：PhotoKit 可能在别的线程回调，Swift 6 会把主线程里写的闭包当成只能在主线程跑。
    private nonisolated static func requestThumbnails(
        _ asset: PHAsset, side: CGFloat, manager: PHCachingImageManager
    ) -> AsyncStream<UIImage> {
        AsyncStream { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            let id = manager.requestImage(
                for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: options
            ) { image, info in
                if let image { continuation.yield(image) }
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !degraded || image == nil { continuation.finish() }
            }
            nonisolated(unsafe) let manager = manager
            continuation.onTermination = { _ in manager.cancelImageRequest(id) }
        }
    }

    /// 只给了部分照片时，让用户再多选几张（系统的界面）。
    func manageLimitedSelection() {
        guard let presenter = UIApplication.shared.topViewController else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter)
    }
}

/// PhotoKit 的变化通知要一个 NSObject；在随便哪个线程回调，转回主线程再处理。
private final class ChangeRelay: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    let onChange: @Sendable () -> Void
    init(onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    func photoLibraryDidChange(_ changeInstance: PHChange) { onChange() }
}

/// 从相册拿要发的原文件（不转码不压缩）：和系统选择器的 `preferredItemEncoding: .current` 一样，
/// 编辑过的拿编辑后的那份（原始格式），没编辑过的拿原片；实况照片连配对的视频一起拿。
/// 在 iCloud 上没下到本机的会先下下来。
enum PhotoOriginals {
    struct Exported: Sendable {
        let url: URL
        let livePhotoVideo: LivePhotos.PairedVideo
    }

    static func export(localIdentifier: String) async throws -> Exported? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return nil
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let isVideo = asset.mediaType == .video
        let original = resources.first { $0.type == (isVideo ? .video : .photo) }
        guard let current = resources.first(where: { $0.type == (isVideo ? .fullSizeVideo : .fullSizePhoto) }) ?? original else {
            return nil
        }
        // 编辑后的那份文件名是 FullSizeRender.xxx：用原片的名字、编辑后那份的扩展名。
        let baseName = ((original ?? current).originalFilename as NSString).deletingPathExtension
        let url = try await write(current, baseName: baseName)

        var live = LivePhotos.PairedVideo.none
        if !isVideo, asset.mediaSubtypes.contains(.photoLive) {
            if let video = resources.first(where: { $0.type == .fullSizePairedVideo })
                ?? resources.first(where: { $0.type == .pairedVideo }),
               let videoURL = try? await write(video, baseName: baseName) {
                live = .video(videoURL)
            } else {
                live = .failed
            }
        }
        return Exported(url: url, livePhotoVideo: live)
    }

    private static func write(_ resource: PHAssetResource, baseName: String) async throws -> URL {
        let ext = (resource.originalFilename as NSString).pathExtension
        let name = baseName.isEmpty ? resource.originalFilename : (ext.isEmpty ? baseName : "\(baseName).\(ext)")
        let folder = try OutgoingFiles.stagingFolder()
        let destination = folder.appending(path: name.isEmpty ? "Photo" : name)
        do {
            try await stream(resource, to: destination)
        } catch {
            // 写到一半失败（iCloud 下载断了、空间不够）或点了“不发了”：半截文件和暂存目录一起删，不留到下次启动（#66）。
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return destination
    }

    /// 把原文件一段一段写到 `destination`（iCloud 上的边下边写，不整个放进内存）。
    /// 用 `requestData` 而不是 `writeData`：后者没有取消口，点了“不发了”还会把几百 MB 的视频从 iCloud 下完（#118）。
    /// 所在的任务被取消时调 `cancelDataRequest`，抛 `CancellationError`。
    private static func stream(_ resource: PHAssetResource, to destination: URL) async throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        nonisolated(unsafe) let manager = PHAssetResourceManager.default()
        let state = DataRequestState()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let id = manager.requestData(for: resource, options: options) { data in
                    do {
                        try handle.write(contentsOf: data)
                    } catch {
                        // 写不进去（空间不够）：停下来，结束时报这个错，不报“取消了”。
                        let id = state.mutex.withLock { current -> PHAssetResourceDataRequestID? in
                            if current.writeError == nil { current.writeError = error }
                            return current.id
                        }
                        if let id { manager.cancelDataRequest(id) }
                    }
                } completionHandler: { error in
                    let (cancelled, writeError) = state.mutex.withLock { ($0.cancelled, $0.writeError) }
                    if let writeError {
                        continuation.resume(throwing: writeError)
                    } else if cancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
                // 发请求之前任务已经被取消了：onCancel 那时还没有编号可取消，这里补上。
                let cancelNow = state.mutex.withLock { current -> Bool in
                    current.id = id
                    return current.cancelled
                }
                if cancelNow { manager.cancelDataRequest(id) }
            }
        } onCancel: {
            let id = state.mutex.withLock { current -> PHAssetResourceDataRequestID? in
                current.cancelled = true
                return current.id
            }
            if let id { manager.cancelDataRequest(id) }
        }
        try handle.synchronize()
    }
}

/// 一次 `requestData` 的请求编号、是否已取消、写文件出的错：PhotoKit 在自己的队列上回调，取消从别的线程来，用锁护着。
/// 包一层类：Mutex 不能被逃逸闭包直接捕获。
private final class DataRequestState: Sendable {
    let mutex = Mutex<(id: PHAssetResourceDataRequestID?, cancelled: Bool, writeError: (any Error)?)>(
        (id: nil, cancelled: false, writeError: nil))
}

extension UIApplication {
    /// 当前最上面的那个界面（从它弹系统的“选择更多照片”）。
    var topViewController: UIViewController? {
        let window = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
#endif
